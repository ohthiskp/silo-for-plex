import AstraKit
import SwiftUI

#if !os(tvOS)
  import PhotosUI
#endif

// Profiles (KP, 2026-12-05, mockups OKed): "Who's watching?", a face at the
// top left of Home that switches in one tap, a PIN pad, and Edit Profile
// where any photo (or the initial on tinted glass) is the face.

extension EnvironmentValues {
  /// A face is hovered (Mac) or focused (Apple TV): it lifts and gets the white ring.
  @Entry var profileLifted: Bool = false
}

private enum ProfileMetrics {
  #if os(tvOS)
    static let pickerFace: CGFloat = 176
    static let panelFace: CGFloat = 92
    static let pinFace: CGFloat = 130
    static let titleSize: CGFloat = 50
    static let nameSize: CGFloat = 26
  #elseif os(macOS)
    static let pickerFace: CGFloat = 130
    static let panelFace: CGFloat = 56
    static let pinFace: CGFloat = 104
    static let titleSize: CGFloat = 38
    static let nameSize: CGFloat = 18
  #else
    static let pickerFace: CGFloat = 124
    static let panelFace: CGFloat = 64
    static let pinFace: CGFloat = 84
    static let titleSize: CGFloat = 32
    static let nameSize: CGFloat = 17
  #endif
}

// MARK: - The face

/// A profile's face as Liquid Glass: their photo, or their initial on
/// tinted glass, with a bright rim and a soft highlight. `user` nil is Add.
struct ProfileFace: View {
  @Environment(AppModel.self) private var app
  @Environment(\.profileLifted) private var lifted
  var user: PlexHomeUser?
  var size: CGFloat
  /// The profile in use (white ring, as in the mockups).
  var ringed = false

  var body: some View {
    let profiles = app.profiles
    ZStack {
      if let user {
        if let data = profiles.photo(user), let image = PlatformImage(data: data) {
          Image(platformImage: image).resizable().scaledToFill()
        } else {
          let colour = ProfileLook.colours[profiles.look(user).colourIndex(for: user.key)]
          LinearGradient(
            colors: [Color(hex: colour.light, opacity: 0.9), Color(hex: colour.deep, opacity: 0.8)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
          let initials = ProfileLook.initials(profiles.name(user))
          Text(initials)
            .font(.system(size: size * (initials.count > 1 ? 0.36 : 0.42), weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
        }
      } else {
        Image(systemName: "plus")
          .font(.system(size: size * 0.32, weight: .light))
          .foregroundStyle(.white.opacity(0.85))
      }
    }
    .frame(width: size, height: size)
    .background { if user == nil { Circle().fill(.white.opacity(0.06)) } }
    .clipShape(Circle())
    .background { if user == nil { Color.clear.astraGlass(in: Circle(), variant: .clear) } }
    // The glass: a soft highlight top-left and a bright rim.
    .overlay {
      if user != nil {
        Circle()
          .fill(
            RadialGradient(
              colors: [.white.opacity(0.36), .clear], center: UnitPoint(x: 0.32, y: 0.12), startRadius: 0,
              endRadius: size * 0.55)
          )
          .allowsHitTesting(false)
      }
    }
    .overlay {
      if user == nil {
        Circle().strokeBorder(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
      } else {
        Circle().strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.65), .white.opacity(0.1), .white.opacity(0.3)],
            startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: 1.5)
      }
    }
    .overlay {
      if ringed || lifted {
        Circle().stroke(.white, lineWidth: max(2, size * 0.03)).padding(-size * 0.07)
      }
    }
    .shadow(color: .black.opacity(0.35), radius: size * 0.12, y: size * 0.06)
    .accessibilityHidden(true)
  }
}

/// A face with its name under it (and a lock if it has a PIN).
struct ProfileFaceButton: View {
  @Environment(AppModel.self) private var app
  var user: PlexHomeUser?
  var size: CGFloat
  var nameSize: CGFloat
  var ringsCurrent = false
  var action: () -> Void
  @State private var confirmDelete = false

  var body: some View {
    let profiles = app.profiles
    let name = user.map(profiles.name) ?? "Add"
    Button(action: action) {
      VStack(spacing: size * 0.13) {
        ProfileFace(user: user, size: size, ringed: ringsCurrent && user?.id == profiles.currentID)
          .overlay {
            if let user, profiles.switching == user.id { ProgressView().tint(.white) }
          }
        HStack(spacing: 5) {
          Text(name).lineLimit(1)
          if user?.protected == true {
            Image(systemName: "lock.fill").font(.system(size: nameSize * 0.7, weight: .semibold)).opacity(0.75)
          }
        }
        .font(.system(size: nameSize, weight: .semibold))
        .foregroundStyle(user == nil ? Color.white.opacity(0.55) : Color.white)
      }
      .frame(minWidth: size)
      .contentShape(Rectangle())
    }
    .buttonStyle(ProfileFaceButtonStyle())
    .disabled(profiles.switching != nil)
    .contextMenu {
      if let user, ProfilesModel.isLocal(user) {
        Button("Delete Profile", systemImage: "trash", role: .destructive) { confirmDelete = true }
      }
    }
    .confirmationDialog(
      "Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible
    ) {
      Button("Delete Profile", role: .destructive) {
        if let user { Task { await app.deleteProfile(user) } }
      }
    } message: {
      Text("Their Continue Watching and watched marks on this device go too.")
    }
    .accessibilityLabel(user == nil ? "Add Profile" : "\(name)\(user?.protected == true ? ", PIN" : "")")
  }
}

struct ProfileFaceButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    ProfileFaceButtonBody(configuration: configuration)
  }
}

