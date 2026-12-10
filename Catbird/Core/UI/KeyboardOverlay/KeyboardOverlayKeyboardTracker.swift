//
//  KeyboardOverlayKeyboardTracker.swift
//  Catbird
//
//  Follows the software keyboard for panels drawn over it: the window that hosts the
//  keyboard, and the keyboard's frame on screen.
//
//  Neither can be read on demand, so the tracker has to be running before the keyboard
//  first appears:
//
//  - The keyboard's host window belongs to a keyboard scene of its own. No scene or
//    application window list names it; it is only announced, by
//    `UIWindow.didBecomeVisibleNotification`, when it comes on screen.
//  - A window's keyboard layout guide that is first read while the keyboard is already up
//    reports no keyboard.
//

#if os(iOS)
import OSLog
import UIKit

/// Records the keyboard's host window and frame as UIKit announces them.
@MainActor
final class KeyboardOverlayKeyboardTracker: NSObject {
  static let shared = KeyboardOverlayKeyboardTracker()

  private static let logger = Logger(subsystem: "blue.catbird", category: "KeyboardOverlay")

  /// The window that hosts the keyboard, once it has been on screen since `start()`.
  private(set) weak var hostWindow: UIWindow?

  /// The docked software keyboard's frame in screen coordinates, or `nil` while no
  /// keyboard notification has reported one on screen.
  private(set) var keyboardScreenFrame: CGRect?

  private var isStarted = false

  /// Begins following the keyboard. Safe to call more than once.
  func start() {
    guard !isStarted else { return }
    isStarted = true

    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(windowDidBecomeVisible(_:)),
      name: UIWindow.didBecomeVisibleNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(keyboardFrameChanged(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(keyboardFrameChanged(_:)),
      name: UIResponder.keyboardDidChangeFrameNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(keyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification,
      object: nil
    )
  }

  /// Whether `window` is the system window that hosts the keyboard.
  static func isKeyboardHostWindow(_ window: UIWindow) -> Bool {
    String(describing: type(of: window)).contains("RemoteKeyboardWindow")
  }

  /// `frame` when it describes a keyboard that is on screen, otherwise `nil`.
  static func dockedKeyboardFrame(_ frame: CGRect, screenHeight: CGFloat) -> CGRect? {
    frame.height > 0 && frame.minY < screenHeight ? frame : nil
  }

  @objc private func windowDidBecomeVisible(_ notification: Notification) {
    guard let window = notification.object as? UIWindow, Self.isKeyboardHostWindow(window) else { return }
    if hostWindow !== window {
      Self.logger.debug("Keyboard host window found: \(String(describing: type(of: window)), privacy: .public)")
    }
    hostWindow = window
  }

  @objc private func keyboardFrameChanged(_ notification: Notification) {
    guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
    let screenHeight = (notification.object as? UIScreen)?.bounds.height ?? .greatestFiniteMagnitude
    keyboardScreenFrame = Self.dockedKeyboardFrame(frame, screenHeight: screenHeight)
  }

  @objc private func keyboardWillHide(_ notification: Notification) {
    keyboardScreenFrame = nil
  }
}
#endif
