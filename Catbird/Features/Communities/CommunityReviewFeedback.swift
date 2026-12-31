import SwiftUI

extension CommunityReviewView {
  /// Opening the feed is read-only. Its standard library menu owns Unpin.
  static func canManagePin(_ uri: String, in session: CommunityReviewSession) -> Bool {
    let model = session.current
    return session.hasResults && !session.isBusy && !session.needsCheck && !model.catalogChanged
      && model.canDisplay(.pin(uri)) && !model.reviewSuperseded && model.feeds.contains { $0.uri == uri }
      && model.pinStatus(uri) == .confirmed
  }

  /// This is a read only. PreferencesManager merges pending unpins and preserves
  /// feed changes made while the request was in flight.
  static func refreshPins(for viewerDID: String, in state: AppState) async throws {
    try await state.performSettingsAccountOperation {
      guard state.userDID == viewerDID, state.feedLibraryActions.accountDID == viewerDID else {
        throw FeedLibraryActionError.wrongAccount
      }
      _ = try await state.preferencesManager.refreshSettingsPreferences(expectedAccountDID: viewerDID)
      try Task.checkCancellation()
      await state.feedLibraryActions.refresh()
    }
  }
}

struct CommunityReviewExplanation: View {
  let session: CommunityReviewSession
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if session.current.hasApplied {
      CommunityReviewSummary(model: session.current)
    } else {
      Text(
        "Follows are public on Bluesky. Pins update the feeds on your account. Saving a community is separate and stays on this device."
      )
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
    }
    if session.review == nil, session.unfinished != nil {
      Button("Review unfinished changes") {
        Task { await session.resume() }
      }
      .buttonStyle(.catbird(.tonal, size: .lg))
      .accessibilityIdentifier("community.review.resume")
    }
  }
}

struct CommunityReviewRecovery: View {
  let session: CommunityReviewSession
  let announce: (CommunityReviewModel) -> Void

  var body: some View {
    CatbirdNotice(
      tone: .warning,
      message: recoveryMessage(session.current),
      actionTitle: session.current.canRetry ? "Refresh Status" : "Check Again",
      action: {
        Task {
          await session.load()
          announce(session.current)
        }
      }
    )
    .disabled(session.isBusy)
  }

  private func recoveryMessage(_ model: CommunityReviewModel) -> LocalizedStringKey {
    if model.rateLimited {
      return "The service asked us to pause. Wait a moment, then check again before making more changes."
    }
    if model.canRetry { return "Some changes failed. Retry individual items above." }
    if model.feeds.contains(where: { model.pinStatus($0.uri) == .pendingSync }) {
      return "Catbird will try to sync pending pins. Check again to verify your account."
    }
    return "We couldn’t confirm every item. Check again before making changes."
  }
}

struct CommunityReviewFooter: ViewModifier {
  @Environment(\.catbirdTheme) private var theme

  func body(content: Content) -> some View {
    content
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .catbirdMeasure(.form)
      .background(theme.surface(.canvas))
  }
}