private struct ProfileFaceButtonBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.isFocused) private var focused
  @State private var hovering = false

  var body: some View {
    let lifted = focused || hovering
    configuration.label
      .environment(\.profileLifted, lifted)
      .scaleEffect(configuration.isPressed ? 0.95 : (lifted ? 1.08 : 1))
      .offset(y: lifted ? -4 : 0)
      #if os(macOS)
        .onHover { hovering = $0 }
      #endif
      .focusEffectDisabled()
      .animation(.snappy(duration: 0.25), value: lifted)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

// MARK: - Top-left button (iPhone and Mac; Apple TV has its own in the top bar)

/// Home's profile face (iPhone: top right, KP 2026-12-06; Mac: top left) (KP: "a profile
/// icon"): one tap opens the switcher, one tap on a face switches.
struct ProfileButton: View {
  @Environment(AppModel.self) private var app
  var size: CGFloat
  @State private var open = false

  var body: some View {
    if let user = app.profiles.current {
      Button {
        #if os(iOS)
          // KP (2026-12-05): the iPhone popover never opened from Home's top
          // bar, so a tap goes straight to Who's Watching.
          app.profiles.showPicker = true
        #else
          open.toggle()
        #endif
      } label: {
        ProfileFace(user: user, size: size)
      }
      .buttonStyle(ProfileFaceButtonStyle())
      .accessibilityLabel("\(app.profiles.name(user)), switch profile")
      #if os(macOS)
        .popover(isPresented: $open, arrowEdge: .bottom) {
          ProfileSwitcherPanel { open = false }
            .environment(app)
            .presentationCompactAdaptation(.popover)
            .preferredColorScheme(.dark)
        }
      #endif
      // CI screenshot: `-AstraDemoProfiles bubble` opens it once Home is up.
      .task {
        guard Demo.isOn, UserDefaults.standard.string(forKey: "AstraDemoProfiles") == "bubble",
          (try? await Task.pause(3)) != nil
        else { return }
        open = true
      }
    }
  }
}

/// The glass bubble from the face: everyone, Add, then Edit Profiles and
/// Show Who's Watching.
struct ProfileSwitcherPanel: View {
  @Environment(AppModel.self) private var app
  var close: () -> Void

  var body: some View {
    let profiles = app.profiles
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: ProfileMetrics.panelFace * 0.35) {
        ForEach(profiles.users) { user in
          ProfileFaceButton(
            user: user, size: ProfileMetrics.panelFace, nameSize: ProfileMetrics.panelFace * 0.21,
            ringsCurrent: true
          ) {
            Task {
              if await app.chooseProfile(user) { close() } else if profiles.pinFor != nil { close() }
            }
          }
        }
        ProfileFaceButton(user: nil, size: ProfileMetrics.panelFace, nameSize: ProfileMetrics.panelFace * 0.21) {
          close()
          profiles.showAdd = true
        }
      }
      .padding(.horizontal, 6)
      .padding(.vertical, ProfileMetrics.panelFace * 0.2)

      if let error = profiles.error {
        Text(error)
          .font(.system(size: ProfileMetrics.panelFace * 0.2))
          .foregroundStyle(.white.opacity(0.7))
          .fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 8)
      }

      Rectangle().fill(.white.opacity(0.14)).frame(height: 1)
      #if !os(tvOS)
        row("Edit Profiles", chevron: true) {
          close()
          profiles.showEditor = true
        }
      #endif
      row("Show Who's Watching") {
        close()
        profiles.showPicker = true
      }
    }
    .padding(ProfileMetrics.panelFace * 0.28)
    .frame(minWidth: ProfileMetrics.panelFace * 4.4)
    #if os(tvOS)
      .background {
        RoundedRectangle(cornerRadius: 34, style: .continuous).fill(.black.opacity(0.35))
          .astraGlass(in: RoundedRectangle(cornerRadius: 34, style: .continuous))
      }
    #endif
  }

  private func row(_ title: String, chevron: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack {
        Text(title)
        Spacer()
        if chevron { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).opacity(0.5) }
      }
      .font(.system(size: ProfileMetrics.panelFace * 0.25, weight: .medium))
      .foregroundStyle(.white)
      .padding(.vertical, ProfileMetrics.panelFace * 0.17)
      .padding(.horizontal, 6)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Who's watching? and the PIN pad

