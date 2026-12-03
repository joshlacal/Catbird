#if os(iOS)
import CatbirdMLSCore
import SwiftUI

/// Encrypted Chat Info: the people in the chat with their avatars and names, the
/// chat's own actions (mute, leave, report), and its settings. Identifiers such
/// as DIDs and the Space URI sit under "Technical Details".
struct MLSConversationInfoSheet<Settings: View>: View {
  let conversationID: String
  /// Everyone in the chat except this account.
  let members: [MLSParticipantViewModel]
  @Binding var title: String?
  @Binding var groupDescription: String
  let spaceURI: String?
  let isMuted: Bool
  /// Removing people is offered only where this account administers the group.
  let canRemoveMembers: Bool
  let errorMessage: String?
  let onToggleMute: () -> Void
  let onSaveDetails: () async -> Void
  let onStartGroup: (MLSParticipantViewModel) -> Void
  let onReport: (MLSParticipantViewModel) -> Void
  let onBlock: (MLSParticipantViewModel) -> Void
  let onRemove: (MLSParticipantViewModel) async -> Void
  let onLeave: () -> Void
  let onDone: () -> Void
  /// Invite links, history backup and other per-chat settings.
  @ViewBuilder let settings: () -> Settings

  @Environment(\.catbirdTheme) private var theme
  @State private var confirmingLeave = false
  @State private var memberToRemove: MLSParticipantViewModel?

  private var isGroup: Bool { members.count > 1 }

  var body: some View {
    NavigationStack {
      Form {
        kindSection
        membersSection
        actionsSection
        detailsSection
        settings()
        technicalSection
        if let errorMessage {
          Section {
            CatbirdNotice(tone: .danger, message: Text(errorMessage))
          }
        }
      }
      .confirmationDialog(
        Text("Leave This Chat?", comment: "Title of the confirmation before leaving an encrypted chat"),
        isPresented: $confirmingLeave,
        titleVisibility: .visible
      ) {
        Button(role: .destructive, action: onLeave) {
          Text("Leave", comment: "Confirms leaving an encrypted chat")
        }
      } message: {
        Text("You will stop receiving new encrypted messages in this conversation on this account.")
      }
      .confirmationDialog(
        Text("Remove from Group?", comment: "Title of the confirmation before removing someone from an encrypted group"),
        isPresented: Binding(get: { memberToRemove != nil }, set: { if !$0 { memberToRemove = nil } }),
        titleVisibility: .visible,
        presenting: memberToRemove
      ) { member in
        Button(role: .destructive) {
          Task { await onRemove(member) }
        } label: {
          Text("Remove \(Self.name(of: member))", comment: "Confirms removing a person from an encrypted group. %@ is their name.")
        }
      }
      .navigationTitle(Text("Chat Info", comment: "Title of the encrypted chat info screen"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(action: onDone) {
            Text("Done", comment: "Closes the chat info screen")
          }
        }
      }
    }
  }

  // MARK: - Sections

  private var kindSection: some View {
    Section {
      Label {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(ChatConversationKind.encrypted.infoTitle)
          Text(ChatConversationKind.encrypted.infoDetail)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
      } icon: {
        Image(systemName: "lock.fill").foregroundStyle(theme.semantic(.encryptionShield))
      }
      .accessibilityIdentifier("chatInfo.kind")
    }
  }

  private var membersSection: some View {
    Section {
      ForEach(members) { member in
        memberRow(member)
      }
    } header: {
      Text("People", comment: "Section header listing the people in an encrypted chat")
    }
  }

