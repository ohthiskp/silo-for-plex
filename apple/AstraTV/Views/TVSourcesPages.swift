import AstraKit
import CoreImage.CIFilterBuiltins
import SwiftUI

// Apple TV: Settings → Sources → Add Source (KP's mockup, 2026-12-01). The
// same logo tiles as iPhone, lifted by focus. A cloud drive signs in with a
// code entered on a phone (QR or address), which only OneDrive and Yandex
// Disk offer; the others sign in on iPhone or Mac.

// MARK: - Add Source grid

struct TVAddSourcePage: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 30) {
        Text("Add Source")
          .font(.system(size: 57, weight: .bold))
          .foregroundStyle(Astra.Color.ink)
        ForEach(SourceKind.Category.shownOrder, id: \.self) { category in
          let kinds = shown(category)
          if !kinds.isEmpty {
            VStack(alignment: .leading, spacing: 22) {
              Text(category.title.uppercased())
                .font(.system(size: 24, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Astra.Color.muted)
              HStack(spacing: 40) {
                ForEach(kinds) { kind in
                  NavigationLink {
                    destination(kind)
                  } label: {
                    SourceLogo(kind: kind, size: 64)
                      .frame(width: 230, height: 150)
                      .background(Astra.Color.ink.opacity(0.08))
                  }
                  .buttonStyle(.card)
                  .overlay(alignment: .bottom) {
                    Text(kind.tileTitle)
                      .font(.system(size: 24, weight: .semibold))
                      .foregroundStyle(Astra.Color.ink.opacity(0.8))
                      .offset(y: 44)
                  }
                  .padding(.bottom, 44)
                  .accessibilityLabel(kind.title)
                }
              }
            }
          }
        }
        Text("Google Drive, Dropbox, Box and pCloud sign in on iPhone or Mac.")
          .font(.system(size: 25))
          .foregroundStyle(Astra.Color.muted)
      }
      .padding(.horizontal, TVLayout.leading)
      .padding(.vertical, 60)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollClipDisabled()
    .astraPageBackground()
  }

  /// Plex is the app's own sign-in; cloud drives only where Apple TV can sign in.
  private func shown(_ category: SourceKind.Category) -> [SourceKind] {
    SourceKind.kinds(in: category).filter { kind in
      switch kind.category {
      case .mediaServer: kind != .plex
      case .networkShare: true
      case .cloud: kind.signsInWithCode && app.sources.isAvailable(kind)
      }
    }
  }

  @ViewBuilder private func destination(_ kind: SourceKind) -> some View {
    switch kind {
    case .jellyfin, .emby: TVMediaServerForm(kind: kind)
    case .smb: TVShareForm()
    case .webdav: TVWebDAVForm()
    default: TVCodeSignInPage(kind: kind)
    }
  }
}

// MARK: - Code sign-in

/// "Scan the code with your iPhone": a QR code and the code to type, then the folder picker.
struct TVCodeSignInPage: View {
  let kind: SourceKind
  @Environment(AppModel.self) private var app
  @State private var code: DeviceCode?
  @State private var error: String?
  @State private var added: String?