/// Full screen over the app: "Who's watching?" or the PIN pad.
struct ProfileScreens: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    ZStack {
      ProfileBackdrop()
      if let user = app.profiles.pinFor {
        ProfilePINView(user: user) { pin in await app.chooseProfile(user, pin: pin) }
          .transition(.opacity.combined(with: .scale(scale: 0.96)))
      } else {
        WhoIsWatchingView()
          .transition(.opacity)
      }
    }
    .environment(\.colorScheme, .dark)
    .animation(.snappy(duration: 0.3), value: app.profiles.pinFor)
  }
}

/// The hero's art, frosted and dimmed (plain black on OLED).
struct ProfileBackdrop: View {
  @Environment(\.ambient) private var ambient

  var body: some View {
    ZStack {
      Color.black
      if let ambient {
        AmbientBackdrop(library: ambient.library, item: ambient.item)
      }
      RadialGradient(colors: [.black.opacity(0.1), .black.opacity(0.6)], center: .center, startRadius: 0, endRadius: 900)
    }
    .ignoresSafeArea()
  }
}

struct WhoIsWatchingView: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let profiles = app.profiles
    VStack(spacing: 0) {
      Spacer()
      Text("Who's watching?")
        .font(.system(size: ProfileMetrics.titleSize, weight: .bold))
        .foregroundStyle(.white)
        .padding(.bottom, ProfileMetrics.pickerFace * 0.42)
      faces
      if let error = profiles.error {
        Text(error)
          .font(.system(size: ProfileMetrics.nameSize * 0.85))
          .foregroundStyle(.white.opacity(0.7))
          .multilineTextAlignment(.center)
          // KP (2026-12-07): it ran off both sides of the screen on one line.
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: ProfileMetrics.pickerFace * 4)
          .padding(.horizontal, 32)
          .padding(.top, 24)
      }
      #if os(iOS)
        Spacer()
      #endif
      #if !os(tvOS)
        Button("Edit Profiles") { profiles.showEditor = true }
          .buttonStyle(ProfileCapsuleButtonStyle())
          .padding(.top, ProfileMetrics.pickerFace * 0.4)
      #endif
      Spacer()
    }
    .padding(.horizontal, 24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    #if os(macOS)
      // 1, 2, 3... pick from the keyboard.
      .focusable()
      .focusEffectDisabled()
      .onKeyPress(phases: .down) { press in
        guard let digit = Int(press.characters), digit >= 1, digit <= profiles.users.count else { return .ignored }
        choose(profiles.users[digit - 1])
        return .handled
      }
    #endif
  }

  @ViewBuilder private var faces: some View {
    let profiles = app.profiles
    #if os(iOS)
      // Two by two; an odd one out (often Add) sits centred on its row.
      let all: [PlexHomeUser?] = profiles.users.map { $0 } + [nil]
      VStack(spacing: 36) {
        ForEach(Array(stride(from: 0, to: all.count, by: 2)), id: \.self) { start in
          HStack(alignment: .top, spacing: 40) {
            ForEach(start..<min(start + 2, all.count), id: \.self) { index in face(all[index]) }
          }
        }
      }
    #else
      HStack(alignment: .top, spacing: ProfileMetrics.pickerFace * 0.48) {
        ForEach(profiles.users) { user in face(user) }
        face(nil)
      }
      #if os(tvOS)
        .focusSection()
      #endif
    #endif
  }

  private func face(_ user: PlexHomeUser?) -> some View {
    ProfileFaceButton(user: user, size: ProfileMetrics.pickerFace, nameSize: ProfileMetrics.nameSize) {
      if let user { choose(user) } else { app.profiles.showAdd = true }
    }
  }

  private func choose(_ user: PlexHomeUser) {
    Task { await app.chooseProfile(user) }
  }
}

