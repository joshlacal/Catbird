#if os(iOS)
import SwiftUI
import UIKit

/// The reading position a scroll-to-top left behind, offered back for a short while.
@MainActor
@Observable
final class ScrollReturnOffer {
  /// How long the offer stays up after a jump to the top starts.
  static let lifetime: Duration = .seconds(10)
  /// A scroll-to-top from closer than this many viewport heights is easy to undo by hand.
  static let minDistanceInViewports: CGFloat = 1.5
  /// Scrolling this many viewport heights back down means the person has moved on.
  static let dismissDistanceInViewports: CGFloat = 1

  private(set) var isVisible = false
  @ObservationIgnored private(set) var anchor: FeedViewportAnchor?
  @ObservationIgnored private var expiry: Task<Void, Never>?

  func present(returningTo anchor: FeedViewportAnchor, lifetime: Duration = ScrollReturnOffer.lifetime) {
    self.anchor = anchor
    isVisible = true
    expiry?.cancel()
    expiry = Task { @MainActor [weak self] in
      guard (try? await Task.sleep(for: lifetime)) != nil, !Task.isCancelled else { return }
      self?.dismiss()
    }
  }

  func dismiss() {
    expiry?.cancel()
    expiry = nil
    anchor = nil
    isVisible = false
  }

  /// Hands the anchor to the caller and ends the offer.
  func take() -> FeedViewportAnchor? {
    let taken = anchor
    dismiss()
    return taken
  }
}

/// Floating control shown at the top of a feed after a scroll-to-top from far down.
struct ScrollReturnPill: View {
  let offer: ScrollReturnOffer
  let onReturn: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ZStack {
      if offer.isVisible {
        HStack(spacing: .zero) {
          returnButton
          dismissButton
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.onAccent)
        .catbirdGlass(.clear, interactive: true, tinted: true)
        .catbirdElevation(.floating)
        .transition(.scale(scale: 0.9).combined(with: .opacity))
      }
    }
    .allowsHitTesting(offer.isVisible)
    .accessibilityHidden(!offer.isVisible)
    .catbirdAnimation(offer.isVisible ? MotionIntent.enter : MotionIntent.exit, value: offer.isVisible)
  }

  private var returnButton: some View {
    Button(action: onReturn) {
      Label {
        Text("Back to where you were",
          comment: "Button shown after jumping to the top of a feed; returns to the previous reading position")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "arrow.down")
          .catbirdSymbol(.inline, weight: .semibold)
          .accessibilityHidden(true)
      }
      .padding(.leading, Space.lg)
      .padding(.trailing, Space.sm)
      .padding(.vertical, Space.sm)
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .accessibilityIdentifier("feed.scroll-return")
    .accessibilityHint(Text(
      "Returns to the post you were reading before scrolling to the top",
      comment: "Accessibility hint for the return-to-reading-position button"))
    .accessibilityAction(
      named: Text("Dismiss", comment: "VoiceOver action to dismiss the return-to-reading-position button")
    ) {
      offer.dismiss()
    }
  }

  private var dismissButton: some View {
    Button {
      offer.dismiss()
    } label: {
      Image(systemName: "xmark")
        .catbirdSymbol(.inline, weight: .semibold)
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(Text(
      "Dismiss return prompt",
      comment: "Accessibility label for the button that dismisses the return-to-reading-position prompt"))
    .accessibilityIdentifier("feed.scroll-return.dismiss")
  }
}

/// Hosts `ScrollReturnPill` over a UIKit feed, below the top safe area.
@MainActor
final class ScrollReturnPillHost {
  let offer = ScrollReturnOffer()
  private var hostingController: UIHostingController<AnyView>?

  /// Installs the pill over `parent`, or re-renders it when the account's theme and font
  /// settings (applied by `environment`) have been replaced.
  func install(
    in parent: UIViewController,
    environment: (ScrollReturnPill) -> AnyView,
    onReturn: @escaping () -> Void
  ) {
    let rootView = environment(ScrollReturnPill(offer: offer, onReturn: onReturn))
    if let hostingController {
      hostingController.rootView = rootView
      return
    }
    let hosting = UIHostingController(rootView: rootView)
    hosting.sizingOptions = .intrinsicContentSize
    hosting.safeAreaRegions = []
    hosting.view.backgroundColor = .clear
    hosting.view.translatesAutoresizingMaskIntoConstraints = false
    parent.addChild(hosting)
    parent.view.addSubview(hosting.view)
    NSLayoutConstraint.activate([
      hosting.view.centerXAnchor.constraint(equalTo: parent.view.centerXAnchor),
      hosting.view.leadingAnchor.constraint(
        greaterThanOrEqualTo: parent.view.safeAreaLayoutGuide.leadingAnchor, constant: Space.screenMargin),
      hosting.view.trailingAnchor.constraint(
        lessThanOrEqualTo: parent.view.safeAreaLayoutGuide.trailingAnchor, constant: -Space.screenMargin),
      hosting.view.topAnchor.constraint(
        equalTo: parent.view.safeAreaLayoutGuide.topAnchor, constant: Space.sm)
    ])
    hosting.didMove(toParent: parent)
    hostingController = hosting
  }

  func bringToFront() {
    guard let view = hostingController?.view else { return }
    view.superview?.bringSubviewToFront(view)
  }
}
#endif
