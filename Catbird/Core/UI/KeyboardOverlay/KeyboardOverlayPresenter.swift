//
//  KeyboardOverlayPresenter.swift
//  Catbird
//
//  Draws a SwiftUI panel over the software keyboard without dismissing it.
//
//  iOS draws the keyboard in a window of its own, in a keyboard scene layered above the
//  app's scene. UIKit caps the level of an app's windows below that window, so a sheet,
//  popover, overlay or window of Catbird's own always ends up underneath the keys. The
//  panel is drawn in one of two places, picked when it opens:
//
//  1. Inside the keyboard's host window, as the top-most subview. This is the approach
//     react-native-keyboard-controller's OverKeyboardView takes, and the only one that
//     covers the keys. `KeyboardOverlayKeyboardTracker` supplies the window, which it only
//     knows once the keyboard has come on screen while it was running.
//  2. Otherwise in a window of Catbird's own above every window the scene lists. The
//     keyboard still draws over that window, so there the panel opens upward from its
//     button and stops short of the keys.
//
//  Neither place takes key status or first responder, so the text view keeps the keyboard
//  with its keyplane, emoji page and scroll position.
//
//  Inside the keyboard's window a Liquid Glass panel samples whatever is drawn behind it,
//  so the keys it covers show through blurred. No snapshot of the keyboard is taken.
//

#if os(iOS)
import OSLog
import SwiftUI
import UIKit

// MARK: - Anchor

/// The view of the control that opens a keyboard overlay, so the presenter can read the
/// control's frame on screen and the window it lives in. A SwiftUI control records it
/// with `KeyboardOverlayAnchorReader`; a UIKit control calls `attach(_:)`.
@MainActor
final class KeyboardOverlayAnchor {
  fileprivate(set) weak var view: UIView?

  init() {}

  /// Uses a UIKit control as the anchor.
  func attach(_ view: UIView) {
    // A control that can open the panel exists, so the keyboard has to be followed from
    // here on at the latest.
    KeyboardOverlayKeyboardTracker.shared.start()
    self.view = view
  }
}

/// Records its view in a `KeyboardOverlayAnchor`. Place it in `.background { }` of the
/// control that opens the panel.
struct KeyboardOverlayAnchorReader: UIViewRepresentable {
  let anchor: KeyboardOverlayAnchor

