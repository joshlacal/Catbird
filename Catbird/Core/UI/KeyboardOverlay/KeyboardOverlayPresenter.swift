//
//  KeyboardOverlayPresenter.swift
//  Catbird
//
//  Draws a SwiftUI panel over the software keyboard without dismissing it.
//
//  iOS draws the keyboard in its own window above the app's windows, so a sheet, popover
//  or overlay inside the app's window always ends at the keyboard's top edge. The panel
//  is drawn in one of two places, picked when it opens:
//
//  1. Inside the keyboard's host window, as the top-most subview. This is the approach
//     react-native-keyboard-controller's OverKeyboardView takes. The host window is only
//     listed among a scene's windows on some iOS versions.
//  2. Otherwise in a window of Catbird's own, one level above every window the scene
//     lists and above the keyboard's window level. That window never becomes key, so the
//     text view keeps first responder and the keyboard keeps its keyplane, emoji page and
//     scroll position.
//
//  In both places a Liquid Glass panel samples whatever is drawn behind it, so the keys it
//  covers show through blurred. No snapshot of the keyboard is taken.
//

#if os(iOS)
import OSLog
import SwiftUI
import UIKit

// MARK: - Anchor

/// A UIKit view placed behind the SwiftUI control that opens a keyboard overlay, so the
/// presenter can read the control's frame on screen and the window it lives in.
@MainActor
final class KeyboardOverlayAnchor {
  fileprivate(set) weak var view: UIView?

  init() {}
}

/// Records its view in a `KeyboardOverlayAnchor`. Place it in `.background { }` of the
/// control that opens the panel.
struct KeyboardOverlayAnchorReader: UIViewRepresentable {
  let anchor: KeyboardOverlayAnchor

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    anchor.view = view
    return view
  }

  func updateUIView(_ uiView: UIView, context: Context) {
    anchor.view = uiView
  }
}

// MARK: - Model

/// State shared between the presenter and the SwiftUI root it hosts.
@MainActor
@Observable
final class KeyboardOverlayModel {
  var layout: KeyboardOverlayLayout
  var isShown = false
  @ObservationIgnored var onDismissRequest: () -> Void = {}

  init(layout: KeyboardOverlayLayout) {
    self.layout = layout
  }

  func requestDismiss() {
    onDismissRequest()
  }
}

// MARK: - Root view

/// Full-screen root: a clear layer that closes the panel on any tap outside it, and the
/// panel positioned by `KeyboardOverlayLayout`.
private struct KeyboardOverlayRoot<Panel: View>: View {
  let model: KeyboardOverlayModel
  let panel: Panel

  /// Scale the panel grows from when it opens, toward its bottom-leading corner.
  private static var openingScale: CGFloat { 0.6 }

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture { model.requestDismiss() }
        .accessibilityHidden(true)

      if model.isShown {
        VStack(spacing: 0) {
          Spacer(minLength: 0)
          panel
        }
        .frame(width: model.layout.width, height: model.layout.maxHeight, alignment: .bottom)
        .offset(x: model.layout.leading, y: model.layout.topLimit)
        .transition(
          .scale(scale: Self.openingScale, anchor: .bottomLeading)
            .combined(with: .opacity)
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .ignoresSafeArea()
    .accessibilityAction(.escape) { model.requestDismiss() }
  }
}

// MARK: - Overlay window

/// A window that draws above the keyboard and never takes key status, so the text view
/// that owns the keyboard stays first responder.
private final class KeyboardOverlayWindow: UIWindow {
  override var canBecomeKey: Bool { false }
}

/// Host view for the panel when it is mounted inside the keyboard's own window.
private final class KeyboardOverlayContainerView: UIView {}

// MARK: - Presenter

/// Presents one panel over the keyboard at a time.
@MainActor
final class KeyboardOverlayPresenter {
  /// Where the current panel is drawn.
  enum Mount: Equatable, Sendable {
    case keyboardHostWindow
    case overlayWindow
  }

  /// Window level the keyboard's host window has used since iOS 9.
  private static let keyboardWindowLevel = UIWindow.Level(rawValue: 10_000_000)

  private static let logger = Logger(subsystem: "blue.catbird", category: "KeyboardOverlay")

