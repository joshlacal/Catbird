#if os(iOS)
  import Observation
  import SwiftUI

  // MARK: - SwiftUI Body Host

  @MainActor
  @Observable
  final class DirectChatDraftViewState {
    var model: DirectChatDraftModel?
    var recipient: NewConversationRecipient?
  }

  struct DirectChatDraftBodyView: View {
    @Environment(\.catbirdTheme) private var theme

    let recipientDID: String
    let viewState: DirectChatDraftViewState
    let onSelectKind: (ChatConversationKind) -> Void
    let onOpenProfile: () -> Void
    let onOpenConversation: (ChatConversationKind, String) -> Void

    var body: some View {
      if let model = self.viewState.model {
        ScrollView {
          VStack(spacing: Space.lg) {
            self.profileHeader
            DirectChatKindSwitch(
              selected: model.selectedKind,
              encryptedOption: model.encryptedOption,
              isLocked: model.isSending,
              onSelect: self.onSelectKind
            )
            self.kindExplanation(model)
            self.notices(model)
          }
          .padding(.horizontal, Space.xl)
          .padding(.top, Space.x3l)
          .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
      } else {
        Color.clear
      }
    }

    private var profileHeader: some View {
      let recipient = self.viewState.recipient
      return Button(action: self.onOpenProfile) {
        VStack(spacing: Space.sm) {
          CatbirdAvatar(
            url: recipient?.avatarURL,
            displayName: recipient?.displayName,
            handle: recipient?.handle,
            size: AvatarSize.xl,
            did: self.recipientDID
          )
          if let displayName = recipient?.displayName, !displayName.isEmpty {
            Text(verbatim: displayName)
              .appFont(AppTextRole.title3.weight(.semibold))
              .foregroundStyle(self.theme.text(.primary))
          }
          if let handle = recipient?.handle, !handle.isEmpty {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(self.theme.text(.secondary))
          }
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.plain)
      .accessibilityHint(
        Text(
          "Opens their profile",
          comment: "Accessibility hint on the recipient header of a new encrypted chat"
        )
      )
      .accessibilityIdentifier("directChatDraft.profile")
    }

    private func kindExplanation(_ model: DirectChatDraftModel) -> some View {
      Label {
        Text(self.explanation(for: model.selectedKind))
      } icon: {
        Image(systemName: model.selectedKind.optionSystemImage)
      }
      .appFont(AppTextRole.footnote)
      .foregroundStyle(self.theme.text(.secondary))
      .multilineTextAlignment(.center)
      .accessibilityIdentifier("directChatDraft.explanation")
    }

    private func explanation(for kind: ChatConversationKind) -> String {
      switch kind {
      case .encrypted:
        return String(
          localized: "Messages are end-to-end encrypted. Your first message is sent as a chat request.",
          comment: "Explanation under the recipient's profile in a new encrypted chat"
        )
      case .bluesky:
        return String(
          localized: "A direct message on Bluesky. It can’t become an encrypted chat later.",
          comment: "Explanation under the recipient's profile in a new Bluesky DM"
        )
      }
    }

    @ViewBuilder
    private func notices(_ model: DirectChatDraftModel) -> some View {
      if case .unavailable(let reason) = model.encryptedOption {
        self.noticeCard(reason, isError: false) {
          if case .unknown = model.capability {
            Button("Try again") {
              Task { await model.retryCapability() }
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
            .accessibilityIdentifier("directChatDraft.retry")
          }
        }
      }
      if let errorMessage = model.errorMessage {
        self.noticeCard(errorMessage, isError: model.waitingConversationID == nil) {
          if let waiting = model.waitingConversationID {
            Button("Open Chat") { self.onOpenConversation(.encrypted, waiting) }
              .buttonStyle(.catbird(.quiet, size: .sm))
          }
        }
      }
    }

    private func noticeCard<Actions: View>(
      _ text: String,
      isError: Bool,
      @ViewBuilder actions: () -> Actions
    ) -> some View {
      VStack(spacing: Space.sm) {
        Text(verbatim: text)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(isError ? self.theme.semantic(.danger) : self.theme.text(.secondary))
          .multilineTextAlignment(.center)
        actions()
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity)
      .catbirdCard(isError ? .notice(.danger) : .embed)
      .accessibilityIdentifier("directChatDraft.notice")
    }
  }
#endif
