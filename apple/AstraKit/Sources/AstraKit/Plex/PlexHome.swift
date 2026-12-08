import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// One person in the account's Plex Home (KP, 2026-12-05: profiles, so each
/// person has their own Continue Watching, watched marks and Watchlist).
public struct PlexHomeUser: Decodable, Sendable, Hashable, Identifiable {
  public var id: Int
  public var uuid: String?
  public var title: String
  public var username: String?
  public var friendlyName: String?
  public var thumb: String?
  /// The Plex Home's owner (the account that signed in).
  public var admin: Bool
  /// A managed user (no plex.tv account of their own).
  public var restricted: Bool
  /// Has a Plex Home PIN; switching to them asks for it.
  public var protected: Bool

  public init(
    id: Int, uuid: String? = nil, title: String, username: String? = nil, friendlyName: String? = nil,
    thumb: String? = nil, admin: Bool = false, restricted: Bool = false, protected: Bool = false
  ) {
    self.id = id
    self.uuid = uuid
    self.title = title
    self.username = username
    self.friendlyName = friendlyName
    self.thumb = thumb
    self.admin = admin
    self.restricted = restricted
    self.protected = protected
  }

  enum CodingKeys: String, CodingKey {
    case id, uuid, title, username, friendlyName, thumb, admin, restricted, protected, hasPassword
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    guard let id = try c.decodeLenientInt(.id) else {
      throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "No id")
    }
    self.id = id
    uuid = try c.decodeLenientString(.uuid)
    username = try c.decodeLenientString(.username)
    friendlyName = try c.decodeLenientString(.friendlyName)
    title = try c.decodeLenientString(.title) ?? friendlyName ?? username ?? "Profile"
    thumb = try c.decodeLenientString(.thumb)
    admin = try c.decodeLenientBool(.admin) ?? false
    restricted = try c.decodeLenientBool(.restricted) ?? false
    // `protected` is the Plex Home PIN; older answers only say `hasPassword`.
    protected = try c.decodeLenientBool(.protected) ?? false
  }

  /// The name shown under the face: the friendly name if set, else the title.
  public var displayName: String {
    let friendly = friendlyName?.trimmingCharacters(in: .whitespaces) ?? ""
    return friendly.isEmpty ? title : friendly
  }

  /// The profile's key in Astra's own storage (photos, per-profile settings).
  public var key: String { uuid ?? String(id) }
}

/// Why switching profiles didn't work.
public enum PlexHomeError: LocalizedError, Equatable, Sendable {
  case wrongPIN
  case notAllowed
  /// plex.tv found none of the server's libraries to share.
  case noLibraries

  public var errorDescription: String? {
    switch self {
    case .wrongPIN: "That PIN isn't right."
    case .notAllowed: "Plex didn't allow this. Only the Plex Home's owner can add profiles."
    case .noLibraries: "Plex didn't list any libraries on this server to share."
    }
  }
}

/// plex.tv's Plex Home: the people in it, switching between them, adding one.
public struct PlexHomeClient: Sendable {
  public static let v1Base = URL(string: "https://plex.tv/api")!

  let info: PlexClientInfo
  let transport: HTTPTransport

  public init(info: PlexClientInfo, transport: HTTPTransport = URLSessionTransport()) {
    self.info = info
    self.transport = transport
  }

  /// Everyone in the Plex Home, the owner first. An account with no Plex Home
  /// answers with just itself (or nothing).
  public func users(token: String) async throws -> [PlexHomeUser] {
    var request = URLRequest(url: PlexAccountClient.clientsBase.appending(plexPath: "/home/users"))
    request.apply(headers: info.headers(token: token))
    let data = try await send(request)
    return try Self.decodeUsers(data)
  }

  /// `{ users: [...] }` (plex.tv v2) or a bare array.
  static func decodeUsers(_ data: Data) throws -> [PlexHomeUser] {
    struct Home: Decodable { var users: [PlexHomeUser]? }
    let decoder = JSONDecoder()
    let list: [PlexHomeUser]
    if let home = try? decoder.decode(Home.self, from: data), let users = home.users {
      list = users
    } else if let users = try? decoder.decode([PlexHomeUser].self, from: data) {
      list = users
    } else {
      throw PlexError.invalidResponse
    }
    return list.sorted { $0.admin && !$1.admin }
  }

