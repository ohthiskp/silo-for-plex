// Astra's own mpv player core: sending the picture to an external screen.
// Written for Astra from a functional specification; no third-party code.

#if os(iOS)
  import UIKit

  /// Tracks one external-display scene and the player that's on screen.
  /// When both exist the picture goes to the external screen and the phone
  /// shows black under its controls.
  final class ExternalScreenRouter {
    static let shared = ExternalScreenRouter()

    private weak var player: MpvPlayerCore?
    private weak var scene: UIWindowScene?
    private var externalWindow: UIWindow?
    private var root: UIView?

    private static let externalRoles: Set<String> = [
      "UIWindowSceneSessionRoleExternalDisplay",
      "UIWindowSceneSessionRoleExternalDisplayNonInteractive",
    ]

    static func isExternal(_ scene: UIScene) -> Bool {
      externalRoles.contains(scene.session.role.rawValue)
    }

    func attach(_ core: MpvPlayerCore) {
      player = core
      if scene == nil,
        let found = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: Self.isExternal)
      {
        connect(found)
        return
      }
      place(core)
    }

    func detach(_ core: MpvPlayerCore) {
      if player === core { player = nil }
    }

    func connect(_ newScene: UIWindowScene) {
      scene = newScene
      let window = externalWindow ?? UIWindow(windowScene: newScene)
      if window.rootViewController == nil {
        let controller = UIViewController()
        controller.view.backgroundColor = .black
        window.rootViewController = controller
      }
      window.backgroundColor = .black
      window.rootViewController?.view.frame = newScene.coordinateSpace.bounds
      window.isHidden = false
      externalWindow = window
      root = window.rootViewController?.view
      if let player { place(player) }
    }

    func disconnect(_ oldScene: UIWindowScene) {
      guard oldScene === scene else { return }
      externalWindow?.isHidden = true
      externalWindow = nil
      root = nil
      scene = nil
      if let player { place(player) }
    }

    func sceneGeometryChanged(_ changed: UIWindowScene) {
      guard changed === scene else { return }
      root?.frame = changed.coordinateSpace.bounds
      if let player { place(player) }
    }

    /// Puts `core`'s picture where it belongs right now.
    func place(_ core: MpvPlayerCore) {
      core.placeVideo(on: core === player ? root : nil)
    }

    /// Whether any of the app's own scenes is in the foreground and active.
    static var appIsActive: Bool {
      UIApplication.shared.connectedScenes.contains { !isExternal($0) && $0.activationState == .foregroundActive }
    }
  }

  /// Scene delegate for external-display scenes, for when the app declares one.
  final class ExternalScreenSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
      guard let windowScene = scene as? UIWindowScene else { return }
      ExternalScreenRouter.shared.connect(windowScene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
      guard let windowScene = scene as? UIWindowScene else { return }
      ExternalScreenRouter.shared.disconnect(windowScene)
    }

    func windowScene(
      _ windowScene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace,
      interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
      traitCollection previousTraitCollection: UITraitCollection
    ) {
      ExternalScreenRouter.shared.sceneGeometryChanged(windowScene)
    }
  }
#endif
