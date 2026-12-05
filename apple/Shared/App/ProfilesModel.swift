import AstraKit
import Foundation
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Profiles (KP, 2026-12-05): the people in the Plex Home, who's watching
/// now, and how each face looks (photo, or initial on tinted glass). Each
/// profile has its own Continue Watching, watched marks and Watchlist,
/// because Astra talks to Plex as that person.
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
    // The last list, so faces show at once before plex.tv answers.
    if let data = defaults.data(forKey: Self.usersKey), let saved = try? JSONDecoder().decode([SavedUser].self, from: data) {
      users = saved.map(\.user)
    }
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

  /// Reads the Plex Home. With nothing new (offline), the saved list stays.
  func refresh(using client: PlexHomeClient, token: String) async {
    guard !Demo.isOn, let list = try? await client.users(token: token), !list.isEmpty else { return }
    users = list
    if currentID == nil || !list.contains(where: { $0.id == currentID }) {
      currentID = list.first { $0.admin }?.id ?? list.first?.id
      UserDefaults.standard.set(currentID, forKey: Self.currentKey)
    }
    if let data = try? JSONEncoder().encode(list.map(SavedUser.init)) {
      UserDefaults.standard.set(data, forKey: Self.usersKey)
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

  func setProtected(_ protected: Bool, for user: PlexHomeUser) {
    guard let index = users.firstIndex(where: { $0.id == user.id }) else { return }
    users[index].protected = protected
  }

  func added(_ user: PlexHomeUser) {
    if !users.contains(where: { $0.id == user.id }) { users.append(user) }
  }

  func signedOut() {
    users = []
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
