import Observation
import SwiftUI

/// Observable wrapper allowing UIKit `BlueskyConversationViewController` to update
/// `BlueskyTranscriptStateOverlayView` without recreating its hosting controller.
@MainActor
@Observable
final class BlueskyOverlayUIState {
  var overlay: BlueskyConversationDetailController.TranscriptOverlayState = .none
}

/// Cross-platform empty, loading, and load-failure overlay for Bluesky DM transcripts.
struct BlueskyTranscriptStateOverlayView: View {
  private let overlayProvider: () -> BlueskyConversationDetailController.TranscriptOverlayState
  let onRetry: () -> Void

  #if os(macOS)
    init(
      overlay: BlueskyConversationDetailController.TranscriptOverlayState,
      onRetry: @escaping () -> Void
    ) {
      self.overlayProvider = { overlay }
      self.onRetry = onRetry
    }
  #endif

  init(
    state: BlueskyOverlayUIState,
    onRetry: @escaping () -> Void
  ) {
    self.overlayProvider = { state.overlay }
    self.onRetry = onRetry
  }

  var body: some View {
    switch self.overlayProvider() {
    case .none:
      EmptyView()
    case .loading:
      ProgressView()
        .accessibilityLabel(Text("Loading…", comment: "Accessibility label for loading chat messages"))
        .allowsHitTesting(false)
        .fixedSize(horizontal: false, vertical: true)
    case .empty:
      CatbirdEmptyState(
        "Say Hello",
        message: "This conversation is brand new. The first message is yours.",
        mood: .curious
      )
      .fixedSize(horizontal: false, vertical: true)
    case .interrupted:
      ErrorStateView(
        message: String(
          localized: "Try again to load this conversation.",
          comment: "Error state message when a conversation stopped loading before it finished."
        ),
        title: String(
          localized: "Messages Not Loaded",
          comment: "Error state title when a conversation stopped loading before it finished."
        ),
        style: .overlay,
        retryAction: self.onRetry
      )
      .fixedSize(horizontal: false, vertical: true)
    case .failed(let message):
      ErrorStateView(
        message: message,
        title: String(
          localized: "Couldn’t Load Messages",
          comment: "Error state title when messages fail to load."
        ),
        systemImage: "wifi.exclamationmark",
        style: .overlay,
        retryAction: self.onRetry
      )
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}
