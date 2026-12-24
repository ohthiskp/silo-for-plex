import AstraKit
import CryptoKit
import Foundation
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Profiles (KP, 2026-12-05): who's watching now, and how each face looks
/// (photo, or initial on tinted glass).
///
/// KP (2026-12-07, "Profiles kept inside Astra"): the Plex account is the
/// first profile and keeps Plex's own state. Every other profile lives only
/// in Astra: its Continue Watching, progress and watched marks are kept by
/// Astra (`LocalWatchStore`) and never sent to Plex. No Plex Home switching.
@MainActor
@Observable
final class ProfilesModel {
  /// Everyone in the Plex Home, owner first. Empty until plex.tv answers (or with no Plex Home).
  private(set) var users: [PlexHomeUser] = []
  /// The profile in use (its Plex user id).
  private(set) var currentID: Int?
  /// Astra's own touches on each face, by profile key.
  private(set) var looks: [String: ProfileLook] = [:]
  /// Chosen photos, by profile key (small JPEGs).
  private(set) var photos: [String: Data] = [:]

  /// "Who's watching?" is on screen.
  var showPicker = false
  /// The profile waiting for its PIN.
  var pinFor: PlexHomeUser?
  /// Edit Profiles (iPhone, Mac) and Add Profile are open.
  var showEditor = false
  var showAdd = false
  /// The profile being switched to, while Astra reconnects as them.
  private(set) var switching: Int?
  var error: String?

  /// Settings (this device): show "Who's watching?" each time Astra opens.
  var askAtLaunch: Bool {
    didSet { UserDefaults.standard.set(askAtLaunch, forKey: Self.askKey) }
  }

  static let currentKey = "astra.profile.currentID"
  static let currentKeyKey = "astra.profile.currentKey"
  static let askKey = "astra.profile.askAtLaunch"
  static let looksKey = "astra.profile.looks"
  static let usersKey = "astra.profile.users"
  static let localsKey = "astra.profile.locals"
  static let pinsKey = "astra.profile.pins"
  /// Profiles made in Astra (not the Plex account).
  private var locals: [PlexHomeUser] = []
  /// Hashed PINs, by profile key (kept on this device).
  @ObservationIgnored private var pins: [String: String] = [:]
  @ObservationIgnored private var watchStores: [String: LocalWatchStore] = [:]
  /// Shown once per launch at most.
  @ObservationIgnored private var askedThisLaunch = false

  init() {
    let defaults = UserDefaults.standard
    askAtLaunch = defaults.object(forKey: Self.askKey) as? Bool ?? true
    currentID = defaults.object(forKey: Self.currentKey) as? Int
    if let data = defaults.data(forKey: Self.looksKey),
      let saved = try? JSONDecoder().decode([String: ProfileLook].self, from: data)
    {
      looks = saved
    }
    pins = defaults.dictionary(forKey: Self.pinsKey) as? [String: String] ?? [:]
    if let data = defaults.data(forKey: Self.localsKey), let saved = try? JSONDecoder().decode([SavedUser].self, from: data) {
      locals = saved.map(\.user)
    }
    // The last owner, so faces show at once before plex.tv answers (Plex
    // Home members from before 2026-12-07 are dropped).
    if let data = defaults.data(forKey: Self.usersKey), let saved = try? JSONDecoder().decode([SavedUser].self, from: data) {
      owner = saved.map(\.user).first { $0.admin }
    }
    rebuildUsers()
    for key in looks.filter(\.value.hasPhoto).map(\.key) {
      photos[key] = try? Data(contentsOf: Self.photoURL(key))
    }
    if Demo.isOn { loadDemo() }
  }

  /// More than one person: the face shows top left of Home and the picker can show.
  var hasProfiles: Bool { users.count > 1 }

  var current: PlexHomeUser? {
    users.first { $0.id == currentID } ?? users.first { $0.admin }
  }

  /// The Plex account's own profile.
  private var owner: PlexHomeUser? = nil

  static func isLocal(_ user: PlexHomeUser) -> Bool { !user.admin }