  /// Switches to `user` and returns their plex.tv token. Their server token
  /// then comes from the resources list, as at sign-in.
  public func switchTo(_ user: PlexHomeUser, pin: String?, token: String) async throws -> String {
    var query: [URLQueryItem] = []
    if let pin, !pin.isEmpty { query.append(.init(name: "pin", value: pin)) }
    var request = URLRequest(url: Self.v1Base.appending(plexPath: "/home/users/\(user.id)/switch", query: query))
    request.httpMethod = "POST"
    request.apply(headers: info.headers(token: token))
    do {
      let data = try await send(request)
      guard let userToken = Self.authToken(in: data) else { throw PlexError.invalidResponse }
      return userToken
    } catch PlexError.unauthorized where user.protected || pin != nil {
      throw PlexHomeError.wrongPIN
    }
  }

  /// The token in a switch answer: JSON (`authToken` / `authenticationToken`)
  /// or plex.tv's XML (`authenticationToken="..."`).
  static func authToken(in data: Data) -> String? {
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      let user = (object["user"] as? [String: Any]) ?? object
      for key in ["authToken", "authenticationToken"] {
        if let token = user[key] as? String, !token.isEmpty { return token }
      }
    }
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    for name in ["authenticationToken", "authToken"] {
      if let value = attribute(name, in: text), !value.isEmpty { return value }
    }
    return nil
  }

  /// Adds a managed profile called `name` to the Plex Home (no plex.tv
  /// account needed) and shares every library on `serverID` with it, so it
  /// can play from the server. Needs the owner's token.
  public func addProfile(name: String, serverID: String, ownerToken: String) async throws -> Int {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    var create = URLRequest(
      url: Self.v1Base.appending(plexPath: "/home/users", query: [.init(name: "title", value: title)]))
    create.httpMethod = "POST"
    create.apply(headers: info.headers(token: ownerToken))
    let created: Data
    do {
      created = try await send(create)
    } catch PlexError.unauthorized {
      throw PlexHomeError.notAllowed
    }
    guard let id = Self.createdUserID(in: created) else { throw PlexError.invalidResponse }

    // A profile made here can see the server: every library is shared with it.
    // Creating it already worked, so a failed share doesn't undo that
    // (switching to it shares again).
    try? await shareServer(serverID: serverID, userID: id, ownerToken: ownerToken)
    return id
  }

  /// Shares every library on `serverID` with a Plex Home member, so the
  /// server shows up in their resources. Used when a profile is added and
  /// when switching to one that can't see the server yet.
  public func shareServer(serverID: String, userID: Int, ownerToken: String) async throws {
    // plex.tv's v2 sharing first (what Plex's own apps use now); the v1
    // endpoints answered 404 for KP on 2026-12-07.
    do {
      try await shareServerV2(serverID: serverID, userID: userID, ownerToken: ownerToken)
    } catch let v2Error {
      do {
        try await shareServerV1(serverID: serverID, userID: userID, ownerToken: ownerToken)
      } catch {
        throw v2Error
      }
    }
  }

  public static let v2Base = URL(string: "https://plex.tv/api/v2")!

  func shareServerV2(serverID: String, userID: Int, ownerToken: String) async throws {
    var info = URLRequest(url: Self.v2Base.appending(plexPath: "/servers/\(serverID)"))
    info.apply(headers: self.info.headers(token: ownerToken))
    info.setValue("application/json", forHTTPHeaderField: "Accept")
    let sectionIDs = Self.v2SectionIDs(in: try await send(info))
    guard !sectionIDs.isEmpty else { throw PlexHomeError.noLibraries }

    var share = URLRequest(url: Self.v2Base.appending(plexPath: "/shared_servers"))
    share.httpMethod = "POST"
    share.apply(headers: self.info.headers(token: ownerToken))
    share.setValue("application/json", forHTTPHeaderField: "Content-Type")
    share.setValue("application/json", forHTTPHeaderField: "Accept")
    share.httpBody = try JSONSerialization.data(withJSONObject: Self.v2ShareBody(
      serverID: serverID, sectionIDs: sectionIDs, userID: userID))
    _ = try await send(share)
  }

  func shareServerV1(serverID: String, userID: Int, ownerToken: String) async throws {
    // The server's library ids on plex.tv (not the server's own keys).
    var sections = URLRequest(url: Self.v1Base.appending(plexPath: "/servers/\(serverID)"))
    sections.apply(headers: info.headers(token: ownerToken))
    sections.setValue("application/xml", forHTTPHeaderField: "Accept")
    let sectionIDs = Self.sectionIDs(in: try await send(sections))
    guard !sectionIDs.isEmpty else { throw PlexHomeError.noLibraries }

    var share = URLRequest(url: Self.v1Base.appending(plexPath: "/servers/\(serverID)/shared_servers"))
    share.httpMethod = "POST"
    share.apply(headers: info.headers(token: ownerToken))
    share.setValue("application/json", forHTTPHeaderField: "Content-Type")
    share.httpBody = try JSONSerialization.data(withJSONObject: Self.shareBody(
      serverID: serverID, sectionIDs: sectionIDs, userID: userID))
    _ = try await send(share)
  }

  /// plex.tv v2's server info: `librarySections: [{id, key, title}]`.
  static func v2SectionIDs(in data: Data) -> [Int] {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let sections = object["librarySections"] as? [[String: Any]]
    else { return [] }
    return sections.compactMap { ($0["id"] as? Int) ?? ($0["id"] as? String).flatMap(Int.init) }
  }

  static func v2ShareBody(serverID: String, sectionIDs: [Int], userID: Int) -> [String: Any] {
    [
      "machineIdentifier": serverID,
      "librarySectionIds": sectionIDs,
      "invitedId": userID,
      "settings": [
        "allowSync": true, "allowCameraUpload": false, "allowChannels": false, "allowTuners": 0,
        "allowSubtitleAdmin": false, "filterMovies": "", "filterTelevision": "", "filterMusic": "",
      ],
    ]
  }

  static func shareBody(serverID: String, sectionIDs: [Int], userID: Int) -> [String: Any] {
    [
      "server_id": serverID,
      "shared_server": ["library_section_ids": sectionIDs, "invited_id": userID],
      "sharing_settings": [
        "allowSync": "1", "allowCameraUpload": "0", "allowChannels": "0",
        "filterMovies": "", "filterTelevision": "", "filterMusic": "",
      ],
    ]
  }

  /// The new user's id from plex.tv's answer (JSON or XML).
  static func createdUserID(in data: Data) -> Int? {
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      let user = (object["user"] as? [String: Any]) ?? object
      if let id = user["id"] as? Int { return id }
      if let id = (user["id"] as? String).flatMap(Int.init) { return id }
    }
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    return attribute("id", in: text).flatMap(Int.init)
  }

  /// Every `<Section id="…">` in plex.tv's server answer.
  static func sectionIDs(in data: Data) -> [Int] {
    guard let text = String(data: data, encoding: .utf8) else { return [] }
    var ids: [Int] = []
    var rest = Substring(text)
    while let start = rest.range(of: "<Section ") {
      let tagEnd = rest[start.upperBound...].firstIndex(of: ">") ?? rest.endIndex
      let tag = String(rest[start.lowerBound..<tagEnd])
      if let id = attribute("id", in: tag).flatMap(Int.init) { ids.append(id) }
      rest = rest[tagEnd...]
    }
    return ids
  }

  /// Turns the Plex Home PIN on (4 digits) or off (`newPIN` empty) for the
  /// profile signed in with `token`. A managed profile's PIN is set by the
  /// owner: pass `managedID` and the owner's token.
  public func setPIN(
    _ newPIN: String, currentPIN: String?, userID: Int, managedID: Int? = nil, token: String
  ) async throws {
    var request: URLRequest
    if let managedID {
      request = URLRequest(
        url: PlexAccountClient.apiBase.appending(
          plexPath: "/home/users/restricted/\(managedID)", query: [.init(name: "pin", value: newPIN)]))
      request.httpMethod = "POST"
    } else {
      var query = [URLQueryItem(name: "pin", value: newPIN)]
      if let currentPIN, !currentPIN.isEmpty { query.append(.init(name: "currentPin", value: currentPIN)) }
      request = URLRequest(url: Self.v1Base.appending(plexPath: "/home/users/\(userID)", query: query))
      request.httpMethod = "PUT"
    }
    request.apply(headers: info.headers(token: token))
    do {
      _ = try await send(request)
    } catch PlexError.unauthorized where currentPIN != nil {
      throw PlexHomeError.wrongPIN
    }
  }

  /// `name="value"` in an XML tag.
  static func attribute(_ name: String, in text: String) -> String? {
    var search = Substring(text)
    while let range = search.range(of: "\(name)=\"") {
      // A whole attribute name: the character before it is a space (or the start).
      let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
      let after = search[range.upperBound...]
      if before == nil || before == " " || before == "\n" || before == "\t",
        let end = after.firstIndex(of: "\"")
      {
        return String(after[..<end])
      }
      search = after
    }
    return nil
  }

  private func send(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await transport.send(request)
    switch response.statusCode {
    case 200..<300: return data
    case 401, 403: throw PlexError.unauthorized
    default: throw PlexError.http(response.statusCode)
    }
  }
}

