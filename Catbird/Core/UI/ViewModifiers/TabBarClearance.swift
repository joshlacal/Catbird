#if os(iOS)
import OSLog
import SwiftUI
import UIKit

/// Keeps controls that float over tab content resting just above the tab bar.
///
/// Tab content sometimes settles with a bottom safe area about one tab bar
/// taller than the bar it clears, as if the bar were counted twice. Anything
/// pinned to that safe area then floats well above the bar. The quick reply
/// bar and the floating action buttons both measure the tab bar itself and
/// take whichever of the two edges sits lower.
enum TabBarClearance {
  /// How far above the bottom of `viewBounds` a control should rest.
  ///
  /// - Parameters:
  ///   - viewBounds: the bounds of the view the control floats in.
  ///   - safeAreaBottom: that view's bottom safe-area inset, used when no tab
  ///     bar covers the bottom of the view.
  ///   - tabBarFrame: the visible tab bar's frame in the same coordinates, if any.
  ///   - minimumInset: the window's own bottom inset (home indicator), so the
  ///     control never sits in the home indicator area.
  /// - Returns: when a tab bar sits along the bottom of the view, the smaller of
  ///   the safe area and the distance to the tab bar's top edge; otherwise the
  ///   safe area. Never less than `minimumInset`.
  static func bottomInset(
    viewBounds: CGRect,
    safeAreaBottom: CGFloat,
    tabBarFrame: CGRect?,
    minimumInset: CGFloat
  ) -> CGFloat {
    let fallback = max(0, safeAreaBottom)
    guard let tabBarFrame, !tabBarFrame.isEmpty, !tabBarFrame.isNull,
          !viewBounds.isEmpty else { return fallback }
    // Only a bar along the bottom of the view counts. iPad shows its tab bar at
    // the top, and a bar that has slid off screen covers nothing.
    guard tabBarFrame.midY > viewBounds.midY,
          tabBarFrame.minY < viewBounds.maxY,
          tabBarFrame.intersects(viewBounds) else { return fallback }
    // Whichever of the two sits lower is right: an inflated safe area and an
    // inflated tab bar frame both only ever push the control up.
    let occluded = viewBounds.maxY - tabBarFrame.minY
    return max(min(occluded, fallback), max(0, minimumInset))
  }

  /// How far to move down a region whose bottom edge SwiftUI placed at
  /// `safeEdgeY`, so that edge rests on the tab bar instead. All values are in
  /// window coordinates.
  ///
  /// - Returns: zero when the safe-area edge already matches the tab bar, when
  ///   no tab bar covers the bottom of the window, or when the keyboard is up
  ///   (the keyboard, not the tab bar, then sets the edge).
  static func downwardCorrection(
    safeEdgeY: CGFloat,
    windowBounds: CGRect,
    tabBarFrame: CGRect?,
    windowSafeBottom: CGFloat,
    keyboardVisible: Bool
  ) -> CGFloat {
    guard !keyboardVisible, !windowBounds.isEmpty else { return 0 }
    let safeAreaBottom = windowBounds.maxY - safeEdgeY
    let inset = bottomInset(
      viewBounds: windowBounds,
      safeAreaBottom: safeAreaBottom,
      tabBarFrame: tabBarFrame,
      minimumInset: windowSafeBottom
    )
    let correction = safeAreaBottom - inset
    return correction > 0.5 ? correction : 0
  }
}

extension View {
  /// Moves this view down when the bottom safe area it was laid out against
  /// sits above the tab bar's top edge. Apply it to a region whose bottom edge
  /// is the bottom safe-area edge, such as a full-height floating button layer.
  func restsOnTabBar() -> some View {
    modifier(TabBarClearanceModifier())
  }
}

private struct TabBarClearanceModifier: ViewModifier {
  @State private var correction: CGFloat = 0

  func body(content: Content) -> some View {
    content
      // The offset moves only what is drawn and tapped; the probe below keeps
      // measuring the unmoved layout, so the correction never feeds back.
      .offset(y: correction)
      .background {
        TabBarClearanceProbe(correction: $correction)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
  }
}

private struct TabBarClearanceProbe: UIViewRepresentable {
  @Binding var correction: CGFloat

  func makeUIView(context: Context) -> TabBarClearanceProbeView {
    let view = TabBarClearanceProbeView()
    view.onCorrection = { value in correction = value }
    return view
  }

  func updateUIView(_ uiView: TabBarClearanceProbeView, context: Context) {
    uiView.onCorrection = { value in correction = value }
    uiView.setNeedsLayout()
  }
}

/// Measures where its own bottom edge sits against the tab bar.
final class TabBarClearanceProbeView: UIView {
  var onCorrection: ((CGFloat) -> Void)?

  private var reportedCorrection: CGFloat = 0
  private var keyboardVisible = false
  private var settleCheck: Task<Void, Never>?

  private static let logger = Logger(subsystem: "blue.catbird", category: "TabBarClearance")

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    backgroundColor = .clear
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(keyboardWillChangeFrame(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    center.addObserver(
      self, selector: #selector(keyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification, object: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil else {
      settleCheck?.cancel()
      return
    }
    update()
    // The tab bar can still be sliding in when this view arrives; look again
    // once it has settled.
    settleCheck?.cancel()
    settleCheck = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard !Task.isCancelled else { return }
      self?.update()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    update()
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    setNeedsLayout()
  }

  @objc private func keyboardWillChangeFrame(_ notification: Notification) {
    guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
    let screenHeight = window?.windowScene?.screen.bounds.height ?? frame.maxY
    keyboardVisible = frame.height > 0 && frame.minY < screenHeight - 1
    update()
  }

  @objc private func keyboardWillHide(_ notification: Notification) {
    keyboardVisible = false
    update()
  }

  private func update() {
    guard let window, !bounds.isEmpty else { return }
    let frameInWindow = convert(bounds, to: nil)
    let correction = TabBarClearance.downwardCorrection(
      safeEdgeY: frameInWindow.maxY,
      windowBounds: window.bounds,
      tabBarFrame: visibleTabBarFrame(),
      windowSafeBottom: window.safeAreaInsets.bottom,
      keyboardVisible: keyboardVisible
    )
    guard abs(correction - reportedCorrection) > 0.5 else { return }
    reportedCorrection = correction
    if correction > 0 {
      Self.logger.notice(
        "Floating control: safe-area edge sat \(Double(correction), privacy: .public)pt above the tab bar; moved down"
      )
    }
    // Report outside the layout pass that triggered this, so SwiftUI state is
    // never written while it is updating views.
    Task { @MainActor [weak self] in
      self?.onCorrection?(correction)
    }
  }

  /// The visible tab bar of the tab bar controller hosting this view, in window coordinates.
  private func visibleTabBarFrame() -> CGRect? {
    var responder: UIResponder? = self
    while let current = responder, !(current is UIViewController) {
      responder = current.next
    }
    guard let controller = responder as? UIViewController,
          let tabBar = controller.tabBarController?.tabBar,
          tabBar.window != nil, !tabBar.isHidden, tabBar.alpha > 0.01 else { return nil }
    return tabBar.convert(tabBar.bounds, to: nil)
  }
}
#endif