  private func rebuildUsers() {
    let me = owner ?? PlexHomeUser(id: 0, uuid: "owner", title: "Me", admin: true)
    users = [me] + locals.map { user in
      var user = user
      user.protected = pins[user.key] != nil
      return user
    }
    if var first = users.first {
      first.protected = pins[first.key] != nil
      users[0] = first
    }
    if let data = try? JSONEncoder().encode(users.map(SavedUser.init)) {
      UserDefaults.standard.set(data, forKey: Self.usersKey)
    }
  }

  /// Where `user`'s progress and watched marks are kept (nil: the Plex account, which uses Plex's).
  func watchStore(for user: PlexHomeUser?) -> LocalWatchStore? {
    guard let user, Self.isLocal(user) else { return nil }
    if let store = watchStores[user.key] { return store }
    let store = LocalWatchStore(profileKey: user.key, url: LocalWatchStore.fileURL(for: user.key))
    watchStores[user.key] = store
    return store
  }

  // MARK: - PINs (kept on this device)

  func checkPIN(_ pin: String, for user: PlexHomeUser) -> Bool {
    guard let saved = pins[user.key] else { return true }
    return saved == Self.hash(pin, key: user.key)
  }

  func setPIN(_ pin: String, for user: PlexHomeUser) {
    pins[user.key] = pin.isEmpty ? nil : Self.hash(pin, key: user.key)
    UserDefaults.standard.set(pins, forKey: Self.pinsKey)
    rebuildUsers()
  }