/// A 4-digit PIN: a glass number pad on iPhone, a row of digits on Apple TV,
/// typed on the Mac. A wrong PIN shakes and clears.
struct ProfilePINView: View {
  @Environment(AppModel.self) private var app
  let user: PlexHomeUser
  var prompt = "Enter your PIN"
  /// Checks the 4 digits; true closes.
  var submit: (String) async -> Bool
  var cancel: (() -> Void)?

  @State private var digits = ""
  @State private var shakes = 0
  @State private var busy = false
  #if os(macOS)
    @FocusState private var typing: Bool
  #endif

  var body: some View {
    VStack(spacing: 0) {
      Spacer()
      ProfileFace(user: user, size: ProfileMetrics.pinFace)
      Text(app.profiles.name(user))
        .font(.system(size: ProfileMetrics.nameSize * 1.15, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.top, 16)
      Text(app.profiles.error ?? prompt)
        .font(.system(size: ProfileMetrics.nameSize * 0.88))
        .foregroundStyle(.white.opacity(0.6))
        .padding(.top, 4)
      entry
        .modifier(Shake(amount: CGFloat(shakes)))
        .padding(.vertical, ProfileMetrics.pinFace * 0.3)
      pad
      Button("Cancel", action: close)
        .buttonStyle(ProfileCapsuleButtonStyle())
        #if os(macOS)
          // The keys go to the PIN, not to this button.
          .focusable(false)
        #endif
        .padding(.top, 28)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay { if busy { ProgressView().tint(.white).offset(y: ProfileMetrics.pinFace * 1.2) } }
    #if os(tvOS)
      .onExitCommand(perform: close)
    #endif
    #if os(macOS)
      .focusable()
      .focused($typing)
      .focusEffectDisabled()
      .onAppear { typing = true }
      .onKeyPress(phases: .down) { press in
        if press.key == .delete { removeLast(); return .handled }
        if press.key == .escape { close(); return .handled }
        guard press.characters.count == 1, let first = press.characters.first, first.isNumber else { return .ignored }
        type(String(first))
        return .handled
      }
    #endif
  }

  @ViewBuilder private var entry: some View {
    #if os(macOS)
      HStack(spacing: 12) {
        ForEach(0..<4, id: \.self) { index in
          let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
          ZStack {
            if index < digits.count { Circle().fill(.white).frame(width: 14, height: 14) }
          }
          .frame(width: 64, height: 78)
          .background(shape.fill(.white.opacity(0.06)))
          .astraGlass(in: shape, variant: .clear)
          .overlay { if index == digits.count { shape.strokeBorder(.white, lineWidth: 2) } }
        }
      }
    #else
      HStack(spacing: ProfileMetrics.pinFace * 0.18) {
        ForEach(0..<4, id: \.self) { index in
          Circle()
            .fill(index < digits.count ? Color.white : .clear)
            .overlay { Circle().strokeBorder(.white.opacity(0.85), lineWidth: 2) }
            .frame(width: ProfileMetrics.pinFace * 0.17, height: ProfileMetrics.pinFace * 0.17)
        }
      }
    #endif
  }

  @ViewBuilder private var pad: some View {
    #if os(iOS)
      let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]
      VStack(spacing: 16) {
        ForEach(rows, id: \.self) { row in
          HStack(spacing: 24) { ForEach(row, id: \.self) { key($0) } }
        }
        HStack(spacing: 24) {
          Color.clear.frame(width: 78, height: 78)
          key("0")
          Button(action: removeLast) {
            Image(systemName: "delete.left").font(.system(size: 24)).foregroundStyle(.white).frame(width: 78, height: 78)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Delete")
        }
      }
    #elseif os(tvOS)
      HStack(spacing: 14) {
        ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"], id: \.self) { digit in
          Button { type(digit) } label: { Text(digit).font(.system(size: 30, weight: .medium)).frame(width: 66, height: 66) }
            .buttonStyle(ProfileKeyButtonStyle())
        }
        Button(action: removeLast) {
          Image(systemName: "delete.left").font(.system(size: 28)).frame(width: 90, height: 66)
        }
        .buttonStyle(ProfileKeyButtonStyle())
        .accessibilityLabel("Delete")
      }
      .focusSection()
    #else
      EmptyView()
    #endif
  }

  #if os(iOS)
    private func key(_ digit: String) -> some View {
      Button { type(digit) } label: {
        Text(digit)
          .font(.system(size: 34))
          .foregroundStyle(.white)
          .frame(width: 78, height: 78)
          .background(Circle().fill(.white.opacity(0.06)))
          .astraGlass(in: Circle(), variant: .clear, interactive: true)
      }
      .buttonStyle(.plain)
    }
  #endif

  private func type(_ digit: String) {
    guard !busy, digits.count < 4 else { return }
    digits += digit
    guard digits.count == 4 else { return }
    busy = true
    let pin = digits
    Task {
      let ok = await submit(pin)
      busy = false
      if !ok {
        withAnimation(.default) { shakes += 1 }
        digits = ""
      }
    }
  }

  private func removeLast() {
    guard !busy, !digits.isEmpty else { return }
    digits.removeLast()
  }

  private func close() {
    app.profiles.error = nil
    if let cancel { cancel() } else { app.profiles.pinFor = nil }
  }
}

/// A side-to-side shake for a wrong PIN.
private struct Shake: GeometryEffect {
  var amount: CGFloat
  var animatableData: CGFloat {
    get { amount }
    set { amount = newValue }
  }