/// What Astra keeps on each profile itself (KP's Edit Profile): a nickname,
/// the glass colour behind the initial, and whether a photo was chosen.
public struct ProfileLook: Codable, Sendable, Equatable {
  public var nickname: String?
  /// Index into `ProfileLook.colours`; nil picks one from the profile's id.
  public var colour: Int?
  public var hasPhoto: Bool

  public init(nickname: String? = nil, colour: Int? = nil, hasPhoto: Bool = false) {
    self.nickname = nickname
    self.colour = colour
    self.hasPhoto = hasPhoto
  }

  /// The glass tints, top-left light to bottom-right deep (no purple: KP's rule).
  /// Orange, teal, blue, amber, green, red, grey.
  public static let colours: [(light: UInt32, deep: UInt32)] = [
    (0xFFA050, 0xD65612), (0x5AE1C8, 0x108274), (0x82AFFF, 0x285ADC), (0xFFDC6E, 0xCD8C0A),
    (0x78DC78, 0x1E8C3C), (0xFF786E, 0xC82828), (0xDCDCE1, 0x6E6E76),
  ]

  /// The colour to draw: the one chosen, else a steady pick from the profile's key.
  public func colourIndex(for key: String) -> Int {
    if let colour, Self.colours.indices.contains(colour) { return colour }
    let sum = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    return sum % Self.colours.count
  }