  var body: some View {
    HStack(alignment: .center, spacing: 110) {
      VStack(alignment: .leading, spacing: 0) {
        SourceLogo(kind: kind, size: 64)
          .frame(width: 120, height: 120)
          .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Astra.Color.ink.opacity(0.1)))
        Text("Sign in to \(kind.title)")
          .font(.system(size: 58, weight: .bold))
          .foregroundStyle(Astra.Color.ink)
          .padding(.top, 34)
        Text("Scan the code with your iPhone and sign in there. Astra on this Apple TV connects as soon as you're done.")
          .font(.system(size: 28))
          .foregroundStyle(Astra.Color.muted)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: 780, alignment: .leading)
          .padding(.top, 18)
        if let code {
          Text("Or open \(code.verificationURL.host() ?? code.verificationURL.absoluteString) and enter")
            .font(.system(size: 24))
            .foregroundStyle(Astra.Color.muted)
            .padding(.top, 40)
          Text(code.userCode)
            .font(.system(size: 56, weight: .bold))
            .tracking(8)
            .foregroundStyle(Astra.Color.ink)
            .padding(.top, 10)
          HStack(spacing: 14) {
            ProgressView()
            Text("Waiting for sign-in…")
          }
          .font(.system(size: 24))
          .foregroundStyle(Astra.Color.muted)
          .padding(.top, 40)
        } else if let error {
          Text(error)
            .font(.system(size: 26))
            .foregroundStyle(Astra.Color.ink)
            .padding(.top, 40)
        } else {
          ProgressView().padding(.top, 40)
        }
      }
      if let code, let qr = SourceQRCode.image((code.verificationURLComplete ?? code.verificationURL).absoluteString) {
        qr
          .resizable()
          .frame(width: 440, height: 440)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          .padding(34)
          .background(RoundedRectangle(cornerRadius: 40, style: .continuous).fill(Astra.Color.ink.opacity(0.1)))
      }
    }
    .padding(.horizontal, 180)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .astraPageBackground()
    // Focus needs somewhere to land; Menu goes back.
    .focusable()
    .navigationDestination(item: $added) { id in TVFolderPickerPage(id: id, root: nil, path: "") }
    .task { await signIn() }
  }

  private func signIn() async {
    if Demo.isOn {
      code = DeviceCode(
        userCode: "K7QM-4RTX", verificationURL: URL(string: "https://microsoft.com/devicelogin")!,
        verificationURLComplete: nil, deviceCode: "", interval: 5, expiresAt: Date().addingTimeInterval(900))
      return
    }
    do {
      let code = try await app.sources.startDeviceSignIn(kind)
      self.code = code
      added = try await app.sources.finishDeviceSignIn(kind, code: code)
    } catch is CancellationError {
    } catch {
      self.code = nil
      self.error = "Couldn't sign in to \(kind.title): \(PlexError.describe(error))"
    }
  }
}

enum SourceQRCode {
  static func image(_ text: String) -> Image? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
      let image = CIContext().createCGImage(output, from: output.extent)
    else { return nil }
    return Image(decorative: image, scale: 1).interpolation(.none)
  }
}

// MARK: - Folder picker

/// Each folder cycles Off → Movies → Shows with Select; Open goes inside it.
struct TVFolderPickerPage: View {
  let id: String
  let root: ShareRoot?
  let path: String
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var roots: [ShareRoot]?
  @State private var folders: [String: [String]] = [:]
  @State private var picks: [String: (root: String, content: FolderContent)] = [:]
  @State private var error: String?
  @State private var adding = false

  var body: some View {
    SettingsForm {
      Section {
        Button(addTitle) { add() }
          .disabled(picks.isEmpty || adding)
      } footer: {
        Text("Select a folder to mark it Movies, then Shows, then off. Astra finds the titles and artwork.")
      }
      if let error {
        Section { Text(error) }
      }
      ForEach(roots ?? []) { root in
        Section {
          ForEach(folders[root.id] ?? [], id: \.self) { folder in
            Button {
              cycle(root.id, folder)
            } label: {
              HStack {
                Image(systemName: picks[key(root.id, folder)] == nil ? "circle" : "checkmark.circle.fill")
                Text(folder.split(separator: "/").last.map(String.init) ?? folder)
                Spacer()
                if let pick = picks[key(root.id, folder)] { Text(pick.content.tag) }
              }
            }
          }
          ForEach(folders[root.id] ?? [], id: \.self) { folder in
            NavigationLink("Open \(folder.split(separator: "/").last.map(String.init) ?? folder)") {
              TVFolderPickerPage(id: id, root: root, path: folder)
            }
          }
        } header: {
          Text(path.isEmpty ? root.title : "\(root.title) / \(path)")
        }
      }
      if roots == nil && error == nil {
        Section { ProgressView() }
      }
    }
    .task { await load() }
  }

