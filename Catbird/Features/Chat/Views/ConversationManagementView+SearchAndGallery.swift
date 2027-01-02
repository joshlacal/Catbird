import SwiftUI

/// Callbacks supplied via environment to `ConversationManagementView` so Bluesky Conversation Info
/// can launch inline `Search in Chat` or `Shared Media & Links` on both iOS and macOS.
struct ChatInfoSearchActions {
  var onSearchInChat: (() -> Void)?
  var onOpenSharedGallery: (() -> Void)?
}

private struct ChatInfoSearchActionsKey: EnvironmentKey {
  static let defaultValue = ChatInfoSearchActions()
}

extension EnvironmentValues {
  var chatInfoSearchActions: ChatInfoSearchActions {
    get { self[ChatInfoSearchActionsKey.self] }
    set { self[ChatInfoSearchActionsKey.self] = newValue }
  }
}

extension ConversationManagementView {
  @ViewBuilder
  var headerAndSearchSections: some View {
    headerSection
    ConversationInfoSearchSection()
  }
}

private struct ConversationInfoSearchSection: View {
  @Environment(\.chatInfoSearchActions) private var actions
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    if actions.onSearchInChat != nil || actions.onOpenSharedGallery != nil {
      Section {
        if let onSearchInChat = actions.onSearchInChat {
          Button {
            dismiss()
            onSearchInChat()
          } label: {
            Label(
              String(localized: "Search in Chat", comment: "Opens inline search in a Bluesky DM"),
              systemImage: "magnifyingglass"
            )
          }
          .accessibilityIdentifier("conversationInfo.searchInChat")
        }
        if let onOpenSharedGallery = actions.onOpenSharedGallery {
          Button {
            dismiss()
            onOpenSharedGallery()
          } label: {
            Label(
              String(localized: "Shared Media & Links", comment: "Opens shared gallery in a Bluesky DM"),
              systemImage: "photo.on.rectangle.angled"
            )
          }
          .accessibilityIdentifier("conversationInfo.sharedMediaAndLinks")
        }
      }
    }
  }
}