  func makeUIView(context: Context) -> UIView {
    // A control that can open the panel is on screen, so the keyboard has to be followed
    // from here on at the latest.
    KeyboardOverlayKeyboardTracker.shared.start()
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
///
/// The panel is in the hierarchy from the first pass, so its rows are built and measured
/// before the opening motion starts. The motion itself is run by the presenter on the
/// hosting view, not here.
private struct KeyboardOverlayRoot<Panel: View>: View {
  let model: KeyboardOverlayModel
  let panel: Panel

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture { model.requestDismiss() }
        .accessibilityHidden(true)

      KeyboardOverlayPanelPlacement(layout: model.layout) {
        panel
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .ignoresSafeArea()
    .accessibilityAction(.escape) { model.requestDismiss() }
  }
}

/// Places the panel at its natural height, no taller than `layout.maxHeight`, with its
/// bottom edge where `KeyboardOverlayLayout.panelBottom(forHeight:)` puts it, so a short
/// panel still grows out of its button.
private struct KeyboardOverlayPanelPlacement: Layout {
  let layout: KeyboardOverlayLayout

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      let natural = subview.sizeThatFits(ProposedViewSize(width: layout.width, height: layout.maxHeight))
      let height = min(natural.height, layout.maxHeight)
      let bottom = layout.panelBottom(forHeight: height)
      subview.place(
        at: CGPoint(x: bounds.minX + layout.leading, y: bounds.minY + bottom - height),
        anchor: .topLeading,
        proposal: ProposedViewSize(width: layout.width, height: height)
      )
    }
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

/// Closes a panel mounted inside the keyboard's window on a tap in the app's own window.
///
/// The system only hands the keyboard's window the touches that land on something drawn
/// there: the panel and the keys. A touch on the panel's clear surround above the keyboard
/// goes to the app underneath, so this view sits on top of the app's window to catch it.
private final class KeyboardOverlayDismissView: UIView {
  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isAccessibilityElement = false
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  @objc private func tapped() {
    onTap?()
  }
}

// MARK: - Presenter

/// Presents one panel over the keyboard at a time.
@MainActor
final class KeyboardOverlayPresenter {
  /// Where the current panel is drawn.
  enum Mount: Equatable, Sendable {
    case keyboardHostWindow
    case overlayWindow
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "KeyboardOverlay")

  /// How far the opening button's glyph swells while it dissolves into the panel.
  private static let glyphGrowth: CGFloat = 3

  private var hostingController: UIHostingController<AnyView>?
  /// Hosts the opening button's glyph, drawn over the button.
  private var glyphController: UIHostingController<AnyView>?
  /// Whether the panel is open or opening, as opposed to closing.
  private var isOpen = false
  private var overlayWindow: KeyboardOverlayWindow?
  private var containerView: KeyboardOverlayContainerView?
  private var dismissView: KeyboardOverlayDismissView?
  private var model: KeyboardOverlayModel?
  private weak var anchorView: UIView?
  private var preferredWidth: CGFloat = 0
  private var margin: CGFloat = 0
  private var observers: [NSObjectProtocol] = []
  private var onDismiss: (() -> Void)?
  /// Counts presentations, so a late end to one panel's exit cannot remove the next panel.
  private var presentationID = 0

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
  ///   - openerGlyph: The button's glyph, styled as the button draws it. It is drawn over
  ///     the button and dissolves into the panel, so the panel reads as the button opening
  ///     up. The caller hides its own glyph while the panel is open.
  ///   - panel: The panel's content. It receives a closure that closes the panel.
  ///   - onDismiss: Called once the panel has closed, however it closed.
  func present<Panel: View>(
    from anchor: KeyboardOverlayAnchor,
    preferredWidth: CGFloat,
    margin: CGFloat,
    environment: @escaping (AnyView) -> AnyView,
    openerGlyph: AnyView? = nil,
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

    presentationID += 1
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

      let dismissView = KeyboardOverlayDismissView(frame: sourceWindow.bounds)
      dismissView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      dismissView.onTap = { [weak self] in self?.dismiss() }
      sourceWindow.addSubview(dismissView)
      self.dismissView = dismissView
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

    if let openerGlyph {
      let glyph = UIHostingController(rootView: environment(openerGlyph))
      glyph.view.backgroundColor = .clear
      glyph.view.isUserInteractionEnabled = false
      glyph.view.isAccessibilityElement = false
      glyph.view.accessibilityElementsHidden = true
      glyph.safeAreaRegions = []
      glyph.view.frame = model.layout.anchor
      container.addSubview(glyph.view)
      glyphController = glyph
    }

    Self.logger.info("Keyboard overlay presented in \(String(describing: self.mount), privacy: .public)")

    observeKeyboard()

    // The panel is built, measured and put on screen closed, in this pass. The opening
    // motion starts in the next one, so the cost of building the rows is paid before the
    // motion begins and not during its first frames.
    isOpen = true
    container.layoutIfNeeded()
    applyClosedState()
    let id = presentationID
    Task { @MainActor [weak self] in
      guard let self, id == self.presentationID, self.isOpen else { return }
      CatbirdUIMotion.animate(.enter) { [weak self] in self?.applyOpenState() }
    }
  }

  // MARK: - Motion
  //
  // The opening and closing motion is a transform and an alpha on the hosting view, run
  // by Core Animation in the render server. It keeps its frame rate while the main thread
  // is busy, which it is at both ends: the composer redraws as the panel opens, and a row
  // that closes the panel usually presents a sheet in the same pass.

  /// The panel shrunk onto its button and clear, with the button's glyph in place.
  private func applyClosedState() {
    guard let panelView = hostingController?.view, let model else { return }
    let reduceMotion = UIAccessibility.isReduceMotionEnabled
    panelView.alpha = 0
    panelView.transform = reduceMotion ? .identity : model.layout.closedTransform(in: panelView.bounds)
    glyphController?.view.alpha = 1
    glyphController?.view.transform = .identity
  }

  /// The panel at full size, with the button's glyph swollen and dissolved into it.
  private func applyOpenState() {
    guard let panelView = hostingController?.view else { return }
    let reduceMotion = UIAccessibility.isReduceMotionEnabled
    panelView.alpha = 1
    panelView.transform = .identity
    glyphController?.view.alpha = 0
    glyphController?.view.transform = reduceMotion
      ? .identity
      : CGAffineTransform(scaleX: Self.glyphGrowth, y: Self.glyphGrowth)
  }

  /// Longest the exit motion is given before the panel is removed regardless.
  private static let exitTimeout: Duration = .milliseconds(500)

  /// Closes the panel with the exit motion, then removes it.
  func dismiss() {
    guard isOpen else { return }
    isOpen = false
    let id = presentationID
    CatbirdUIMotion.animate(
      .exit,
      changes: { [weak self] in self?.applyClosedState() },
      completion: { [weak self] in self?.finishDismiss(of: id) }
    )
    // A row that opens a sheet takes the keyboard away, and its window with it. Should the
    // motion then never report its end, the presenter would stay counted as presented and
    // its button unable to open the panel again.
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.exitTimeout)
      self?.finishDismiss(of: id)
    }
  }

  private func finishDismiss(of id: Int) {
    guard id == presentationID, isPresented else { return }
    tearDown()
  }

