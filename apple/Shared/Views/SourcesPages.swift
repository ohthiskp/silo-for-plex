import AstraKit
import SwiftUI

#if !os(tvOS)
  import AuthenticationServices
#endif

// Settings → Sources (KP's mockup, 2026-12-01, "ship it"): every source next
// to Plex. A list grouped into Media servers, Cloud and Network; Add Source as
// a grid of logo tiles; after a cloud sign-in, a folder picker where each
// folder is Movies or Shows; and a page per source with its counts, Scan Now,
// folders and Remove. Coloured brand logos (option A). Rows sit on quiet
// cards (Apple's guidance: no glass on content); only the buttons float.

// MARK: - Logos

extension SourceKind {
  /// The brand logo in SourceLogos.xcassets; shares use an SF Symbol instead.
  var logoAsset: String? {
    switch self {
    case .plex: "source-plex"
    case .jellyfin: "source-jellyfin"
    case .emby: "source-emby"
    case .googleDrive: "source-googledrive"
    case .dropbox: "source-dropbox"
    case .oneDrive: "source-onedrive"
    case .box: "source-box"
    case .pCloud: "source-pcloud"
    case .yandexDisk: "source-yandexdisk"
    case .smb, .webdav: nil
    }
  }

  var symbol: String {
    switch self {
    case .smb: "externaldrive.connected.to.line.below"
    case .webdav: "globe"
    default: "cloud"
    }
  }

  /// The short name on an Add Source tile.
  var tileTitle: String {
    switch self {
    case .smb: "SMB"
    default: title
    }
  }

  /// Apple TV signs in with a code on another device, which only some services offer.
  var signsInWithCode: Bool { self == .oneDrive || self == .yandexDisk }
}

/// A source's logo: the brand mark in colour, or a white symbol for shares.
struct SourceLogo: View {
  let kind: SourceKind
  var size: CGFloat

  var body: some View {
    if let asset = kind.logoAsset {
      Image(asset)
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    } else {
      Image(systemName: kind.symbol)
        .font(.system(size: size * 0.74, weight: .medium))
        .foregroundStyle(Astra.Color.ink)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
  }
}

/// The logo on a soft rounded tile, as at the start of a source row.
struct SourceLogoTile: View {
  let kind: SourceKind
  var side: CGFloat = 44

  var body: some View {
    SourceLogo(kind: kind, size: side * 0.6)
      .frame(width: side, height: side)
      .background(RoundedRectangle(cornerRadius: side * 0.28, style: .continuous).fill(Astra.Color.ink.opacity(0.1)))
  }
}

/// The dot before a source's status line.
struct SourceHealthDot: View {
  var health: SourceHealth

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: 7, height: 7)
      .accessibilityHidden(true)
  }

  private var color: Color {
    switch health {
    case .ready: Color(red: 0.2, green: 0.78, blue: 0.35)
    case .working: Astra.Color.ink
    case .failed: Color(red: 1, green: 0.62, blue: 0.04)
    case .off: Astra.Color.ink.opacity(0.3)
    }
  }
}

extension SourceKind.Category {
  /// Media servers, then cloud, then network, as KP's mockup lists them.
  static let shownOrder: [SourceKind.Category] = [.mediaServer, .cloud, .networkShare]

  var title: String {
    switch self {
    case .mediaServer: "Media servers"
    case .cloud: "Cloud"
    case .networkShare: "Network"
    }
  }
}

extension FolderContent {
  /// The short tag on a folder row.
  var tag: String { self == .movies ? "Movies" : "Shows" }
}