  private func memberRow(_ member: MLSParticipantViewModel) -> some View {
    HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: member.avatarURL,
        displayName: member.displayName,
        handle: member.handle,
        size: AvatarSize.md,
        did: member.id
      )
      .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(Self.name(of: member))
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)
        if Self.hasHandle(member) {
          Text(verbatim: "@\(member.handle)")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
      }
      Spacer(minLength: Space.sm)
      Menu {
        Button {
          onReport(member)
        } label: {
          Label { Text("Report…", comment: "Reports a person from encrypted chat info") } icon: {
            Image(systemName: "exclamationmark.bubble")
          }
        }
        Button(role: .destructive) {
          onBlock(member)
        } label: {
          Label { Text("Block…", comment: "Blocks a person from encrypted chat info") } icon: {
            Image(systemName: "hand.raised")
          }
        }
        if canRemoveMembers, isGroup {
          Button(role: .destructive) {
            memberToRemove = member
          } label: {
            Label { Text("Remove from Group", comment: "Removes a person from an encrypted group") } icon: {
              Image(systemName: "person.badge.minus")
            }
          }
        }
      } label: {
        Image(systemName: "ellipsis.circle")
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.accentText)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(Text("Actions for \(Self.name(of: member))", comment: "VoiceOver for the actions menu on a person in encrypted chat info. %@ is their name."))
    }
    .accessibilityElement(children: .contain)
  }

  private var actionsSection: some View {
    Section {
      Toggle(isOn: Binding(get: { isMuted }, set: { _ in onToggleMute() })) {
        Label {
          Text("Mute Notifications", comment: "Toggle that mutes an encrypted chat")
        } icon: {
          Image(systemName: "bell.slash")
        }
      }
      .accessibilityIdentifier("chatInfo.mute")
      if members.count == 1, let peer = members.first {
        Button {
          onStartGroup(peer)
        } label: {
          Label {
            Text("Start Group with \(Self.name(of: peer))…", comment: "Starts an encrypted group with the other person. %@ is their name.")
          } icon: {
            Image(systemName: "person.3.fill")
          }
        }
        .accessibilityIdentifier("chatInfo.startGroupWithPeer")
      }
      Button(role: .destructive) {
        confirmingLeave = true
      } label: {
        Label {
          Text("Leave Chat", comment: "Leaves an encrypted chat")
        } icon: {
          Image(systemName: "rectangle.portrait.and.arrow.right")
        }
      }
      .accessibilityIdentifier("chatInfo.leave")
    }
  }

  private var detailsSection: some View {
    Section {
      TextField(
        text: Binding(get: { title ?? "" }, set: { title = $0.isEmpty ? nil : $0 })
      ) {
        Text("Name", comment: "Placeholder for an encrypted chat's name")
      }
      TextField(text: $groupDescription, axis: .vertical) {
        Text("Description", comment: "Placeholder for an encrypted chat's description")
      }
      .lineLimit(2...5)
      Button {
        Task { await onSaveDetails() }
      } label: {
        Text("Save Name and Description", comment: "Saves an encrypted chat's name and description")
      }
    } header: {
      Text("Details", comment: "Section header for an encrypted chat's name and description")
    }
  }

  private var technicalSection: some View {
    Section {
      DisclosureGroup {
        technicalValue(
          Text("Conversation ID", comment: "Label for an encrypted chat's identifier"), conversationID)
        if let spaceURI {
          technicalValue(Text("ATProto Space", comment: "Label for an encrypted chat's Space URI"), spaceURI)
        }
        ForEach(members) { member in
          technicalValue(Text(verbatim: Self.name(of: member)), member.id)
        }
      } label: {
        Text("Technical Details", comment: "Disclosure holding identifiers of an encrypted chat")
      }
      .accessibilityIdentifier("chatInfo.technicalDetails")
    }
  }

  private func technicalValue(_ label: Text, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      label
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
      Text(verbatim: value)
        .appFont(AppTextRole.caption.monospaced())
        .foregroundStyle(theme.text(.primary))
        .textSelection(.enabled)
    }
    .accessibilityElement(children: .combine)
  }

  // MARK: - Names

  private static func hasHandle(_ member: MLSParticipantViewModel) -> Bool {
    !member.handle.isEmpty && !member.handle.hasPrefix("did:")
  }

  static func name(of member: MLSParticipantViewModel) -> String {
    if let displayName = member.displayName, !displayName.isEmpty { return displayName }
    if hasHandle(member) { return "@\(member.handle)" }
    return String(localized: "Someone", comment: "Name for a chat member whose profile has not loaded")
  }
}
#endif