  func effectValue(size: CGSize) -> ProjectionTransform {
    ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 6), y: 0))
  }
}

/// A quiet glass capsule (Edit Profiles, Cancel).
struct ProfileCapsuleButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    ProfileCapsuleBody(configuration: configuration)
  }
}

private struct ProfileCapsuleBody: View {
  let configuration: ButtonStyleConfiguration
  #if os(tvOS)
    @Environment(\.isFocused) private var focused
  #else
    // Only the TV draws focus; on the Mac it would whiten a button the keyboard happens to sit on.
    private let focused = false
  #endif

  var body: some View {
    configuration.label
      .font(.system(size: ProfileMetrics.nameSize * 0.9, weight: .semibold))
      .foregroundStyle(focused ? Color.black : Color.white)
      .padding(.horizontal, ProfileMetrics.nameSize * 1.3)
      .frame(height: ProfileMetrics.nameSize * 2.5)
      .background {
        if focused {
          Capsule().fill(.white)
        } else {
          Capsule().fill(.black.opacity(0.25)).astraGlass(in: Capsule(), variant: .clear)
        }
      }
      .contentShape(Capsule())
      .scaleEffect(configuration.isPressed ? 0.96 : (focused ? 1.06 : 1))
      .focusEffectDisabled()
      .animation(.snappy(duration: 0.2), value: focused)
  }
}

