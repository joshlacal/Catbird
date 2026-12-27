#if os(macOS)
  import SwiftUI

  /// The Mac inbox's loading, empty and full-failure states, drawn over the list or as a row in it.
  struct MacOSChatInboxStateView: View {
    let status: UnifiedChatCoordinator.InboxLoadStatus
    let onRefresh: () -> Void
    let onNewConversation: () -> Void

    var body: some View {
      switch status {
      case .loading:
        ProgressView()
      case .fullFailure(let message):
        ErrorStateView(
          message: message,
          title: String(
            localized: "Couldn’t Load Messages", comment: "Error state title when messages fail to load."),
          systemImage: "wifi.exclamationmark",
          style: .overlay,
          retryAction: onRefresh
        )
      case .empty:
        ContentUnavailableView {
          Label("No Conversations", systemImage: "bubble.left.and.bubble.right")
        } description: {
          Text("Start a conversation to see it here.")
        } actions: {
          Button("New Conversation") {
            onNewConversation()
          }
          .buttonStyle(.catbird(.primary, size: .sm))
        }
      case .partialFailure, .ready:
        EmptyView()
      }
    }
  }
#endif
