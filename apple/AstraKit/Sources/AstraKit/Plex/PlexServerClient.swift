import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Talks to one Plex Media Server over the address `ConnectionPicker` chose.
public struct PlexServerClient: Sendable {
  public let baseURL: URL
  public let token: String
  public let serverName: String
  let info: PlexClientInfo
  let transport: HTTPTransport
  /// Jellyfin, Emby and share sources (Settings → Sources). Any key that
  /// starts with "src~" goes to its source; libraries, search and Continue
  /// Watching merge every source with Plex.
  public private(set) var sources: SourceRouter = .none
  /// A profile kept inside Astra (not the Plex account): its progress,
  /// watched marks and Continue Watching come from here and never reach Plex.
  public private(set) var localWatch: LocalWatchStore?

  public init(
    baseURL: URL, token: String, serverName: String, info: PlexClientInfo,
    transport: HTTPTransport = URLSessionTransport()
  ) {
    self.baseURL = baseURL
    self.token = token
    self.serverName = serverName
    self.info = info
    self.transport = transport
    // Image URLs carry no token; the image loader adds it as a header.
    PlexImageAuth.register(baseURL, token: token)
  }

  /// This client with `sources` merged in.
  public func with(sources: SourceRouter) -> PlexServerClient {
    var copy = self
    copy.sources = sources
    return copy
  }

  /// This client for a profile kept inside Astra (nil: the Plex account's own state).
  public func with(localWatch: LocalWatchStore?) -> PlexServerClient {
    var copy = self
    copy.localWatch = localWatch
    return copy
  }

  /// Items as the profile in use sees them.
  func overlay(_ items: [PlexMetadata]) -> [PlexMetadata] {
    guard let localWatch else { return items }
    return items.map { SourceKey.isSource($0.ratingKey) ? $0 : localWatch.apply(to: $0) }
  }

  func overlay(_ hubs: [PlexHub]) -> [PlexHub] {
    guard localWatch != nil else { return hubs }
    return hubs.map { hub in
      var hub = hub
      hub.items = overlay(hub.items)
      return hub
    }
  }

  // MARK: - Browsing

  /// The home hubs (Continue Watching, Recently Added…), as Plex orders them.
  public func homeHubs(count: Int = 16) async throws -> [PlexHub] {
    let body: HubBody = try await get(
      "/hubs",
      query: [
        .init(name: "count", value: String(count)),
        .init(name: "includeGuids", value: "1"),
        .init(name: "excludeFields", value: "summary"),
      ])
    return overlay((body.Hub ?? []).filter { !$0.items.isEmpty })
  }

  /// Continue Watching on its own (the Plex endpoint de-duplicates On Deck).
  public func continueWatching(count: Int = 20) async throws -> [PlexMetadata] {
    guard !sources.isEmpty else { return try await plexContinueWatching(count: count) }
    async let fromSources = sources.gather { try await $0.continueWatching(count: count) }
    let plex = try await plexContinueWatching(count: count)
    return Self.mergeByRecent(plex, await fromSources, count: count)
  }

  /// Plex's titles and the sources' in one list, the most recently watched
  /// first; Plex's own order is kept among titles with no time.
  static func mergeByRecent(_ plex: [PlexMetadata], _ others: [PlexMetadata], count: Int) -> [PlexMetadata] {
    guard !others.isEmpty else { return plex }
    let all = (plex + others).enumerated().sorted { a, b in
      let ta = a.element.lastViewedAt ?? 0
      let tb = b.element.lastViewedAt ?? 0
      return ta != tb ? ta > tb : a.offset < b.offset
    }.map(\.element)
    return Array(all.prefix(max(count, plex.count)))
  }

  private func plexContinueWatching(count: Int) async throws -> [PlexMetadata] {
    if let localWatch { return try await localContinueWatching(localWatch, count: count) }
    let body: HubBody = try await get(
      "/hubs/continueWatching",
      query: [.init(name: "count", value: String(count)), .init(name: "includeGuids", value: "1")])
    var seenShows = Set<String>()
    let items = (body.Hub ?? []).flatMap(\.items).filter { item in
      // One entry per show, like the Plex apps.
      guard let show = item.grandparentRatingKey else { return true }
      return seenShows.insert(show).inserted
    }
    return await nextUp(items, dropFinished: false)
  }