  private var hostingController: UIHostingController<AnyView>?
  private var overlayWindow: KeyboardOverlayWindow?
  private var containerView: KeyboardOverlayContainerView?
  private var model: KeyboardOverlayModel?
  private weak var anchorView: UIView?
  private var preferredWidth: CGFloat = 0
  private var margin: CGFloat = 0
  private var observers: [NSObjectProtocol] = []
  private var onDismiss: (() -> Void)?

  private(set) var mount: Mount?

  var isPresented: Bool { hostingController != nil }

  init() {}

  /// Shows `panel` from the anchor's control. Does nothing if the anchor is not on screen.
  ///
  /// - Parameters:
  ///   - anchor: The control that opened the panel.
  ///   - preferredWidth: The panel's natural width.
  ///   - margin: Spacing kept from the screen edges.
  ///   - environment: Applies the environment the panel needs (theme, fonts); the panel
  ///     lives outside the app's view hierarchy and inherits nothing.
  ///   - panel: The panel's content. It receives a closure that closes the panel.
  ///   - onDismiss: Called once the panel has closed, however it closed.
  func present<Panel: View>(
    from anchor: KeyboardOverlayAnchor,
    preferredWidth: CGFloat,
    margin: CGFloat,
    environment: @escaping (AnyView) -> AnyView,
    @ViewBuilder panel: (_ dismiss: @escaping () -> Void) -> Panel,
    onDismiss: (() -> Void)? = nil
  ) {
    guard !isPresented else { return }
    guard
      let anchorView = anchor.view,
      let sourceWindow = anchorView.window,
      let scene = sourceWindow.windowScene
    else {
      Self.logger.error("Keyboard overlay anchor is not in a window; nothing presented")
      return
    }

    self.anchorView = anchorView
    self.preferredWidth = preferredWidth
    self.margin = margin
    self.onDismiss = onDismiss

    logWindows(in: scene)

    let container: UIView
    if let keyboardWindow = Self.keyboardHostWindow(in: scene) {
      let view = KeyboardOverlayContainerView(frame: keyboardWindow.bounds)
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.backgroundColor = .clear
      view.layer.zPosition = CGFloat(Float.greatestFiniteMagnitude)
      view.overrideUserInterfaceStyle = sourceWindow.traitCollection.userInterfaceStyle
      keyboardWindow.addSubview(view)
      containerView = view
      container = view
      mount = .keyboardHostWindow
    } else {
      let window = KeyboardOverlayWindow(windowScene: scene)
      window.windowLevel = Self.overlayWindowLevel(in: scene)
      window.backgroundColor = .clear
      window.overrideUserInterfaceStyle = sourceWindow.traitCollection.userInterfaceStyle
      overlayWindow = window
      container = window
      mount = .overlayWindow
    }

    let model = KeyboardOverlayModel(layout: resolveLayout(in: container))
    model.onDismissRequest = { [weak self] in self?.dismiss() }
    self.model = model

    let dismissAction: () -> Void = { [weak self] in self?.dismiss() }
    let root = environment(AnyView(KeyboardOverlayRoot(model: model, panel: panel(dismissAction))))
    let hosting = UIHostingController(rootView: root)
    hosting.view.backgroundColor = .clear
    hosting.safeAreaRegions = []
    hostingController = hosting

    if let window = overlayWindow {
      window.rootViewController = hosting
      window.isHidden = false
    } else if let containerView {
      hosting.view.frame = containerView.bounds
      hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      containerView.addSubview(hosting.view)
    }

    Self.logger.info("Keyboard overlay presented in \(String(describing: self.mount), privacy: .public)")

    observeKeyboard()

    let reduceMotion = UIAccessibility.isReduceMotionEnabled
    Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
      model.isShown = true
    }
  }