  private static func hash(_ pin: String, key: String) -> String {
    SHA256.hash(data: Data("astra-profile|\(key)|\(pin)".utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// The tag on this profile's saved library index and Continue Watching
  /// ("" for the owner, so the owner's existing files stay theirs).
  static func storageTag(for user: PlexHomeUser?) -> String {
    guard let user, !user.admin else { return "" }
    return "-u\(user.id)"
  }

  /// The saved profile's storage tag, read at launch before Plex answers.
  static var savedStorageTag: String {
    let defaults = UserDefaults.standard
    guard let id = defaults.object(forKey: currentKey) as? Int,
      let data = defaults.data(forKey: usersKey),
      let saved = try? JSONDecoder().decode([SavedUser].self, from: data),
      let user = saved.first(where: { $0.user.id == id })?.user
    else { return "" }
    return storageTag(for: user)
  }

  // MARK: - Names and faces

  func look(_ user: PlexHomeUser) -> ProfileLook { looks[user.key] ?? ProfileLook() }

  func name(_ user: PlexHomeUser) -> String {
    let nickname = look(user).nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return nickname.isEmpty ? user.displayName : nickname
  }

  func photo(_ user: PlexHomeUser) -> Data? { photos[user.key] }

  func setNickname(_ name: String, for user: PlexHomeUser) {
    var look = look(user)
    look.nickname = name.trimmingCharacters(in: .whitespacesAndNewlines)
    save(look, for: user)
  }

  func setColour(_ index: Int, for user: PlexHomeUser) {
    var look = look(user)
    look.colour = index
    look.hasPhoto = false
    photos[user.key] = nil
    try? FileManager.default.removeItem(at: Self.photoURL(user.key))
    save(look, for: user)
  }

  /// Any picture: made small and square-ish, saved for this profile.
  func setPhoto(_ data: Data, for user: PlexHomeUser) {
    guard let small = Self.shrink(data) else {
      error = "Astra couldn't read that picture."
      return
    }
    let url = Self.photoURL(user.key)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? small.write(to: url, options: .atomic)
    photos[user.key] = small
    var look = look(user)
    look.hasPhoto = true
    save(look, for: user)
  }

  private func save(_ look: ProfileLook, for user: PlexHomeUser) {
    looks[user.key] = look
    if let data = try? JSONEncoder().encode(looks) { UserDefaults.standard.set(data, forKey: Self.looksKey) }
  }

  nonisolated static func photoURL(_ key: String) -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" }
    return base.appendingPathComponent("Astra/Profiles/\(safe).jpg")
  }

  /// A 512-pixel JPEG of any picture (HEIC, PNG, JPEG...), the right way up.
  nonisolated static func shrink(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 512,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return out as Data
  }

  // MARK: - List

  /// Reads the Plex account's name and face for the first profile. With
  /// nothing new (offline), the saved one stays.
  func refresh(using client: PlexHomeClient, token: String) async {
    guard !Demo.isOn else { return }
    if let list = try? await client.users(token: token), let admin = list.first(where: { $0.admin }) {
      owner = admin
    }
    rebuildUsers()
    if currentID == nil || !users.contains(where: { $0.id == currentID }) {
      currentID = users.first?.id
      UserDefaults.standard.set(currentID, forKey: Self.currentKey)
    }
  }

  /// "Who's watching?" once per launch, when there's more than one person.
  func askIfNeeded() {
    guard !askedThisLaunch, askAtLaunch, hasProfiles else { return }
    askedThisLaunch = true
    showPicker = true
  }

  func didSwitch(to user: PlexHomeUser) {
    currentID = user.id
    UserDefaults.standard.set(user.id, forKey: Self.currentKey)
    UserDefaults.standard.set(user.key, forKey: Self.currentKeyKey)
  }

  func setSwitching(_ id: Int?) { switching = id }

  /// A new profile kept inside Astra.
  func addLocal(named name: String) -> PlexHomeUser {
    let user = PlexHomeUser(
      id: -Int.random(in: 1...999_999_999), uuid: "local-\(UUID().uuidString)", title: name, restricted: true)
    if Demo.isOn {
      users.append(user)
      return user
    }
    locals.append(user)
    saveLocals()
    rebuildUsers()
    return user
  }

  /// Deletes a profile kept inside Astra, with its watch history on this device.
  func removeLocal(_ user: PlexHomeUser) {
    guard Self.isLocal(user) else { return }
    locals.removeAll { $0.id == user.id }
    saveLocals()
    pins[user.key] = nil
    UserDefaults.standard.set(pins, forKey: Self.pinsKey)
    watchStores[user.key] = nil
    try? FileManager.default.removeItem(at: LocalWatchStore.fileURL(for: user.key))
    try? FileManager.default.removeItem(at: Self.photoURL(user.key))
    photos[user.key] = nil
    looks[user.key] = nil
    if let data = try? JSONEncoder().encode(looks) { UserDefaults.standard.set(data, forKey: Self.looksKey) }
    rebuildUsers()
  }

  private func saveLocals() {
    if let data = try? JSONEncoder().encode(locals.map(SavedUser.init)) {
      UserDefaults.standard.set(data, forKey: Self.localsKey)
    }
  }

  func signedOut() {
    // Profiles made in Astra stay on this device; the account's own face goes.
    owner = nil
    rebuildUsers()
    currentID = nil
    showPicker = false
    pinFor = nil
    askedThisLaunch = false
    for key in [Self.currentKey, Self.currentKeyKey, Self.usersKey] {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }

  // MARK: - Demo (CI screenshots)

  private func loadDemo() {
    guard let mode = UserDefaults.standard.string(forKey: "AstraDemoProfiles") else { return }
    users = [
      PlexHomeUser(id: 1, uuid: "demo-kp", title: "KP", admin: true),
      PlexHomeUser(id: 2, uuid: "demo-sam", title: "Sam", restricted: true, protected: true),
    ]
    currentID = 1
    looks["demo-kp"] = ProfileLook(colour: 0)
    looks["demo-sam"] = ProfileLook(colour: 1)
    switch mode {
    case "picker": showPicker = true; askedThisLaunch = true
    case "pin": pinFor = users[1]; askedThisLaunch = true
    case "edit": showEditor = true; askedThisLaunch = true
    case "none": users = []
    default: askedThisLaunch = true
    }
  }

  /// The list as saved (PlexHomeUser is Decodable only, from plex.tv's names).
  private struct SavedUser: Codable {
    var id: Int, uuid: String?, title: String, friendlyName: String?, admin: Bool, restricted: Bool, protected: Bool
    init(_ u: PlexHomeUser) {
      id = u.id; uuid = u.uuid; title = u.title; friendlyName = u.friendlyName
      admin = u.admin; restricted = u.restricted; protected = u.protected
    }
    var user: PlexHomeUser {
      PlexHomeUser(
        id: id, uuid: uuid, title: title, friendlyName: friendlyName, admin: admin, restricted: restricted,
        protected: protected)
    }
  }
}