  /// Each show's entry becomes the episode after the one last played
  /// (`NextUp`), never an older one left part way (KP, 2026-12-23).
  /// `dropFinished`: a show with nothing left to watch leaves the row.
  func nextUp(_ items: [PlexMetadata], dropFinished: Bool) async -> [PlexMetadata] {
    let picked = await withTaskGroup(of: (Int, PlexMetadata?).self) { group in
      for (i, item) in items.enumerated() {
        group.addTask {
          guard item.type == .episode, let show = item.grandparentRatingKey, !SourceKey.isSource(item.ratingKey)
          else { return (i, item) }
          guard let body: MetadataBody = try? await self.get("/library/metadata/\(show)/allLeaves") else {
            // The show's episodes didn't load: keep it only if there is something to continue.
            return (i, dropFinished && (item.viewOffset ?? 0) <= 0 ? nil : item)
          }
          let next = NextUp.pick(self.overlay(body.Metadata ?? []))
          return (i, next ?? (dropFinished ? nil : item))
        }
      }
      var out = [PlexMetadata?](repeating: nil, count: items.count)
      for await (i, item) in group { out[i] = item }
      return out
    }
    return picked.compactMap { $0 }
  }

  /// A profile kept inside Astra: its own started titles, read from the
  /// server, one per show.
  private func localContinueWatching(_ store: LocalWatchStore, count: Int) async throws -> [PlexMetadata] {
    let keys = store.recentlyPlayed().filter { !SourceKey.isSource($0) }.prefix(count * 2)
    let items = await withTaskGroup(of: (Int, PlexMetadata?).self) { group in
      for (i, key) in keys.enumerated() {
        group.addTask { (i, try? await self.metadata(ratingKey: key)) }
      }
      var found: [(Int, PlexMetadata)] = []
      for await (i, item) in group { if let item { found.append((i, item)) } }
      return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
    var seenShows = Set<String>()
    let firsts = items.filter { item in
      // A finished movie has nothing to continue.
      guard let show = item.grandparentRatingKey else { return (item.viewOffset ?? 0) > 0 }
      return seenShows.insert(show).inserted
    }
    return await nextUp(Array(firsts.prefix(count)), dropFinished: true)
  }

  /// More items of a home hub (its `key`), for refilling a row after de-duplication.
  public func hubItems(key: String, start: Int, count: Int = 20) async throws -> [PlexMetadata] {
    let body: MetadataBody = try await get(
      key,
      query: [
        .init(name: "X-Plex-Container-Start", value: String(start)),
        .init(name: "X-Plex-Container-Size", value: String(count)),
        .init(name: "includeGuids", value: "1"),
      ])
    return overlay(body.Metadata ?? [])
  }

  /// Plex's movie and show libraries, then every source's (as last saved).
  public func librarySections() async throws -> [PlexLibrarySection] {
    let body: DirectoryBody = try await get("/library/sections")
    return (body.Directory ?? []).filter { $0.type == "movie" || $0.type == "show" } + sources.sections
  }

  /// `filters` are Plex's own library filters, such as `unwatched=1`,
  /// `resolution=4k`, `hdr=1` or `genre=<key>`.
  public func libraryItems(
    sectionKey: String, sort: String = "addedAt:desc", start: Int = 0, size: Int = 60, filters: [URLQueryItem] = []
  ) async throws -> [PlexMetadata] {
    if let (source, library) = sources.route(sectionKey) {
      return try await source.items(library: library, sort: sort, start: start, size: size, filters: filters)
    }
    let body: MetadataBody = try await get(
      "/library/sections/\(sectionKey)/all",
      query: [
        .init(name: "sort", value: sort),
        .init(name: "X-Plex-Container-Start", value: String(start)),
        .init(name: "X-Plex-Container-Size", value: String(size)),
        .init(name: "includeGuids", value: "1"),
      ] + filters)
    return overlay(body.Metadata ?? [])
  }

  /// How many items a library holds with `filters` applied (no items are sent).
  public func libraryCount(sectionKey: String, filters: [URLQueryItem] = []) async throws -> Int? {
    if let (source, library) = sources.route(sectionKey) { return try await source.count(library: library, filters: filters) }
    let body: CountBody = try await get(
      "/library/sections/\(sectionKey)/all",
      query: [
        .init(name: "X-Plex-Container-Start", value: "0"),
        .init(name: "X-Plex-Container-Size", value: "0"),
      ] + filters)
    return body.totalSize ?? body.size
  }

  /// A library's genres, for filtering (`genre=<key>`).
  public func genres(sectionKey: String) async throws -> [PlexFilterValue] {
    if let (source, library) = sources.route(sectionKey) { return try await source.genres(library: library) }
    let body: FilterValuesBody = try await get("/library/sections/\(sectionKey)/genre")
    return body.Directory ?? []
  }

  /// Full metadata for one item, with images (clear logo), media versions and streams.
  public func metadata(ratingKey: String) async throws -> PlexMetadata {
    if let (source, id) = sources.route(ratingKey) { return try await source.metadata(id) }
    let body: MetadataBody = try await get(
      "/library/metadata/\(ratingKey)",
      query: [
        .init(name: "includeImages", value: "1"),
        .init(name: "includeOnDeck", value: "1"),
        .init(name: "includeGuids", value: "1"),
      ])
    guard let item = body.Metadata?.first else { throw PlexError.invalidResponse }
    return localWatch?.apply(to: item) ?? item
  }

  /// Seasons of a show, or episodes of a season.
  public func children(ratingKey: String) async throws -> [PlexMetadata] {
    if let (source, id) = sources.route(ratingKey) { return try await source.children(id) }
    let body: MetadataBody = try await get("/library/metadata/\(ratingKey)/children")
    return overlay(body.Metadata ?? [])
  }

  /// "More like this" and collections for the details page.
  public func relatedHubs(ratingKey: String, count: Int = 12) async throws -> [PlexHub] {
    if SourceKey.isSource(ratingKey) { return [] }
    let body: HubBody = try await get(
      "/hubs/metadata/\(ratingKey)/related",
      query: [.init(name: "count", value: String(count)), .init(name: "includeGuids", value: "1")])
    return overlay((body.Hub ?? []).filter { !$0.items.isEmpty })
  }

  public func search(_ text: String, limit: Int = 30) async throws -> [PlexMetadata] {
    guard !sources.isEmpty else { return try await plexSearch(text, limit: limit) }
    async let fromSources = sources.gather { try await $0.search(text, limit: limit) }
    let plex = (try? await plexSearch(text, limit: limit)) ?? []
    return plex + (await fromSources)
  }

  private func plexSearch(_ text: String, limit: Int) async throws -> [PlexMetadata] {
    let body: HubBody = try await get(
      "/hubs/search",
      query: [
        .init(name: "query", value: text), .init(name: "limit", value: String(limit)),
        .init(name: "includeGuids", value: "1"),
      ])
    return overlay((body.Hub ?? []).flatMap(\.items).filter {
      [.movie, .show, .episode].contains($0.type)
    })
  }

  // MARK: - Watch state

  public func markWatched(ratingKey: String) async throws {
    if let (source, id) = sources.route(ratingKey) { return try await source.setWatched(id, watched: true) }
    if let localWatch { return try await setLocalWatched(localWatch, ratingKey: ratingKey, watched: true) }
    try await send(
      "/:/scrobble",
      query: [.init(name: "identifier", value: "com.plexapp.plugins.library"), .init(name: "key", value: ratingKey)])
  }

  /// Takes a title off Continue Watching without changing its watched state
  /// (Plex's own "Remove from Continue Watching").
  public func removeFromContinueWatching(ratingKey: String) async throws {
    if let (source, id) = sources.route(ratingKey) { return try await source.removeFromContinueWatching(id) }
    if let localWatch { return localWatch.removeFromContinueWatching(ratingKey) }
    try await send(
      "/actions/removeFromContinueWatching", query: [.init(name: "ratingKey", value: ratingKey)], method: "PUT")
  }

  public func markUnwatched(ratingKey: String) async throws {
    if let (source, id) = sources.route(ratingKey) { return try await source.setWatched(id, watched: false) }
    if let localWatch { return try await setLocalWatched(localWatch, ratingKey: ratingKey, watched: false) }
    try await send(
      "/:/unscrobble",
      query: [.init(name: "identifier", value: "com.plexapp.plugins.library"), .init(name: "key", value: ratingKey)])
  }

  /// Reports playback progress. Plex marks the item watched itself once the
  /// reported time passes its watched threshold (90% by default).
  /// Saves the audio and subtitle choice for a file on the server (Plex's
  /// own per-file selection, which every Plex app then uses). Subtitle 0 is
  /// "none"; nil leaves that kind as it is.
  public func setStreams(partID: Int, audio: Int? = nil, subtitle: Int? = nil) async throws {
    // Source files have negative ids (`SourceKey.number`); their choice isn't saved on a server.
    guard partID > 0 else { return }
    var query: [URLQueryItem] = [.init(name: "allParts", value: "1")]
    if let audio { query.append(.init(name: "audioStreamID", value: String(audio))) }
    if let subtitle { query.append(.init(name: "subtitleStreamID", value: String(subtitle))) }
    try await send("/library/parts/\(partID)", query: query, method: "PUT")
  }

  /// The server URL for a Plex path such as a sidecar subtitle's
  /// "/library/streams/<id>" (no token: it travels in headers).
  public func url(forKey key: String) -> URL {
    if let (source, native) = sources.route(key), let stream = source.stream(native) { return stream.url }
    return baseURL.appending(plexPath: key)
  }

  /// The original file behind a part key, with the headers that sign it in.
  public func stream(forKey key: String) -> StreamRequest? {
    if let (source, native) = sources.route(key) { return source.stream(native) }
    if SourceKey.isSource(key) { return nil }
    return StreamRequest(
      url: baseURL.appending(plexPath: key),
      headers: [
        "X-Plex-Token": token,
        "X-Plex-Client-Identifier": info.clientIdentifier,
        "X-Plex-Product": info.product,
        "X-Plex-Platform": info.platform,
      ])
  }

  /// A movie or episode, or every episode of a show or season, for a profile kept inside Astra.
  private func setLocalWatched(_ store: LocalWatchStore, ratingKey: String, watched: Bool) async throws {
    let item = try await metadata(ratingKey: ratingKey)
    switch item.type {
    case .show, .season:
      let body: MetadataBody = try await get("/library/metadata/\(ratingKey)/allLeaves")
      store.setWatched(
        (body.Metadata ?? []).map { (key: $0.ratingKey, show: $0.grandparentRatingKey, season: $0.parentRatingKey) }, watched: watched)
    default:
      store.setWatched([(key: ratingKey, show: item.grandparentRatingKey, season: item.parentRatingKey)], watched: watched)
    }
  }

  public func reportTimeline(_ report: TimelineReport) async throws {
    if let (source, id) = sources.route(report.ratingKey) { return try await source.report(report, id: id) }
    if let localWatch {
      // Kept inside Astra: Plex never hears this profile's progress.
      localWatch.report(report)
      if localWatch.needsParents(report.ratingKey), let item = try? await metadata(ratingKey: report.ratingKey) {
        localWatch.setParents(report.ratingKey, show: item.grandparentRatingKey, season: item.parentRatingKey)
      }
      return
    }
    try await send("/:/timeline", query: report.queryItems)
  }

  // MARK: - URLs

  /// A server image resized by Plex, so a 300 pt card never downloads a 4K poster.
  /// No token in the URL (it is a cache key on disk): fetch it with
  /// `PlexImageAuth.request(_:)`, which adds the token as a header.
  public func imageURL(_ path: String?, width: Int, height: Int) -> URL? {
    guard let path, !path.isEmpty else { return nil }
    if let (source, native) = sources.route(path) { return source.imageURL(native, width: width, height: height) }
    if SourceKey.isSource(path) { return nil }
    // TMDB artwork (share titles, catalog titles) is already a full URL.
    if path.hasPrefix("https://image.tmdb.org/") { return URL(string: path) }
    return baseURL.appending(
      plexPath: "/photo/:/transcode",
      query: [
        .init(name: "url", value: path),
        .init(name: "width", value: String(width)),
        .init(name: "height", value: String(height)),
        .init(name: "minSize", value: "1"),
        .init(name: "upscale", value: "1"),
      ])
  }

  // MARK: - Plumbing

  func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET") -> URLRequest {
    var request = URLRequest(url: baseURL.appending(plexPath: path, query: query))
    request.httpMethod = method
    request.apply(headers: info.headers(token: token))
    return request
  }