#if !os(tvOS)

  // MARK: - Shared pieces (iPhone and Mac)

  private enum SourceMetrics {
    #if os(macOS)
      static let name: CGFloat = 14.5
      static let line: CGFloat = 12.5
      static let section: CGFloat = 12
      static let body: CGFloat = 13
      static let rowHeight: CGFloat = 54
      static let tile: CGFloat = 36
      static let corner: CGFloat = 14
      static let gridTile: CGFloat = 92
    #else
      static let name: CGFloat = 16
      static let line: CGFloat = 13
      static let section: CGFloat = 13
      static let body: CGFloat = 14
      static let rowHeight: CGFloat = 62
      static let tile: CGFloat = 44
      static let corner: CGFloat = 22
      static let gridTile: CGFloat = 0
    #endif
  }

  /// A titled card of rows: a quiet fill and hairline, as Settings uses.
  struct SourceCard<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: SourceMetrics.corner, style: .continuous) }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        if let title { SourceSectionTitle(title: title) }
        VStack(spacing: 0) { content }
          .background(Self.shape.fill(Astra.Color.ink.opacity(0.07)))
          .overlay(Self.shape.strokeBorder(Astra.Color.hairline, lineWidth: 1))
          .clipShape(Self.shape)
        if let footer {
          Text(footer)
            .astraFont(size: SourceMetrics.line)
            .foregroundStyle(Astra.Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  struct SourceSectionTitle: View {
    var title: String

    var body: some View {
      Text(title.uppercased())
        .astraFont(size: SourceMetrics.section, weight: .semibold)
        .tracking(0.3)
        .foregroundStyle(Astra.Color.muted)
        .padding(.leading, 6)
        .accessibilityAddTraits(.isHeader)
    }
  }

  /// Logo tile, name, status line with its dot, optional progress, chevron.
  struct SourceRow: View {
    var kind: SourceKind
    var name: String
    var line: String
    var health: SourceHealth
    var working = false
    var chevron = true
    var selected = false

    var body: some View {
      HStack(spacing: 12) {
        SourceLogoTile(kind: kind, side: SourceMetrics.tile)
        VStack(alignment: .leading, spacing: 3) {
          Text(name)
            .astraFont(size: SourceMetrics.name, weight: .semibold)
            .foregroundStyle(Astra.Color.ink)
            .lineLimit(1)
          HStack(spacing: 6) {
            SourceHealthDot(health: health)
            Text(line)
              .astraFont(size: SourceMetrics.line)
              .foregroundStyle(Astra.Color.muted)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 8)
        if chevron {
          Image(systemName: "chevron.right")
            .astraFont(size: 13, weight: .semibold)
            .foregroundStyle(Astra.Color.muted)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .frame(minHeight: SourceMetrics.rowHeight)
      .background(Astra.Color.ink.opacity(selected ? 0.12 : 0))
      .contentShape(Rectangle())
      .sourceHairline()
    }
  }

  extension View {
    /// A hairline along the top of a card row; the first sits under the card's edge.
    fileprivate func sourceHairline() -> some View {
      overlay(alignment: .top) { Rectangle().fill(Astra.Color.hairline).frame(height: 1) }
    }
  }

  /// A white pill for the main action, a glass pill for the others.
  struct SourcePillButton: View {
    var title: String
    var primary = false
    var disabled = false
    var action: () -> Void

    var body: some View {
      Button(action: action) {
        Text(title)
          .astraFont(size: SourceMetrics.name, weight: .semibold)
          .foregroundStyle(primary ? Astra.Color.onSelection : Astra.Color.ink)
          .frame(maxWidth: .infinity)
          .frame(height: primary ? 50 : 46)
          .background {
            if primary {
              Capsule().fill(Astra.Color.selection)
            } else {
              Capsule().fill(Astra.Color.ink.opacity(0.001)).astraGlass(in: Capsule(), interactive: true)
            }
          }
          .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .disabled(disabled)
      .opacity(disabled ? 0.45 : 1)
    }
  }

  /// Movies | Shows, for a folder that's picked.
  struct FolderContentSwitch: View {
    @Binding var content: FolderContent

    var body: some View {
      HStack(spacing: 0) {
        ForEach(FolderContent.allCases) { option in
          Button {
            withAnimation(Astra.Motion.fast) { content = option }
          } label: {
            Text(option.tag)
              .astraFont(size: 12, weight: .semibold)
              .foregroundStyle(option == content ? Astra.Color.onSelection : Astra.Color.ink.opacity(0.65))
              .padding(.horizontal, 10)
              .padding(.vertical, 5)
              .background(Capsule().fill(option == content ? Astra.Color.selection : .clear))
              .contentShape(Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(option == content ? .isSelected : [])
        }
      }
      .padding(2)
      .background(Capsule().fill(Astra.Color.ink.opacity(0.1)))
    }
  }

  // MARK: - Sources list

  /// The sources, grouped: your Plex server, then Jellyfin/Emby, cloud and network.
  struct SourcesList: View {
    @Environment(AppModel.self) private var app
    /// Mac: rows select instead of pushing.
    var selection: Binding<String?>?

    var body: some View {
      VStack(alignment: .leading, spacing: 22) {
        ForEach(SourceKind.Category.shownOrder, id: \.self) { category in
          let configs = app.sources.configs.filter { $0.kind.category == category }
          if category == .mediaServer || !configs.isEmpty {
            SourceCard(title: category.title) {
              if category == .mediaServer { plexRow }
              ForEach(configs) { config in row(config) }
            }
          }
        }
      }
    }

    private static let plexID = "plex"

    @ViewBuilder private var plexRow: some View {
      let row = SourceRow(
        kind: .plex, name: app.server?.serverName ?? "Plex",
        line: app.server == nil ? "Not signed in" : "Plex · your server",
        health: app.health?.state == .connected ? .ready : .off,
        chevron: selection == nil, selected: selection?.wrappedValue == Self.plexID)
      if let selection {
        Button { selection.wrappedValue = Self.plexID } label: { row }.buttonStyle(.plain)
      } else {
        NavigationLink { PlexSourcePage() } label: { row }.buttonStyle(.plain)
      }
    }

    @ViewBuilder private func row(_ config: SourceConfig) -> some View {
      let row = SourceRow(
        kind: config.kind, name: config.name, line: app.sources.line(for: config),
        health: app.sources.health(config), working: app.sources.isScanning(config.id),
        chevron: selection == nil, selected: selection?.wrappedValue == config.id)
      if let selection {
        Button { selection.wrappedValue = config.id } label: { row }.buttonStyle(.plain)
      } else {
        NavigationLink { SourceDetailPage(id: config.id) } label: { row }.buttonStyle(.plain)
      }
    }
  }

  /// Plex in the Sources list: the server Astra signed in to.
  struct PlexSourceDetail: View {
    @Environment(AppModel.self) private var app

    var body: some View {
      VStack(alignment: .leading, spacing: 18) {
        SourceHeader(
          kind: .plex, name: app.server?.serverName ?? "Plex",
          line: app.server == nil ? "Not signed in" : "Connected · your Plex server",
          health: app.health?.state == .connected ? .ready : .off)
        SourceCard(footer: "Plex keeps its own watched state and progress. Astra always plays the original file.") {
          SourceInfoRow(title: "Address", value: app.server?.baseURL.host() ?? "—")
          if let url = app.server?.baseURL {
            SourceInfoRow(title: "Connection", value: ConnectionKind.classify(url).title)
          }
        }
        SourcePillButton(title: "Change Server") { Task { await app.chooseServer() } }
      }
    }
  }

  struct PlexSourcePage: View {
    var body: some View {
      SourcesScroll { PlexSourceDetail() }
        .sourcesTitle("Plex")
    }
  }

  struct SourceInfoRow: View {
    var title: String
    var value: String

    var body: some View {
      HStack {
        Text(title)
          .astraFont(size: SourceMetrics.name, weight: .medium)
          .foregroundStyle(Astra.Color.ink)
        Spacer(minLength: 8)
        Text(value)
          .astraFont(size: SourceMetrics.body)
          .foregroundStyle(Astra.Color.muted)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 48)
      .sourceHairline()
    }
  }

  /// A page's scrolling column with Astra's background.
  struct SourcesScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 22) { content }
          .padding(.horizontal, 16)
          .padding(.top, 8)
          .padding(.bottom, 120)
          #if os(macOS)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 24)
          #endif
      }
      .scrollIndicators(.never)
      .astraPageBackground()
    }
  }

  extension View {
    fileprivate func sourcesTitle(_ title: String) -> some View {
      #if os(iOS)
        self.navigationTitle(title)
          .navigationBarTitleDisplayMode(.inline)
          .toolbar(.visible, for: .navigationBar)
      #else
        self.navigationTitle(title)
      #endif
    }
  }

  /// iPhone: Settings → Sources.
  struct SourcesPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
      SourcesScroll {
        Text("Everything from every source shows up together in Home and Library. Astra always plays the original file.")
          .astraFont(size: SourceMetrics.body)
          .foregroundStyle(Astra.Color.muted)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 6)
        SourcesList()
        NavigationLink {
          AddSourcePage()
        } label: {
          Label("Add Source", systemImage: "plus")
            .astraFont(size: SourceMetrics.name, weight: .semibold)
            .foregroundStyle(Astra.Color.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .astraGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
      }
      .sourcesTitle("Sources")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          NavigationLink {
            AddSourcePage()
          } label: {
            Image(systemName: "plus")
          }
          .accessibilityLabel("Add Source")
        }
      }
    }
  }

  // MARK: - Add Source

  /// The kinds as logo tiles, three across, in their groups.
  struct AddSourcePage: View {
    @Environment(AppModel.self) private var app
    #if !os(tvOS)
      @Environment(\.webAuthenticationSession) private var webAuth
    #endif
    @State private var form: SourceKind?
    @State private var picker: FolderPickerTarget?
    @State private var opened: String?
    @State private var signingIn: SourceKind?
    @State private var error: String?
    @State private var plex = false

    var body: some View {
      SourcesScroll {
        ForEach(SourceKind.Category.shownOrder, id: \.self) { category in
          VStack(alignment: .leading, spacing: 10) {
            SourceSectionTitle(title: category.title)
            LazyVGrid(columns: columns, spacing: 16) {
              ForEach(SourceKind.kinds(in: category)) { kind in
                AddSourceTile(
                  kind: kind, available: app.sources.isAvailable(kind), working: signingIn == kind
                ) { choose(kind) }
              }
            }
          }
        }
        if let error {
          Text(error)
            .astraFont(size: SourceMetrics.body)
            .foregroundStyle(Astra.Color.ink)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SourceCard<EmptyView>.shape.fill(Astra.Color.ink.opacity(0.08)))
        }
        Text("Media servers bring their own watched state. Cloud and network folders are matched to TMDB by Astra.")
          .astraFont(size: SourceMetrics.line)
          .foregroundStyle(Astra.Color.muted)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 6)
      }
      .sourcesTitle("Add Source")
      .navigationDestination(item: $form) { kind in
        switch kind {
        case .jellyfin, .emby: AddMediaServerPage(kind: kind)
        case .webdav: AddWebDAVPage { id in picker = FolderPickerTarget(id: id, opensSource: true) }
        default: AddSharePage(existing: nil)
        }
      }
      .navigationDestination(item: $opened) { id in SourceDetailPage(id: id) }
      .navigationDestination(isPresented: $plex) { PlexSourcePage() }
      .sheet(item: $picker) { target in
        FolderPickerSheet(id: target.id) { added in
          picker = nil
          if added && target.opensSource { opened = target.id }
        }
      }
    }

    private var columns: [GridItem] {
      #if os(macOS)
        [GridItem(.adaptive(minimum: SourceMetrics.gridTile, maximum: 130), spacing: 14)]
      #else
        Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
      #endif
    }

    private func choose(_ kind: SourceKind) {
      error = nil
      switch kind.category {
      case .mediaServer:
        if kind == .plex { plex = true } else { form = kind }
      case .networkShare:
        form = kind
      case .cloud:
        guard app.sources.isAvailable(kind) else {
          error = "\(kind.title) isn't switched on in this build of Astra yet."
          return
        }
        signIn(kind)
      }
    }

    private func signIn(_ kind: SourceKind) {
      #if !os(tvOS)
        guard signingIn == nil else { return }
        signingIn = kind
        Task {
          defer { signingIn = nil }
          do {
            let request = try app.sources.signInRequest(kind)
            guard let scheme = app.sources.cloudApp(kind)?.callbackScheme else { throw SourceError.notFound }
            let callback = try await webAuth.authenticate(using: request.url, callbackURLScheme: scheme)
            let id = try await app.sources.completeSignIn(request, callback: callback)
            picker = FolderPickerTarget(id: id, opensSource: true)
          } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
            // Closed the sign-in page: nothing to say.
          } catch {
            self.error = "Couldn't sign in to \(kind.title): \(PlexError.describe(error))"
          }
        }
      #endif
    }
  }

  /// One kind on the Add Source grid: its logo on a glass tile, its name under it.
  private struct AddSourceTile: View {
    let kind: SourceKind
    var available: Bool
    var working: Bool
    var action: () -> Void

    var body: some View {
      Button(action: action) {
        VStack(spacing: 8) {
          ZStack {
            SourceLogo(kind: kind, size: 34)
              .opacity(working ? 0.25 : 1)
            if working { ProgressView() }
          }
          .frame(maxWidth: .infinity)
          .frame(height: tileHeight)
          .astraGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
          .overlay(alignment: .topTrailing) {
            if !available {
              Text("SOON")
                .astraFont(size: 9.5, weight: .bold)
                .tracking(0.4)
                .foregroundStyle(Astra.Color.ink.opacity(0.8))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(Astra.Color.ink.opacity(0.14)))
                .padding(7)
            }
          }
          Text(kind.tileTitle)
            .astraFont(size: 13, weight: .semibold)
            .foregroundStyle(Astra.Color.ink.opacity(0.9))
            .lineLimit(1)
        }
        .opacity(available ? 1 : 0.45)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(kind.title)
      .accessibilityHint(available ? "" : "Not available yet")
    }

    private var tileHeight: CGFloat {
      #if os(macOS)
        72
      #else
        92
      #endif
    }
  }

  // MARK: - Folder picker

  struct FolderPickerTarget: Identifiable, Hashable {
    var id: String
    /// After a new sign-in, adding opens the source's page.
    var opensSource = false
  }

  /// The folders picked so far, across the pages of the picker.
  @MainActor @Observable final class FolderSelection {
    struct Pick: Hashable {
      var share: String
      var path: String
      var content: FolderContent
    }

    var picks: [String: Pick] = [:]

    static func key(_ share: String, _ path: String) -> String { share + "\u{1F}" + path }

    func content(_ share: String, _ path: String) -> FolderContent? { picks[Self.key(share, path)]?.content }

    func toggle(_ share: String, _ path: String) {
      let key = Self.key(share, path)
      if picks[key] == nil {
        let name = path.lowercased()
        let guess: FolderContent = ["tv", "show", "series", "anime"].contains { name.contains($0) } ? .shows : .movies
        picks[key] = Pick(share: share, path: path, content: guess)
      } else {
        picks[key] = nil
      }
    }

    func set(_ share: String, _ path: String, _ content: FolderContent) {
      picks[Self.key(share, path)]?.content = content
    }
  }

  /// Picks folders of a file source, each as Movies or Shows. A sheet with its
  /// own navigation, so drilling into folders and Add both stay inside it.
  struct FolderPickerSheet: View {
    let id: String
    var done: (Bool) -> Void
    @Environment(AppModel.self) private var app
    @State private var selection = FolderSelection()
    @State private var adding = false

    var body: some View {
      NavigationStack {
        FolderPickerPage(id: id, root: nil, path: "", selection: selection)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel") { done(false) }
            }
          }
          .safeAreaInset(edge: .bottom) {
            SourcePillButton(title: addTitle, primary: true, disabled: selection.picks.isEmpty || adding) { add() }
              .padding(.horizontal, 16)
              .padding(.bottom, 10)
          }
      }
      #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
      #endif
    }

    private var addTitle: String {
      switch selection.picks.count {
      case 0: "Pick Folders"
      case 1: "Add 1 Folder"
      default: "Add \(selection.picks.count) Folders"
      }
    }

    private func add() {
      adding = true
      Task {
        for pick in selection.picks.values.sorted(by: { $0.path < $1.path }) {
          await app.sources.addFolder(to: id, share: pick.share, path: pick.path, content: pick.content)
        }
        done(true)
      }
    }
  }

  /// CI screenshots: the picker for the demo Google Drive, three folders picked.
  struct FolderPickerDemoPage: View {
    @State private var selection: FolderSelection = {
      let selection = FolderSelection()
      selection.toggle("", "Movies")
      selection.toggle("", "TV")
      selection.toggle("", "4K Remux")
      return selection
    }()

    var body: some View {
      FolderPickerPage(id: "demogd1", root: nil, path: "", selection: selection)
        .safeAreaInset(edge: .bottom) {
          SourcePillButton(title: "Add 3 Folders", primary: true) {}
            .padding(.horizontal, 16)
            .padding(.bottom, 90)
        }
    }
  }

  /// One level of the picker: the roots (My Drive, shared drives) at the top,
  /// then the folders inside. Tap a row to pick it; its chevron goes inside.
  struct FolderPickerPage: View {
    let id: String
    let root: ShareRoot?
    let path: String
    let selection: FolderSelection
    @Environment(AppModel.self) private var app
    @State private var roots: [ShareRoot]?
    @State private var folders: [String: [String]] = [:]
    @State private var error: String?

    var body: some View {
      SourcesScroll {
        if root == nil, let config = app.sources.configs.first(where: { $0.id == id }) {
          HStack(spacing: 12) {
            SourceLogoTile(kind: config.kind, side: 36)
            VStack(alignment: .leading, spacing: 2) {
              Text(config.kind.usesWebSignIn ? "Signed in" : config.name)
                .astraFont(size: 15, weight: .semibold)
                .foregroundStyle(Astra.Color.ink)
              Text("Read-only · Astra never changes your files")
                .astraFont(size: 12.5)
                .foregroundStyle(Astra.Color.muted)
            }
          }
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(SourceCard<EmptyView>.shape.fill(Astra.Color.ink.opacity(0.07)))
          Text("Pick the folders that hold movies or shows. Astra finds the titles and artwork.")
            .astraFont(size: SourceMetrics.body)
            .foregroundStyle(Astra.Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
        }
        if let error {
          Text(error)
            .astraFont(size: SourceMetrics.body)
            .foregroundStyle(Astra.Color.muted)
        } else if let roots {
          ForEach(roots) { root in
            SourceCard(title: roots.count > 1 || self.root != nil ? title(root) : nil) {
              if let list = folders[root.id] {
                if list.isEmpty {
                  Text("No folders inside.")
                    .astraFont(size: SourceMetrics.body)
                    .foregroundStyle(Astra.Color.muted)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(list, id: \.self) { folder in
                  FolderPickRow(id: id, root: root, path: folder, selection: selection)
                }
              } else {
                ProgressView().padding(16).frame(maxWidth: .infinity)
              }
            }
          }
        } else {
          ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
        }
      }
      .sourcesTitle(pageTitle)
      .task { await load() }
    }

    private var pageTitle: String {
      if let root, !path.isEmpty { return path.split(separator: "/").last.map(String.init) ?? root.title }
      return app.sources.configs.first { $0.id == id }?.kind.title ?? "Folders"
    }

    private func title(_ root: ShareRoot) -> String {
      path.isEmpty ? root.title : "\(root.title) / \(path)"
    }

    private func load() async {
      guard roots == nil else { return }
      do {
        let shown: [ShareRoot]
        if let root { shown = [root] } else { shown = try await app.sources.roots(id) }
        roots = shown
        for item in shown {
          folders[item.id] = try await app.sources.folders(in: id, share: item.id, path: path)
        }
      } catch {
        self.error = PlexError.describe(error)
      }
    }
  }

  private struct FolderPickRow: View {
    let id: String
    let root: ShareRoot
    let path: String
    let selection: FolderSelection

    var body: some View {
      let picked = selection.content(root.id, path)
      HStack(spacing: 10) {
        Button {
          withAnimation(Astra.Motion.fast) { selection.toggle(root.id, path) }
        } label: {
          HStack(spacing: 10) {
            ZStack {
              Circle()
                .strokeBorder(Astra.Color.ink.opacity(picked == nil ? 0.35 : 0), lineWidth: 1.6)
              if picked != nil {
                Circle().fill(Astra.Color.selection)
                Image(systemName: "checkmark")
                  .font(.system(size: 11, weight: .heavy))
                  .foregroundStyle(Astra.Color.onSelection)
              }
            }
            .frame(width: 22, height: 22)
            Image(systemName: "folder.fill")
              .font(.system(size: 17))
              .foregroundStyle(Astra.Color.ink.opacity(picked == nil ? 0.45 : 0.9))
            Text(name)
              .astraFont(size: 15, weight: picked == nil ? .medium : .semibold)
              .foregroundStyle(Astra.Color.ink.opacity(picked == nil ? 0.75 : 1))
              .lineLimit(1)
            Spacer(minLength: 6)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked != nil ? .isSelected : [])
        if let picked {
          FolderContentSwitch(
            content: Binding(get: { picked }, set: { selection.set(root.id, path, $0) }))
        }
        NavigationLink {
          FolderPickerPage(id: id, root: root, path: path, selection: selection)
        } label: {
          Image(systemName: "chevron.right")
            .astraFont(size: 13, weight: .semibold)
            .foregroundStyle(Astra.Color.muted)
            .frame(width: 28, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(name)")
      }
      .padding(.leading, 14)
      .padding(.trailing, 8)
      .frame(minHeight: 54)
      .sourceHairline()
    }

    private var name: String { path.split(separator: "/").last.map(String.init) ?? path }
  }

  // MARK: - One source

  /// The logo, name and status line at the top of a source's page.
  struct SourceHeader: View {
    var kind: SourceKind
    var name: String
    var line: String
    var health: SourceHealth

    var body: some View {
      #if os(macOS)
        HStack(spacing: 16) {
          SourceLogo(kind: kind, size: 34)
            .frame(width: 64, height: 64)
            .astraGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          VStack(alignment: .leading, spacing: 4) {
            Text(name)
              .astraFont(size: 24, weight: .bold)
              .foregroundStyle(Astra.Color.ink)
            status
          }
        }
      #else
        VStack(spacing: 6) {
          SourceLogo(kind: kind, size: 44)
            .frame(width: 76, height: 76)
            .astraGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
          Text(name)
            .astraFont(size: 26, weight: .bold)
            .foregroundStyle(Astra.Color.ink)
            .multilineTextAlignment(.center)
            .padding(.top, 8)
          status
        }
        .frame(maxWidth: .infinity)
      #endif
    }

    private var status: some View {
      HStack(spacing: 6) {
        SourceHealthDot(health: health)
        Text(line)
          .astraFont(size: 14)
          .foregroundStyle(Astra.Color.muted)
          .lineLimit(2)
      }
    }
  }

  /// The source's page body, used pushed on iPhone and beside the list on the Mac.
  struct SourceDetail: View {
    let id: String
    var onRemove: () -> Void = {}
    @Environment(AppModel.self) private var app
    @State private var confirmRemove = false
    @State private var picker: FolderPickerTarget?

    private var config: SourceConfig? { app.sources.configs.first { $0.id == id } }

    var body: some View {
      if let config {
        VStack(alignment: .leading, spacing: 18) {
          SourceHeader(kind: config.kind, name: config.name, line: statusLine(config), health: app.sources.health(config))
          if config.kind.isMediaServer {
            mediaServer(config)
          } else {
            fileSource(config)
          }
          SourceCard {
            HStack {
              Text("Show in Astra")
                .astraFont(size: SourceMetrics.name, weight: .medium)
                .foregroundStyle(Astra.Color.ink)
              Spacer()
              Toggle(
                "Show in Astra", isOn: Binding(get: { config.enabled }, set: { app.sources.setEnabled(id, $0) })
              )
              .labelsHidden()
              .tint(Astra.Color.switchOn)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
          }
          Button(role: .destructive) {
            confirmRemove = true
          } label: {
            Text("Remove \(config.kind.isMediaServer || config.kind == .smb || config.kind == .webdav ? config.name : config.kind.title)")
              .astraFont(size: SourceMetrics.name, weight: .semibold)
              .foregroundStyle(Color(red: 1, green: 0.27, blue: 0.23))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 8)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        .confirmationDialog("Remove \(config.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
          Button("Remove", role: .destructive) {
            app.sources.remove(id)
            onRemove()
          }
        } message: {
          Text("Its titles leave Astra. Nothing is deleted on the server, share or drive.")
        }
        .sheet(item: $picker) { target in
          FolderPickerSheet(id: target.id) { _ in picker = nil }
        }
      }
    }

    private func statusLine(_ config: SourceConfig) -> String {
      guard config.enabled else { return "Off" }
      switch app.sources.status[id] {
      case .working(let text): return text
      case .failed(let text): return text
      default: break
      }
      var parts = ["Connected"]
      if config.kind.usesWebSignIn { parts.append("read-only") }
      if !config.kind.isMediaServer, let scanned = app.sources.summary(id).scannedAt {
        parts.append(SourceSummary.ago(scanned))
      }
      return parts.joined(separator: " · ")
    }

    @ViewBuilder private func mediaServer(_ config: SourceConfig) -> some View {
      SourcePillButton(title: "Refresh Libraries", primary: true) {
        Task { await app.sources.refreshLibraries(id) }
      }
      SourceCard(
        title: "Libraries",
        footer: "Watched state and progress stay in sync with the server. Astra plays the original file, never a transcode."
      ) {
        ForEach(config.libraries) { library in
          SourceInfoRow(title: library.title, value: library.type == "movie" ? "Movies" : "Shows")
        }
      }
      SourceCard(title: "Server") {
        SourceInfoRow(title: "Address", value: config.address)
        if !config.username.isEmpty { SourceInfoRow(title: "User", value: config.username) }
      }
    }

    @ViewBuilder private func fileSource(_ config: SourceConfig) -> some View {
      let summary = app.sources.summary(id)
      HStack(spacing: 0) {
        stat(summary.movies, "Movies")
        divider
        stat(summary.shows, "Shows")
        divider
        stat(summary.unmatched, "Unmatched")
      }
      .padding(.vertical, 14)
      .background(SourceCard<EmptyView>.shape.fill(Astra.Color.ink.opacity(0.07)))
      .overlay(SourceCard<EmptyView>.shape.strokeBorder(Astra.Color.hairline, lineWidth: 1))
      HStack(spacing: 10) {
        SourcePillButton(
          title: app.sources.isScanning(id) ? "Scanning…" : "Scan Now", primary: true,
          disabled: app.sources.isScanning(id) || config.folders.isEmpty
        ) { app.sources.scan(id) }
        SourcePillButton(title: "Add Folder") { picker = FolderPickerTarget(id: id) }
      }
      SourceCard(
        title: "Folders",
        footer: config.folders.isEmpty
          ? "Add the folders that hold your movies and shows."
          : "Astra looks for new files every 6 hours, matches them on TMDB and keeps watched state on this device."
      ) {
        ForEach(config.folders) { folder in
          HStack(spacing: 12) {
            Image(systemName: "folder.fill")
              .font(.system(size: 15))
              .foregroundStyle(Astra.Color.ink)
              .frame(width: 34, height: 34)
              .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Astra.Color.ink.opacity(0.1)))
            VStack(alignment: .leading, spacing: 2) {
              Text(folder.title)
                .astraFont(size: SourceMetrics.name, weight: .semibold)
                .foregroundStyle(Astra.Color.ink)
                .lineLimit(1)
              Text(folderLine(folder, count: summary.titles[folder.id] ?? 0))
                .astraFont(size: SourceMetrics.line)
                .foregroundStyle(Astra.Color.muted)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(folder.content.tag)
              .astraFont(size: 12, weight: .semibold)
              .foregroundStyle(Astra.Color.ink.opacity(0.8))
              .padding(.horizontal, 9)
              .padding(.vertical, 4)
              .background(Capsule().fill(Astra.Color.ink.opacity(0.12)))
          }
          .padding(.horizontal, 14)
          .frame(minHeight: 58)
          .contentShape(Rectangle())
          .sourceHairline()
          .contextMenu {
            Button("Remove Folder", role: .destructive) { app.sources.removeFolder(folder.id, from: id) }
          }
        }
      }
    }

    private func folderLine(_ folder: SourceFolder, count: Int) -> String {
      let titles = folder.content == .shows ? (count == 1 ? "1 show" : "\(count) shows") : (count == 1 ? "1 title" : "\(count) titles")
      return folder.share.isEmpty || folder.share.hasPrefix("demo") ? titles : "\(folder.share) · \(titles)"
    }

    private func stat(_ value: Int, _ label: String) -> some View {
      VStack(spacing: 2) {
        Text("\(value)")
          .astraFont(size: 22, weight: .bold)
          .monospacedDigit()
          .foregroundStyle(Astra.Color.ink)
        Text(label)
          .astraFont(size: 12)
          .foregroundStyle(Astra.Color.muted)
      }
      .frame(maxWidth: .infinity)
    }

    private var divider: some View {
      Rectangle().fill(Astra.Color.hairline).frame(width: 1, height: 32)
    }
  }

  /// iPhone: one source, pushed from the list.
  struct SourceDetailPage: View {
    let id: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      SourcesScroll {
        SourceDetail(id: id) { dismiss() }
      }
      .sourcesTitle("")
    }
  }

  // MARK: - Mac: Settings → Sources

  #if os(macOS)
    /// The list in the middle, the chosen source on the right (KP's mockup).
    struct MacSourcesPane: View {
      @Environment(AppModel.self) private var app
      @State private var selected: String? = "plex"

      var body: some View {
        HStack(alignment: .top, spacing: 24) {
          VStack(alignment: .leading, spacing: 14) {
            SourcesList(selection: $selected)
            NavigationLink {
              AddSourcePage()
            } label: {
              Label("Add Source", systemImage: "plus")
                .astraFont(size: 14, weight: .semibold)
                .foregroundStyle(Astra.Color.ink)
                .padding(.horizontal, 6)
            }
            .buttonStyle(.plain)
          }
          .frame(width: 280)
          Group {
            if selected == "plex" || app.sources.configs.first(where: { $0.id == selected }) == nil {
              PlexSourceDetail()
            } else if let selected {
              SourceDetail(id: selected) { self.selected = "plex" }
                .id(selected)
            }
          }
          .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .task {
          // CI screenshots: show the first cloud drive.
          if Demo.isOn, let first = app.sources.configs.first { selected = first.id }
        }
      }
    }
  #endif

  // MARK: - Forms: Jellyfin/Emby, SMB, WebDAV

  /// Jellyfin or Emby: address, username and password.
  struct AddMediaServerPage: View {
    let kind: SourceKind
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
      SourceFormPage(title: "Add \(kind.title)", kind: kind) {
        SourceField(title: "Address", prompt: "192.168.1.20:8096", text: $address, url: true)
        SourceField(title: "Username", prompt: "Username", text: $username)
        SourceField(title: "Password", prompt: "Password", text: $password, secure: true)
      } footer: {
        "The address you open \(kind.title) at in a browser. The password goes to your server only; Astra keeps its sign-in in the Keychain."
      } action: {
        SourcePillButton(
          title: working ? "Signing In…" : "Sign In", primary: true,
          disabled: working || address.trimmingCharacters(in: .whitespaces).isEmpty || username.isEmpty
        ) { signIn() }
        SourceFormError(text: error)
      }
    }

    private func signIn() {
      working = true
      error = nil
      Task {
        do {
          try await app.sources.addMediaServer(kind: kind, address: address, username: username, password: password)
          dismiss()
        } catch {
          self.error = PlexError.describe(error)
        }
        working = false
      }
    }
  }

  /// WebDAV: the folder's address and sign-in, then the folder picker.
  struct AddWebDAVPage: View {
    var added: (String) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
      SourceFormPage(title: "Add WebDAV", kind: .webdav) {
        SourceField(title: "Address", prompt: "https://cloud.example.com/remote.php/dav/files/me", text: $address, url: true)
        SourceField(title: "Username", prompt: "Username", text: $username)
        SourceField(title: "Password", prompt: "Password", text: $password, secure: true)
      } footer: {
        "Nextcloud, ownCloud or a NAS's WebDAV folder. Astra only reads; it never changes or deletes files."
      } action: {
        SourcePillButton(
          title: working ? "Connecting…" : "Connect", primary: true,
          disabled: working || address.trimmingCharacters(in: .whitespaces).isEmpty
        ) { connect() }
        SourceFormError(text: error)
      }
    }

    private func connect() {
      working = true
      error = nil
      Task {
        do {
          let id = try await app.sources.addWebDAV(address: address, username: username, password: password)
          dismiss()
          added(id)
        } catch {
          self.error = PlexError.describe(error)
        }
        working = false
      }
    }
  }

  /// SMB: the server and sign-in, then a share, then a folder in it.
  struct AddSharePage: View {
    let existing: SourceConfig?
    @Environment(AppModel.self) private var app
    @State private var host = ""
    @State private var username = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var shares: [String]?

    var body: some View {
      SourceFormPage(title: "Add Network Share", kind: .smb) {
        SourceField(title: "Server", prompt: "nas.local or 192.168.1.20", text: $host, url: true)
        SourceField(title: "Username", prompt: "Leave empty for guest", text: $username)
        SourceField(title: "Password", prompt: "Password", text: $password, secure: true)
      } footer: {
        "Your NAS, Mac or PC's file sharing. Astra only reads; it never changes or deletes files."
      } action: {
        SourcePillButton(
          title: working ? "Connecting…" : (shares == nil ? "Connect" : "Connect Again"), primary: true,
          disabled: working || host.trimmingCharacters(in: .whitespaces).isEmpty
        ) { connect() }
        SourceFormError(text: error)
        if let shares {
          SourceCard(title: "Shares", footer: "Pick the share, then the folder with your movies or shows.") {
            if shares.isEmpty {
              Text("This server doesn't share any folders with this user.")
                .astraFont(size: SourceMetrics.body)
                .foregroundStyle(Astra.Color.muted)
                .padding(16)
            }
            ForEach(shares, id: \.self) { share in
              NavigationLink {
                ShareFolderPage(login: login, share: share, path: "")
              } label: {
                SourceFolderLinkRow(title: share)
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }

    private var login: ShareLogin {
      ShareLogin(name: existing?.name ?? "", host: host, username: username, password: password, existingID: existing?.id)
    }

    private func connect() {
      working = true
      error = nil
      Task {
        do {
          shares = try await app.sources.shareNames(login)
        } catch {
          self.error = PlexError.describe(error)
        }
        working = false
      }
    }
  }

  /// One folder of an SMB share being added: its subfolders, and Use This Folder.
  struct ShareFolderPage: View {
    let login: ShareLogin
    let share: String
    let path: String
    @Environment(AppModel.self) private var app
    @State private var folders: [String]?
    @State private var error: String?
    @State private var content: FolderContent = .movies
    @State private var added = false

    var body: some View {
      SourcesScroll {
        SourceCard(title: path.isEmpty ? share : "\(share) / \(path)") {
          HStack {
            Text("Holds")
              .astraFont(size: SourceMetrics.name, weight: .medium)
              .foregroundStyle(Astra.Color.ink)
            Spacer()
            FolderContentSwitch(content: $content)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 52)
        }
        SourcePillButton(title: added ? "Added" : "Use This Folder", primary: true, disabled: added) {
          Task {
            await app.sources.addShare(login: login, share: share, path: path, content: content)
            added = true
          }
        }
        if added {
          Text("Astra is looking for titles; they appear in Library as they're found.")
            .astraFont(size: SourceMetrics.line)
            .foregroundStyle(Astra.Color.muted)
        }
        SourceCard(title: "Folders inside") {
          if let folders {
            if folders.isEmpty {
              Text("No folders inside.")
                .astraFont(size: SourceMetrics.body)
                .foregroundStyle(Astra.Color.muted)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(folders, id: \.self) { folder in
              NavigationLink {
                ShareFolderPage(login: login, share: share, path: folder)
              } label: {
                SourceFolderLinkRow(title: folder.split(separator: "/").last.map(String.init) ?? folder)
              }
              .buttonStyle(.plain)
            }
          } else if let error {
            Text(error).astraFont(size: SourceMetrics.body).foregroundStyle(Astra.Color.muted).padding(16)
          } else {
            ProgressView().padding(16).frame(maxWidth: .infinity)
          }
        }
      }
      .sourcesTitle(path.split(separator: "/").last.map(String.init) ?? share)
      .task {
        guard folders == nil else { return }
        do {
          folders = try await app.sources.folders(login, share: share, path: path)
        } catch {
          self.error = PlexError.describe(error)
        }
      }
    }
  }

  private struct SourceFolderLinkRow: View {
    var title: String

    var body: some View {
      HStack(spacing: 12) {
        Image(systemName: "folder.fill")
          .font(.system(size: 16))
          .foregroundStyle(Astra.Color.ink.opacity(0.85))
        Text(title)
          .astraFont(size: SourceMetrics.name, weight: .medium)
          .foregroundStyle(Astra.Color.ink)
          .lineLimit(1)
        Spacer(minLength: 8)
        Image(systemName: "chevron.right")
          .astraFont(size: 13, weight: .semibold)
          .foregroundStyle(Astra.Color.muted)
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 50)
      .contentShape(Rectangle())
      .sourceHairline()
    }
  }

  /// A sign-in form: the kind's logo, its fields on a card, a footer, then the action.
  private struct SourceFormPage<Fields: View, Action: View>: View {
    var title: String
    var kind: SourceKind
    @ViewBuilder var fields: Fields
    var footer: () -> String
    @ViewBuilder var action: Action

    var body: some View {
      SourcesScroll {
        SourceLogo(kind: kind, size: 40)
          .frame(width: 72, height: 72)
          .astraGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
          .frame(maxWidth: .infinity)
        SourceCard(footer: footer()) { fields }
        action
      }
      .sourcesTitle(title)
    }
  }

  private struct SourceField: View {
    var title: String
    var prompt: String
    @Binding var text: String
    var url = false
    var secure = false

    var body: some View {
      HStack(spacing: 12) {
        Text(title)
          .astraFont(size: SourceMetrics.name, weight: .medium)
          .foregroundStyle(Astra.Color.ink)
          .frame(width: 92, alignment: .leading)
        Group {
          if secure {
            SecureField(title, text: $text, prompt: Text(prompt))
          } else {
            TextField(title, text: $text, prompt: Text(prompt))
              .autocorrectionDisabled()
              #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(url ? .URL : .default)
              #endif
          }
        }
        .textFieldStyle(.plain)
        .astraFont(size: SourceMetrics.name)
        .foregroundStyle(Astra.Color.ink)
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 50)
      .sourceHairline()
    }
  }

  private struct SourceFormError: View {
    var text: String?

    var body: some View {
      if let text {
        Text(text)
          .astraFont(size: SourceMetrics.line)
          .foregroundStyle(Astra.Color.muted)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 6)
      }
    }
  }

#endif