  private var addTitle: String {
    switch picks.count {
    case 0: "Pick Folders"
    case 1: "Add 1 Folder"
    default: "Add \(picks.count) Folders"
    }
  }

  private func key(_ root: String, _ path: String) -> String { root + "\u{1F}" + path }

  private func cycle(_ root: String, _ path: String) {
    let key = key(root, path)
    switch picks[key]?.content {
    case nil: picks[key] = (root, .movies)
    case .movies: picks[key] = (root, .shows)
    case .shows: picks[key] = nil
    }
  }

  private func add() {
    adding = true
    Task {
      for (key, pick) in picks {
        let path = String(key.split(separator: "\u{1F}", omittingEmptySubsequences: false).last ?? "")
        await app.sources.addFolder(to: id, share: pick.root, path: path, content: pick.content)
      }
      dismiss()
    }
  }

  private func load() async {
    guard roots == nil else { return }
    do {
      let shown: [ShareRoot]
      if let root { shown = [root] } else { shown = try await app.sources.roots(id) }
      for item in shown {
        folders[item.id] = try await app.sources.folders(in: id, share: item.id, path: path)
      }
      roots = shown
    } catch {
      self.error = PlexError.describe(error)
    }
  }
}

// MARK: - One source

struct TVSourceDetailPage: View {
  let id: String
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var confirmRemove = false

  private var config: SourceConfig? { app.sources.configs.first { $0.id == id } }

  var body: some View {
    SettingsForm {
      if let config {
        Section {
          LabeledContent("Status", value: app.sources.line(for: config))
          if config.kind.isFileSource {
            let summary = app.sources.summary(id)
            LabeledContent("Movies", value: "\(summary.movies)")
            LabeledContent("Shows", value: "\(summary.shows)")
            LabeledContent("Unmatched", value: "\(summary.unmatched)")
          } else {
            LabeledContent("Address", value: config.address)
          }
        } header: {
          Text(config.name)
        }
        Section {
          Toggle("Show in Astra", isOn: Binding(get: { config.enabled }, set: { app.sources.setEnabled(id, $0) }))
        }
        if config.kind.isMediaServer {
          Section {
            ForEach(config.libraries) { library in
              LabeledContent(library.title, value: library.type == "movie" ? "Movies" : "Shows")
            }
            Button("Refresh Libraries") { Task { await app.sources.refreshLibraries(id) } }
          } header: {
            Text("Libraries")
          }
        } else {
          Section {
            ForEach(config.folders) { folder in
              LabeledContent(folder.title, value: folder.content.tag)
                .contextMenu {
                  Button("Remove Folder", role: .destructive) { app.sources.removeFolder(folder.id, from: id) }
                }
            }
            Button(app.sources.isScanning(id) ? "Scanning…" : "Scan Now") { app.sources.scan(id) }
              .disabled(app.sources.isScanning(id))
            NavigationLink("Add Folder") { TVFolderPickerPage(id: id, root: nil, path: "") }
          } header: {
            Text("Folders")
          } footer: {
            Text("Astra looks for new files every 6 hours. Hold Select on a folder to remove it.")
          }
        }
        Section {
          Button("Remove Source", role: .destructive) { confirmRemove = true }
        }
      }
    }
    .confirmationDialog("Remove \(config?.name ?? "this source")?", isPresented: $confirmRemove, titleVisibility: .visible) {
      Button("Remove", role: .destructive) {
        app.sources.remove(id)
        dismiss()
      }
    } message: {
      Text("Its titles leave Astra. Nothing is deleted on the server, share or drive.")
    }
  }
}

// MARK: - Forms

struct TVMediaServerForm: View {
  let kind: SourceKind
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @State private var username = ""
  @State private var password = ""
  @State private var working = false
  @State private var error: String?