  /// Removes the panel at once, with no animation.
  func tearDown() {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    observers.removeAll()

    containerView?.removeFromSuperview()
    containerView = nil
    dismissView?.removeFromSuperview()
    dismissView = nil
    if let overlayWindow {
      overlayWindow.isHidden = true
      overlayWindow.rootViewController = nil
    }
    overlayWindow = nil
    glyphController?.view.removeFromSuperview()
    glyphController = nil
    hostingController = nil
    model = nil
    mount = nil
    isOpen = false

    let onDismiss = self.onDismiss
    self.onDismiss = nil
    onDismiss?()
  }

  // MARK: - Geometry

  /// - Parameter keyboardOnScreen: The keyboard's frame in screen coordinates when a
  ///   keyboard notification already gives it; otherwise the tracker's last frame is used.
  private func resolveLayout(in container: UIView, keyboardOnScreen: CGRect? = nil) -> KeyboardOverlayLayout {
    guard let anchorView, let sourceWindow = anchorView.window else {
      return KeyboardOverlayLayout(leading: 0, width: 0, topLimit: 0, bottomEdge: 0, anchor: .zero)
    }
    // The keyboard window sits in a keyboard scene with a `UIScreen` object of its own.
    // Both describe the same display, so a rectangle is taken to screen coordinates
    // through the source window's screen and brought back through the container's.
    let sourceScreenSpace = sourceWindow.screen.coordinateSpace
    let containerWindow = (container as? UIWindow) ?? container.window ?? sourceWindow
    let containerScreenSpace = containerWindow.screen.coordinateSpace
    let anchorOnScreen = anchorView.convert(anchorView.bounds, to: sourceScreenSpace)
    let anchor = container.convert(anchorOnScreen, from: containerScreenSpace)

    // Only a panel inside the keyboard's window can cover the keys. Anywhere else the
    // keyboard draws over it, so it is laid out as if there were no keyboard and opens
    // upward from its button.
    let keyboardScreenFrame = mount == .keyboardHostWindow
      ? keyboardOnScreen ?? KeyboardOverlayKeyboardTracker.shared.keyboardScreenFrame
      : nil
    let keyboard = keyboardScreenFrame.map { container.convert($0, from: containerScreenSpace) }

    let safe = sourceWindow.safeAreaInsets
    let layout = KeyboardOverlayLayout.resolve(
      anchor: anchor,
      keyboard: keyboard,
      bounds: container.bounds,
      safeArea: .init(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right),
      preferredWidth: preferredWidth,
      margin: margin
    )
    Self.logger.debug(
      """
      Layout: anchor=\(String(describing: anchor), privacy: .public) \
      keyboard=\(String(describing: keyboard), privacy: .public) \
      leading=\(layout.leading) top=\(layout.topLimit) bottom=\(layout.bottomEdge)
      """
    )
    return layout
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
    let keyboardOnScreen = endFrame.flatMap {
      KeyboardOverlayKeyboardTracker.dockedKeyboardFrame($0, screenHeight: screenHeight)
    }
    let layout = resolveLayout(in: container, keyboardOnScreen: keyboardOnScreen)
    guard layout != model.layout else { return }
    Motion.withAnimation(.enter, reduceMotion: UIAccessibility.isReduceMotionEnabled) {
      model.layout = layout
    }
    glyphController?.view.center = CGPoint(x: layout.anchor.midX, y: layout.anchor.midY)
  }

  private func keyboardWillHide() {
    // A panel inside the keyboard's window leaves with the keyboard; one in Catbird's own
    // window would be left floating over the composer.
    dismiss()
  }

  // MARK: - Windows

  /// The window that hosts the keyboard: the one the scene lists on the iOS versions that
  /// list it, otherwise the one the tracker saw come on screen.
  private static func keyboardHostWindow(in scene: UIWindowScene) -> UIWindow? {
    let listed = scene.windows
      .filter { !$0.isHidden && KeyboardOverlayKeyboardTracker.isKeyboardHostWindow($0) }
      .max { $0.windowLevel < $1.windowLevel }
    if let listed { return listed }
    // The keyboard's scene reports a `UIScreen` object of its own, so the tracked window
    // cannot be matched to this scene's screen by identity.
    guard let tracked = KeyboardOverlayKeyboardTracker.shared.hostWindow, !tracked.isHidden else { return nil }
    return tracked
  }

  /// One level above every window the scene lists. UIKit keeps an app's windows below the
  /// keyboard's whatever level is asked for.
  private static func overlayWindowLevel(in scene: UIWindowScene) -> UIWindow.Level {
    let highest = scene.windows.map(\.windowLevel.rawValue).max() ?? UIWindow.Level.normal.rawValue
    return UIWindow.Level(rawValue: highest + 1)
  }

  private func logWindows(in scene: UIWindowScene) {
    let summary = scene.windows
      .map { "\(type(of: $0)) level=\($0.windowLevel.rawValue) hidden=\($0.isHidden)" }
      .joined(separator: "; ")
    Self.logger.debug("Scene windows: \(summary, privacy: .public)")
  }
}
#endif