  @discardableResult
  func send(_ path: String, query: [URLQueryItem] = [], method: String = "GET") async throws -> Data {
    let (data, response) = try await transport.send(request(path, query: query, method: method))
    switch response.statusCode {
    case 200..<300: return data
    case 401, 403: throw PlexError.unauthorized
    default: throw PlexError.http(response.statusCode)
    }
  }

  func get<Body: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Body {
    let data = try await send(path, query: query)
    do {
      return try JSONDecoder().decode(MediaContainerEnvelope<Body>.self, from: data).MediaContainer
    } catch {
      throw PlexError.invalidResponse
    }
  }
}

/// Artwork pixel sizes, rounded up to fixed steps.
public enum ImageSize {
  /// Rounds the width up to a multiple of `step` and keeps the aspect ratio.
  /// Frames that differ by a few points then share one URL, so artwork is not
  /// refetched (and does not flicker) while a window resizes or a layout animates.
  /// Returns nil for an empty frame, which happens on a view's first layout pass.
  public static func bucketed(width: Double, height: Double, step: Double = 160) -> (width: Int, height: Int)? {
    guard width >= 1, height >= 1, width.isFinite, height.isFinite else { return nil }
    let w = max(step, (width / step).rounded(.up) * step)
    return (Int(w), Int((height * w / width).rounded()))
  }
}