  var body: some View {
    SettingsForm {
      Section {
        TextField("Address (192.168.1.20:8096)", text: $address)
        TextField("Username", text: $username)
        SecureField("Password", text: $password)
      } header: {
        Text("Add \(kind.title)")
      } footer: {
        Text("The address you open \(kind.title) at in a browser. Astra keeps its sign-in in the Keychain.")
      }
      Section {
        Button(working ? "Signing In…" : "Sign In") {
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
        .disabled(working || address.isEmpty || username.isEmpty)
        if let error { Text(error) }
      }
    }
  }
}

struct TVWebDAVForm: View {
  @Environment(AppModel.self) private var app
  @State private var address = ""
  @State private var username = ""
  @State private var password = ""
  @State private var working = false
  @State private var error: String?
  @State private var added: String?

  var body: some View {
    SettingsForm {
      Section {
        TextField("Address (https://…)", text: $address)
        TextField("Username", text: $username)
        SecureField("Password", text: $password)
      } header: {
        Text("Add WebDAV")
      } footer: {
        Text("Nextcloud, ownCloud or a NAS's WebDAV folder. Astra only reads.")
      }
      Section {
        Button(working ? "Connecting…" : "Connect") {
          working = true
          error = nil
          Task {
            do {
              added = try await app.sources.addWebDAV(address: address, username: username, password: password)
            } catch {
              self.error = PlexError.describe(error)
            }
            working = false
          }
        }
        .disabled(working || address.isEmpty)
        if let error { Text(error) }
      }
    }
    .navigationDestination(item: $added) { id in TVFolderPickerPage(id: id, root: nil, path: "") }
  }
}

/// SMB: the server and sign-in, then a share, then a folder in it.
struct TVShareForm: View {
  @Environment(AppModel.self) private var app
  @State private var host = ""
  @State private var username = ""
  @State private var password = ""
  @State private var working = false
  @State private var error: String?
  @State private var shares: [String]?

  var body: some View {
    SettingsForm {
      Section {
        TextField("Server (nas.local)", text: $host)
        TextField("Username (empty for guest)", text: $username)
        SecureField("Password", text: $password)
      } header: {
        Text("Add Network Share")
      } footer: {
        Text("Your NAS, Mac or PC's file sharing. Astra only reads.")
      }
      Section {
        Button(working ? "Connecting…" : "Connect") {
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
        .disabled(working || host.isEmpty)
        if let error { Text(error) }
      }
      if let shares {
        Section {
          ForEach(shares, id: \.self) { share in
            NavigationLink(share) { TVShareFolderPage(login: login, share: share, path: "") }
          }
        } header: {
          Text("Shares")
        }
      }
    }
  }

  private var login: ShareLogin {
    ShareLogin(name: "", host: host, username: username, password: password, existingID: nil)
  }
}

struct TVShareFolderPage: View {
  let login: ShareLogin
  let share: String
  let path: String
  @Environment(AppModel.self) private var app
  @State private var folders: [String]?
  @State private var content: FolderContent = .movies
  @State private var added = false

  var body: some View {
    SettingsForm {
      Section {
        Button("Holds: \(content.title)") { content = content == .movies ? .shows : .movies }
        Button(added ? "Added" : "Use This Folder") {
          Task {
            await app.sources.addShare(login: login, share: share, path: path, content: content)
            added = true
          }
        }
        .disabled(added)
      } header: {
        Text(path.isEmpty ? share : "\(share) / \(path)")
      }
      Section {
        ForEach(folders ?? [], id: \.self) { folder in
          NavigationLink(folder.split(separator: "/").last.map(String.init) ?? folder) {
            TVShareFolderPage(login: login, share: share, path: folder)
          }
        }
        if folders == nil { ProgressView() }
      } header: {
        Text("Folders inside")
      }
    }
    .task {
      guard folders == nil else { return }
      folders = (try? await app.sources.folders(login, share: share, path: path)) ?? []
    }
  }
}