  /// Closes the panel with the exit motion, then removes it.
  func dismiss() {
    guard let model, model.isShown else { return }
    let reduceMotion = UIAccessibility.isReduceMotionEnabled
    withAnimation(Motion.resolved(.exit, reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
      model.isShown = false
    } completion: { [weak self] in
      self?.tearDown()
    }
  }

  /// Removes the panel at once, with no animation.
  func tearDown() {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    observers.removeAll()

    containerView?.removeFromSuperview()
    containerView = nil
    if let overlayWindow {
      overlayWindow.isHidden = true
      overlayWindow.rootViewController = nil
    }
    overlayWindow = nil
    hostingController = nil
    model = nil
    mount = nil

    let onDismiss = self.onDismiss
    self.onDismiss = nil
    onDismiss?()
  }

  // MARK: - Geometry

  /// - Parameter keyboardOnScreen: The keyboard's frame in screen coordinates when a
  ///   keyboard notification already gives it; otherwise it is read from the window's
  ///   keyboard layout guide.
  private func resolveLayout(in container: UIView, keyboardOnScreen: CGRect? = nil) -> KeyboardOverlayLayout {
    guard let anchorView, let sourceWindow = anchorView.window else {
      return KeyboardOverlayLayout(leading: 0, width: 0, topLimit: 0, bottomEdge: 0)
    }
    let screenSpace = sourceWindow.windowScene?.screen.coordinateSpace ?? sourceWindow.coordinateSpace
    let anchorOnScreen = anchorView.convert(anchorView.bounds, to: screenSpace)
    let anchor = container.convert(anchorOnScreen, from: screenSpace)

    let keyboardScreenFrame = keyboardOnScreen
      ?? Self.keyboardFrame(in: sourceWindow).map { sourceWindow.convert($0, to: screenSpace) }
    let keyboard = keyboardScreenFrame.map { container.convert($0, from: screenSpace) }

    let safe = sourceWindow.safeAreaInsets
    return KeyboardOverlayLayout.resolve(
      anchor: anchor,
      keyboard: keyboard,
      bounds: container.bounds,
      safeArea: .init(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right),
      preferredWidth: preferredWidth,
      margin: margin
    )
  }

  /// The docked keyboard's frame in the window's coordinates, or `nil` when no software
  /// keyboard covers the window (hardware keyboard, keyboard hidden).
  private static func keyboardFrame(in window: UIWindow) -> CGRect? {
    let guide = window.keyboardLayoutGuide
    window.layoutIfNeeded()
    let frame = guide.layoutFrame
    let coversMoreThanSafeArea = frame.height > window.safeAreaInsets.bottom
    return coversMoreThanSafeArea ? frame : nil
  }

  private func observeKeyboard() {
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: UIResponder.keyboardWillChangeFrameNotification,
        object: nil,
        queue: .main
      ) { [weak self] notification in
        let endFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        MainActor.assumeIsolated { self?.keyboardFrameWillChange(endFrame: endFrame) }
      }
    )
    observers.append(
      center.addObserver(
        forName: UIResponder.keyboardWillHideNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.keyboardWillHide() }
      }
    )
  }

  /// - Parameter endFrame: The keyboard's final frame in screen coordinates.
  private func keyboardFrameWillChange(endFrame: CGRect?) {
    guard let model, let container = (overlayWindow as UIView?) ?? containerView else { return }
    let screenHeight = anchorView?.window?.windowScene?.screen.bounds.height ?? .greatestFiniteMagnitude
    let keyboardOnScreen = endFrame.flatMap { $0.minY < screenHeight && $0.height > 0 ? $0 : nil }
    let layout = resolveLayout(in: container, keyboardOnScreen: keyboardOnScreen)
    guard layout != model.layout else { return }
    Motion.withAnimation(.enter, reduceMotion: UIAccessibility.isReduceMotionEnabled) {
      model.layout = layout
    }
  }

  private func keyboardWillHide() {
    // A panel inside the keyboard's window leaves with the keyboard; one in Catbird's own
    // window would be left floating over the composer.
    dismiss()
  }

  // MARK: - Windows

  /// The window that hosts the keyboard, when the scene lists it.
  private static func keyboardHostWindow(in scene: UIWindowScene) -> UIWindow? {
    scene.windows
      .filter { !$0.isHidden && String(describing: type(of: $0)).contains("RemoteKeyboardWindow") }
      .max { $0.windowLevel < $1.windowLevel }
  }

  /// One level above every window in the scene and above the keyboard's window.
  private static func overlayWindowLevel(in scene: UIWindowScene) -> UIWindow.Level {
    let highest = scene.windows.map(\.windowLevel.rawValue).max() ?? UIWindow.Level.normal.rawValue
    return UIWindow.Level(rawValue: max(highest, keyboardWindowLevel.rawValue) + 1)
  }

  private func logWindows(in scene: UIWindowScene) {
    let summary = scene.windows
      .map { "\(type(of: $0)) level=\($0.windowLevel.rawValue) hidden=\($0.isHidden)" }
      .joined(separator: "; ")
    Self.logger.debug("Scene windows: \(summary, privacy: .public)")
  }
}
#endif
