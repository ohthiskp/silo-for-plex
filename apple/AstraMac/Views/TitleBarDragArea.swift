import AppKit
import SwiftUI

/// Empty space that moves the window, like a normal title bar (KP, 2026-11-30:
/// "its not draggable"). The window hides its title bar and the top bar sits
/// where it used to be, so SwiftUI swallowed every click there. Put this behind
/// the top bar: the buttons still take their clicks, the gaps between them
/// move the window, and a double-click zooms it as a title bar would.
struct TitleBarDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> DragView { DragView() }
  func updateNSView(_ view: DragView, context: Context) {}

  final class DragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
      guard let window, !window.styleMask.contains(.fullScreen) else { return }
      if event.clickCount == 2 {
        Self.titleBarDoubleClick(window)
      } else {
        window.performDrag(with: event)
      }
    }

    /// What the system's title bar does on a double-click (System Settings →
    /// Desktop & Dock → "Double-click a window's title bar to").
    private static func titleBarDoubleClick(_ window: NSWindow) {
      switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
      case "Minimize": window.performMiniaturize(nil)
      case "None": break
      default: window.performZoom(nil)
      }
    }
  }
}
