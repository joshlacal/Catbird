#if os(iOS)
  import SwiftUI

  /// The workspace channel a chat info screen describes, when it describes one.
  struct MLSConversationInfoChannel: Equatable, Sendable {
    let name: String
    let topic: String?

    var trimmedTopic: String? {
      let trimmed = topic?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return trimmed.isEmpty ? nil : trimmed
    }
  }

  extension MLSConversationInfoSheet {
    var infoTitle: Text {
      channel == nil
        ? Text("Chat Info", comment: "Title of the encrypted chat info screen")
        : Text("Channel Info", comment: "Title of the workspace channel info screen")
    }

    var leaveDialogTitle: Text {
      channel == nil
        ? Text("Leave This Chat?", comment: "Title of the confirmation before leaving an encrypted chat")
        : Text("Leave This Channel?", comment: "Title of the confirmation before leaving a workspace channel")
    }

    var leaveDialogMessage: Text {
      channel == nil
        ? Text("You will stop receiving new encrypted messages in this conversation on this account.")
        : Text(
          "You will stop receiving new messages in this channel on this account.",
          comment: "Body of the confirmation before leaving a workspace channel"
        )
    }

    var leaveLabel: Text {
      channel == nil
        ? Text("Leave Chat", comment: "Leaves an encrypted chat")
        : Text("Leave Channel", comment: "Leaves a workspace channel")
    }

    var removeDialogTitle: Text {
      channel == nil
        ? Text(
          "Remove from Group?",
          comment: "Title of the confirmation before removing someone from an encrypted group"
        )
        : Text(
          "Remove from Channel?",
          comment: "Title of the confirmation before removing someone from a workspace channel"
        )
    }

    var removeMemberMenuTitle: String {
      channel == nil
        ? String(localized: "Remove from Group", comment: "Removes a person from an encrypted group")
        : String(localized: "Remove from Channel", comment: "Removes a person from a workspace channel")
    }

    /// A channel has its own All, Mentions and Muted choice. The plain switch stays only for a
    /// channel that was already muted with it, so it can still be turned off.
    @ViewBuilder
    var muteToggle: some View {
      if channel == nil || isMuted {
        Toggle(isOn: Binding(get: { isMuted }, set: { _ in onToggleMute() })) {
          Label {
            Text("Mute Notifications", comment: "Toggle that mutes an encrypted chat")
          } icon: {
            Image(systemName: "bell.slash")
          }
        }
        .accessibilityIdentifier("chatInfo.mute")
      }
    }

    @ViewBuilder
    var channelHeaderSection: some View {
      if let channel {
        Section {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(verbatim: "#\(channel.name)")
              .appFont(AppTextRole.title3.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
            if let topic = channel.trimmedTopic {
              Text(verbatim: topic)
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(theme.text(.secondary))
            }
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("chatInfo.channelHeader")
        }
      }
    }
  }
#endif
