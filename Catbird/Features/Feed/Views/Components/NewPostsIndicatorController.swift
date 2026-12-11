//
//  NewPostsIndicatorController.swift
//  Catbird
//
//  Hosts `NewPostsIndicator` over a UIKit feed using an intrinsic-size `UIHostingController`,
//  matching `ScrollReturnPillHost` so touches outside the visible capsule pass through cleanly.
//

import Observation
import SwiftUI
#if os(iOS)
import UIKit

/// Observable pill state bridged from `FeedStateManager` into `NewPostsIndicatorHost`.
@MainActor
@Observable
final class NewPostsIndicatorState {
  var newPostsCount: Int = 0
  var authorAvatars: [String] = []

  var isVisible: Bool { newPostsCount > 0 }

  func update(count: Int, avatars: [String]) {
    let clampedCount = max(0, count)
    let trimmedAvatars = clampedCount > 0 ? Array(avatars.prefix(3)) : []
    guard newPostsCount != clampedCount || authorAvatars != trimmedAvatars else { return }
    newPostsCount = clampedCount
    authorAvatars = trimmedAvatars
  }

  func clear() {
    update(count: 0, avatars: [])
  }
}

/// SwiftUI wrapper that observes `NewPostsIndicatorState` inside the intrinsic-size hosting view.
struct NewPostsIndicatorHostView: View {
  let state: NewPostsIndicatorState
  let onActivate: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    NewPostsIndicator(
      newPostsCount: state.newPostsCount,
      authorAvatars: state.authorAvatars,
      onActivate: onActivate,
      onDismiss: onDismiss
    )
  }
}

/// Hosts `NewPostsIndicator` over a UIKit feed at the top-center safe area edge.
/// Uses `sizingOptions = .intrinsicContentSize` and toggles `isUserInteractionEnabled` so
/// touches outside the visible capsule never get intercepted.
@MainActor
final class NewPostsIndicatorHost {
  let state = NewPostsIndicatorState()
  private var hostingController: UIHostingController<AnyView>?

  /// Installs the indicator over `parent`, or updates its SwiftUI environment when the
  /// account's theme or font settings change.
  func install(
    in parent: UIViewController,
    environment: (NewPostsIndicatorHostView) -> AnyView,
    onActivate: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    let rootView = environment(
      NewPostsIndicatorHostView(
        state: state,
        onActivate: onActivate,
        onDismiss: onDismiss
      )
    )
    if let hostingController {
      hostingController.rootView = rootView
      hostingController.view.isUserInteractionEnabled = state.isVisible
      return
    }

    let hosting = UIHostingController(rootView: rootView)
    hosting.sizingOptions = .intrinsicContentSize
    hosting.safeAreaRegions = []
    hosting.view.backgroundColor = .clear
    hosting.view.clipsToBounds = false
    hosting.view.isUserInteractionEnabled = state.isVisible
    hosting.view.translatesAutoresizingMaskIntoConstraints = false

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

  func update(count: Int, avatars: [String]) {
    state.update(count: count, avatars: avatars)
    hostingController?.view.isUserInteractionEnabled = state.isVisible
    if state.isVisible {
      bringToFront()
    }
  }

  func clear() {
    update(count: 0, avatars: [])
  }

  func bringToFront() {
    guard let view = hostingController?.view else { return }
    view.superview?.bringSubviewToFront(view)
  }
}
#endif
