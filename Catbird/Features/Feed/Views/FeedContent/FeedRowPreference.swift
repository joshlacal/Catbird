import Petrel
import SwiftUI

extension EnvironmentValues {
  @Entry var feedPreference: FeedRowPreference?
}

/// A menu may outlive its cell, the request or even the account. Keep just the
/// evidence from the original feed entry and ask the visible row to prove it again.
@MainActor
final class FeedRowPreference {
  enum Choice: CaseIterable {
    case more
    case less

    var title: String {
      switch self {
      case .more: String(localized: "Show More Like This")
      case .less: String(localized: "Show Less Like This")
      }
    }

    var symbol: String {
      switch self {
      case .more: "hand.thumbsup"
      case .less: "hand.thumbsdown"
      }
    }
  }

  static let confirmationTitle = String(localized: "Show fewer posts like this?")
  static let explanation = String(
    localized: "Repeated requests may reduce future recommendations from this author and related groups."
  )

  private struct Origin: Equatable {
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let id: String
    let postURI: ATProtocolURI
    let cid: String
    let target: FeedInteractionTarget
    let viewerDID: String
    let feedContext: String
    let reqId: String

    @MainActor
    init?(post: CachedFeedViewPost, target: FeedInteractionTarget?, viewerDID: String?, appState: AppState) {
      guard let viewerDID, viewerDID == appState.userDID, let target,
        post.feedType == "\(viewerDID)-feed:\(target.feedURI)",
        !post.isTemporary, post.smartFilterCollapseRuleID == nil,
        let item = try? post.feedViewPost, let feedContext = item.feedContext, let reqId = item.reqId,
        !appState.postHidingManager.isHidden(item.post.uri.uriString()),
        appState.feedFeedbackManager.canSubmitPreference(
          target: target, feedContext: feedContext, reqId: reqId, viewerDID: viewerDID)
      else { return nil }
      id = post.id
      postURI = item.post.uri
      cid = item.post.cid.string
      self.target = target
      self.viewerDID = viewerDID
      self.feedContext = feedContext
      self.reqId = reqId
    }
  }

  private let origin: Origin
  private weak var appState: AppState?
  private let resolve: @MainActor () -> (CachedFeedViewPost, FeedInteractionTarget?)?
  private let confirmLess: @MainActor (@escaping @MainActor () -> Void) -> Void

  init?(
    post: CachedFeedViewPost, target: FeedInteractionTarget?, viewerDID: String?, appState: AppState,
    resolve: @escaping @MainActor () -> (CachedFeedViewPost, FeedInteractionTarget?)?,
    confirmLess: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
  ) {
    guard let origin = Origin(post: post, target: target, viewerDID: viewerDID, appState: appState) else { return nil }
    self.origin = origin
    self.appState = appState
    self.resolve = resolve
    self.confirmLess = confirmLess
  }

  var isCurrent: Bool {
    guard let appState, !appState.isTransitioningAccounts, !appState.isAccountSwitchSuspended,
      let (post, target) = resolve()
    else { return false }
    return origin == Origin(post: post, target: target, viewerDID: origin.viewerDID, appState: appState)
  }

  func matches(_ post: AppBskyFeedDefs.PostView, in appState: AppState) -> Bool {
    self.appState === appState && origin.postURI == post.uri && origin.cid == post.cid.string && isCurrent
  }

  /// A swipe completes once handled locally. Only the generator can acknowledge delivery.
  @discardableResult
  func submit(_ choice: Choice) -> Bool {
    guard isCurrent else { return report(.unavailable) }
    if choice == .less {
      confirmLess { self.send(.less) }
      return true
    }
    return send(.more)
  }

  @discardableResult
  private func send(_ choice: Choice) -> Bool {
    guard let appState, isCurrent else { return report(.unavailable) }
    let manager = appState.feedFeedbackManager
    switch choice {
    case .more:
      return report(
        manager.sendShowMore(
          postURI: origin.postURI, target: origin.target, feedContext: origin.feedContext,
          reqId: origin.reqId, viewerDID: origin.viewerDID))
    case .less:
      return report(
        manager.sendShowLess(
          postURI: origin.postURI, target: origin.target, feedContext: origin.feedContext,
          reqId: origin.reqId, viewerDID: origin.viewerDID))
    }
  }

  private func report(_ disposition: FeedFeedbackDisposition) -> Bool {
    guard let appState, !appState.isTransitioningAccounts, !appState.isAccountSwitchSuspended else { return false }
    let toast: ToastItem
    switch disposition {
    case .queued:
      toast = ToastItem(message: String(localized: "Feedback queued"), icon: "clock")
    case .confirmed:
      toast = ToastItem(message: String(localized: "The feed received your feedback"))
    case .unconfirmed:
      toast = ToastItem(
        message: String(localized: "Delivery unconfirmed. No repeat sent."), icon: "questionmark.circle")
    case .unavailable:
      toast = ToastItem(
        message: String(localized: "Feedback unavailable for this post"), icon: "exclamationmark.circle")
    }
    appState.toastManager.show(toast)
    switch disposition {
    case .queued, .confirmed: return true
    case .unconfirmed, .unavailable: return false
    }
  }
}
