//
//  NewPostsIndicatorController.swift
//  Catbird
//
//  Hosts `NewPostsIndicator` over a UIKit feed using an intrinsic-size `UIHostingController`,
//  matching `ScrollReturnPillHost` so touches outside the visible capsule pass through to the feed.
//

#if os(iOS)
import Observation
import SwiftUI
import UIKit

/// Observable presentation state bridging `FeedStateManager` updates into `NewPostsPillHost`.
@MainActor
@Observable
final class NewPostsPillState {
  var count: Int = 0
  var authorAvatars: [String] = []
  var isVisible: Bool = false
  var presentationID: Int = 0
}

private struct NewPostsPillHostView: View {
  let state: NewPostsPillState
  let onActivate: () -> Void
  let onDismiss: () -> Void

  private var showsPill: Bool {
    state.isVisible && state.count > 0
  }

  var body: some View {
    ZStack {
      if showsPill {
        NewPostsIndicator(
          newPostsCount: state.count,
          authorAvatars: state.authorAvatars,
          onActivate: onActivate,
          onDismiss: onDismiss
        )
        .id(state.presentationID)
      }
    }
    .allowsHitTesting(showsPill)
    .accessibilityHidden(!showsPill)
    .catbirdAnimation(showsPill ? MotionIntent.enter : MotionIntent.exit, value: showsPill)
  }
}

/// Hosts `NewPostsIndicator` at the top-center of a UIKit feed without intercepting touches
/// outside the visible capsule bounds.
@MainActor
final class NewPostsPillHost {
  let state = NewPostsPillState()
  private var hostingController: UIHostingController<AnyView>?

  /// Installs the pill over `parent`, or re-applies its SwiftUI environment when theme/account changes.
  func install(
    in parent: UIViewController,
    environment: (AnyView) -> AnyView,
    onActivate: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    let rootView = environment(
      AnyView(
        NewPostsPillHostView(
          state: state,
          onActivate: onActivate,
          onDismiss: onDismiss
        )
      )
    )
    if let hostingController {
      hostingController.rootView = rootView
      return
    }

    let hosting = UIHostingController(rootView: rootView)
    hosting.sizingOptions = .intrinsicContentSize
    hosting.safeAreaRegions = []
    hosting.view.backgroundColor = .clear
    hosting.view.clipsToBounds = false
    hosting.view.translatesAutoresizingMaskIntoConstraints = false
    hosting.view.isUserInteractionEnabled = state.isVisible && state.count > 0

    parent.addChild(hosting)
    parent.view.addSubview(hosting.view)

    NSLayoutConstraint.activate([
      hosting.view.centerXAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.centerXAnchor),
      hosting.view.topAnchor.constraint(
        equalTo: parent.view.safeAreaLayoutGuide.topAnchor,
        constant: Space.sm
      ),
      hosting.view.leadingAnchor.constraint(
        greaterThanOrEqualTo: parent.view.safeAreaLayoutGuide.leadingAnchor,
        constant: Space.screenMargin
      ),
      hosting.view.trailingAnchor.constraint(
        lessThanOrEqualTo: parent.view.safeAreaLayoutGuide.trailingAnchor,
        constant: -Space.screenMargin
      ),
    ])
    hosting.didMove(toParent: parent)
    hostingController = hosting
  }

  /// Syncs the hosted pill with `FeedStateManager`'s latest new-posts state.
  func update(count: Int, avatars: [String], isVisible: Bool) {
    let shouldShow = isVisible && count > 0
    let wasVisible = state.isVisible && state.count > 0

    state.count = shouldShow ? count : 0
    state.authorAvatars = shouldShow ? avatars : []
    if shouldShow && !wasVisible {
      state.presentationID &+= 1
    }
    state.isVisible = shouldShow
    hostingController?.view.isUserInteractionEnabled = shouldShow
    if shouldShow {
      bringToFront()
    }
  }

  func dismiss() {
    state.isVisible = false
    state.count = 0
    state.authorAvatars = []
    hostingController?.view.isUserInteractionEnabled = false
  }

  func bringToFront() {
    guard let view = hostingController?.view else { return }
    view.superview?.bringSubviewToFront(view)
  }
}
#endif