  /// The letter on the face: the name's first letter, upper-cased (two for "KP"-style names).
  public static func initials(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.first else { return "?" }
    let words = trimmed.split(whereSeparator: { $0 == " " })
    if words.count == 1, trimmed.count <= 3, trimmed == trimmed.uppercased(), trimmed.allSatisfy(\.isLetter) {
      return trimmed
    }
    return String(first).uppercased()
  }
}

/// Settings each profile keeps for itself: theme, subtitle look and the
/// audio / subtitle languages. Switching saves the current values under the
/// old profile and puts back the new profile's (a profile that has never
/// been used keeps what's there now).
public enum ProfileSettings {
  public static let keys = [
    "astra.appearance.appTheme", PlaybackLanguage.audioKey, PlaybackLanguage.subtitleKey,
    SubtitlePreference.storageKey,
  ]

  static func stored(_ key: String, profile: String) -> String { "astra.profile.\(profile).\(key)" }
  static let savedMarker = "astra.profile.saved"

  public static func swap(from old: String?, to new: String, defaults: UserDefaults = .standard) {
    if let old {
      for key in keys {
        let target = stored(key, profile: old)
        if let value = defaults.object(forKey: key) {
          defaults.set(value, forKey: target)
        } else {
          defaults.removeObject(forKey: target)
        }
      }
      defaults.set(true, forKey: stored(savedMarker, profile: old))
    }
    guard old != new, defaults.bool(forKey: stored(savedMarker, profile: new)) else { return }
    for key in keys {
      if let value = defaults.object(forKey: stored(key, profile: new)) {
        defaults.set(value, forKey: key)
      } else {
        defaults.removeObject(forKey: key)
      }
    }
  }
}