#if os(tvOS)
  /// A digit on the TV's PIN row: glass, white when focused.
  private struct ProfileKeyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { ProfileKeyBody(configuration: configuration) }
  }

  private struct ProfileKeyBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var focused

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
      configuration.label
        .foregroundStyle(focused ? Color.black : Color.white)
        .background {
          if focused {
            shape.fill(.white).shadow(color: .black.opacity(0.4), radius: 14, y: 8)
          } else {
            shape.fill(.white.opacity(0.06)).astraGlass(in: shape, variant: .clear)
          }
        }
        .scaleEffect(focused ? 1.15 : 1)
        .focusEffectDisabled()
        .animation(.snappy(duration: 0.2), value: focused)
    }
  }
#endif

// MARK: - Add Profile

/// A new profile kept inside Astra (KP, 2026-12-07): nothing changes on Plex.
struct AddProfileView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var busy = false

  var body: some View {
    VStack(spacing: 22) {
      ProfileFace(user: PlexHomeUser(id: 0, uuid: "new-\(name)", title: name.isEmpty ? "?" : name), size: 110)
      Text("Add Profile").font(.system(size: ProfileMetrics.nameSize * 1.4, weight: .bold)).foregroundStyle(.white)
      TextField("Name", text: $name)
        .textFieldStyle(.plain)
        .font(.system(size: ProfileMetrics.nameSize))
        .padding(.horizontal, 18)
        .frame(height: ProfileMetrics.nameSize * 3)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.08)))
        .frame(maxWidth: 420)
        .onSubmit(add)
      Text(
        "They get their own Continue Watching and watched marks, kept by Astra on this device. Nothing changes on your Plex account."
      )
      .font(.system(size: ProfileMetrics.nameSize * 0.78))
      .foregroundStyle(.white.opacity(0.6))
      .multilineTextAlignment(.center)
      .frame(maxWidth: 420)
      if let error = app.profiles.error {
        Text(error).font(.system(size: ProfileMetrics.nameSize * 0.8)).foregroundStyle(.white.opacity(0.8))
          .multilineTextAlignment(.center).frame(maxWidth: 420)
      }
      HStack(spacing: 14) {
        Button("Cancel") { dismiss() }.buttonStyle(ProfileCapsuleButtonStyle())
        Button(busy ? "Adding…" : "Add", action: add)
          .buttonStyle(ProfileCapsuleButtonStyle())
          .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ProfileBackdrop())
    .environment(\.colorScheme, .dark)
    .onAppear { app.profiles.error = nil }
  }

  private func add() {
    guard !busy else { return }
    busy = true
    Task {
      let ok = await app.addProfile(named: name)
      busy = false
      if ok { dismiss() }
    }
  }
}

// MARK: - Edit Profiles (iPhone and Mac)

#if !os(tvOS)
  /// Everyone, to pick one to edit; Add Profile; ask at launch.
  struct EditProfilesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: PlexHomeUser?

    var body: some View {
      @Bindable var profiles = app.profiles
      NavigationStack {
        List {
          Section {
            ForEach(profiles.users) { user in
              NavigationLink {
                EditProfileView(user: user)
              } label: {
                HStack(spacing: 14) {
                  ProfileFace(user: user, size: 44)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(profiles.name(user)).font(.system(size: 17, weight: .semibold))
                    if user.id == profiles.currentID {
                      Text("Watching now").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                  }
                }
                .padding(.vertical, 4)
              }
              .contextMenu {
                if ProfilesModel.isLocal(user) {
                  Button("Delete Profile", systemImage: "trash", role: .destructive) { deleting = user }
                }
              }
              #if os(iOS)
                .swipeActions {
                  if ProfilesModel.isLocal(user) {
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = user }
                  }
                }
              #endif
            }
            Button {
              dismiss()
              profiles.showAdd = true
            } label: {
              Label("Add Profile", systemImage: "plus.circle.fill")
            }
          }
          Section {
            Toggle("Ask who's watching when Astra opens", isOn: $profiles.askAtLaunch)
          } footer: {
            Text("Off: Astra opens straight into the last profile used, on this device.")
          }
        }
        .tint(Astra.Color.switchOn)
        .confirmationDialog(
          "Delete \(deleting.map(profiles.name) ?? "")?",
          isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
          titleVisibility: .visible, presenting: deleting
        ) { user in
          Button("Delete Profile", role: .destructive) { Task { await app.deleteProfile(user) } }
        } message: { _ in
          Text("Their Continue Watching and watched marks on this device go too.")
        }
        .navigationTitle("Edit Profiles")
        .toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
      }
      .preferredColorScheme(.dark)
      #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
      #endif
    }
  }

  /// One profile: any photo or the initial with a glass colour, the name
  /// Astra shows, and for the profile in use its theme and PIN.
  struct EditProfileView: View {
    @Environment(AppModel.self) private var app
    let user: PlexHomeUser
    @State private var pick: PhotosPickerItem?
    @State private var name = ""
    @State private var pinChange: PINChange?
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    enum PINChange: Identifiable {
      case turnOn, turnOff
      var id: Self { self }
    }

    var body: some View {
      let profiles = app.profiles
      let isCurrent = user.id == profiles.currentID
      Form {
        Section {
          VStack(spacing: 18) {
            PhotosPicker(selection: $pick, matching: .images) {
              ProfileFace(user: user, size: 132)
                .overlay(alignment: .bottomTrailing) {
                  Image(systemName: "camera.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .astraGlass(in: Circle(), variant: .clear)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose a photo")
            HStack(spacing: 10) {
              PhotosPicker(selection: $pick, matching: .images) {
                Label("Choose Photo", systemImage: "photo").frame(maxWidth: .infinity)
              }
              .buttonStyle(ProfileCapsuleButtonStyle())
              if profiles.photo(user) != nil {
                Button {
                  profiles.setColour(profiles.look(user).colourIndex(for: user.key), for: user)
                } label: {
                  Label("Use Initial", systemImage: "textformat").frame(maxWidth: .infinity)
                }
                .buttonStyle(ProfileCapsuleButtonStyle())
              }
            }
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
          .listRowBackground(Color.clear)
        }

        Section("Glass colour") {
          HStack {
            ForEach(ProfileLook.colours.indices, id: \.self) { index in
              let colour = ProfileLook.colours[index]
              let chosen = profiles.photo(user) == nil && profiles.look(user).colourIndex(for: user.key) == index
              Button {
                profiles.setColour(index, for: user)
              } label: {
                Circle()
                  .fill(
                    LinearGradient(
                      colors: [Color(hex: colour.light), Color(hex: colour.deep)], startPoint: .topLeading,
                      endPoint: .bottomTrailing)
                  )
                  .frame(width: 32, height: 32)
                  .overlay { if chosen { Circle().stroke(.white, lineWidth: 2.5).padding(-5) } }
                  .frame(maxWidth: .infinity)
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.vertical, 6)
        }

        Section("Name") {
          TextField(user.displayName, text: $name)
            .onSubmit { profiles.setNickname(name, for: user) }
            .onChange(of: name) { profiles.setNickname(name, for: user) }
        }

        if isCurrent {
          Section {
            Picker("Theme", selection: Binding(
              get: { AstraAppearance.shared.appTheme }, set: { AstraAppearance.shared.setTheme($0) })
            ) {
              ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
            }
            Toggle(
              "PIN",
              isOn: Binding(
                get: { profiles.current?.protected ?? false },
                set: { pinChange = $0 ? .turnOn : .turnOff })
            )
          } header: {
            Text("Just for \(profiles.name(user))")
          } footer: {
            Text("Theme, subtitles and languages in Settings are kept for each profile.")
          }
        }

        if ProfilesModel.isLocal(user) {
          Section {
            Button("Delete Profile", role: .destructive) { confirmDelete = true }
          } footer: {
            if let error = profiles.error { Text(error) }
          }
        }

        Section {
        } footer: {
          Text(
            ProfilesModel.isLocal(user)
              ? "\(profiles.name(user))'s Continue Watching and watched marks are kept by Astra on this device and don't change your Plex account. The Watchlist is shared."
              : "This is your Plex account: its Continue Watching and watched marks are Plex's own. The photo stays on this device."
          )
        }
      }
      .formStyle(.grouped)
      .navigationTitle(profiles.name(user))
      .onAppear { name = profiles.look(user).nickname ?? "" }
      .confirmationDialog(
        "Delete \(profiles.name(user))?", isPresented: $confirmDelete, titleVisibility: .visible
      ) {
        Button("Delete Profile", role: .destructive) {
          Task { if await app.deleteProfile(user) { dismiss() } }
        }
      } message: {
        Text("Their Continue Watching and watched marks on this device go too.")
      }
      .onChange(of: pick) {
        guard let pick else { return }
        Task {
          if let data = try? await pick.loadTransferable(type: Data.self) { profiles.setPhoto(data, for: user) }
          self.pick = nil
        }
      }
      .sheet(item: $pinChange) { change in
        ProfilePINView(
          user: user, prompt: change == .turnOn ? "Choose a 4-digit PIN" : "Enter your current PIN",
          submit: { pin in
            let ok = await app.setProfilePIN(change == .turnOn ? pin : "", currentPIN: change == .turnOn ? nil : pin)
            if ok { pinChange = nil }
            return ok
          },
          cancel: { pinChange = nil }
        )
        .background(ProfileBackdrop())
        .environment(\.colorScheme, .dark)
        #if os(macOS)
          .frame(width: 520, height: 520)
        #endif
      }
    }
  }
#endif

// MARK: - Presenting

/// Edit Profiles and Add Profile, presented from wherever is on top.
struct ProfileSheets: ViewModifier {
  @Environment(AppModel.self) private var app
  var enabled: Bool

  func body(content: Content) -> some View {
    let profiles = app.profiles
    content
      #if !os(tvOS)
        .sheet(isPresented: Binding(get: { enabled && profiles.showEditor }, set: { profiles.showEditor = $0 })) {
          EditProfilesView().environment(app)
        }
      #endif
      .sheet(isPresented: Binding(get: { enabled && profiles.showAdd }, set: { profiles.showAdd = $0 })) {
        AddProfileView().environment(app)
      }
  }
}

/// "Who's watching?" and the PIN pad over the whole app: a full-screen
/// cover on iPhone and Apple TV (so nothing under it takes focus), a layer
/// over the window on the Mac.
struct ProfilePresenter: ViewModifier {
  @Environment(AppModel.self) private var app
  var library: LibraryStore

  private var showing: Binding<Bool> {
    Binding(
      get: { app.profiles.showPicker || app.profiles.pinFor != nil },
      set: {
        if !$0 {
          app.profiles.showPicker = false
          app.profiles.pinFor = nil
        }
      })
  }

  func body(content: Content) -> some View {
    let ambient = AmbientSource(library: library, item: library.homeHero.first)
    #if os(macOS)
      content
        .overlay {
          if showing.wrappedValue {
            ProfileScreens()
              .environment(\.ambient, ambient)
              .transition(.opacity)
          }
        }
        .animation(.snappy(duration: 0.3), value: showing.wrappedValue)
        .modifier(ProfileSheets(enabled: true))
    #else
      content
        .fullScreenCover(isPresented: showing) {
          ProfileScreens()
            .environment(app)
            .environment(\.ambient, ambient)
            .modifier(ProfileSheets(enabled: true))
        }
        .modifier(ProfileSheets(enabled: !showing.wrappedValue))
    #endif
  }
}
