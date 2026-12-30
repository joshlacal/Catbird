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
    /// Admin privileges for group management (adding/removing people, editing name/description).
    let canManageGroup: Bool
    let errorMessage: String?
    let onToggleMute: () -> Void
    let onSaveDetails: () async -> Bool
    let onSelectMember: (MLSParticipantViewModel) -> Void
    let onAddMembers: (() -> Void)?
    let onStartGroup: (MLSParticipantViewModel) -> Void
    let onReport: (MLSParticipantViewModel) -> Void
    let onBlock: (MLSParticipantViewModel) -> Void
    let onRemove: (MLSParticipantViewModel) async -> Void
    let onLeave: () -> Void
    let onDone: () -> Void
    /// Canonical DIDs of members whose safety key changed and needs review.
    var peerKeyChangeDIDs: Set<String> = []
    /// Opens `MLSPeerRepinSheet` for a member whose safety key changed.
    var onVerifyMember: ((MLSParticipantViewModel) -> Void)?
    /// Opens inline in-chat search for this conversation.
    var onSearchInChat: (() -> Void)?
    /// Opens the Shared Media & Links gallery for this conversation.
    var onOpenSharedGallery: (() -> Void)?
    /// Invite links, history backup and other per-chat settings.
    @ViewBuilder let settings: () -> Settings

    @Environment(\.catbirdTheme) var theme
    @State var confirmingLeave = false
    @State var memberToRemove: MLSParticipantViewModel?
    @State var isSavingDetails = false
    @State var didSaveDetails = false
    @State var savedFeedbackTask: Task<Void, Never>?

    private var isGroup: Bool { members.count > 1 || canManageGroup }

    var body: some View {
      NavigationStack {
        Form {
          kindSection
          membersSection
          actionsSection
          if isGroup {
            detailsSection
          }
          settings()
          technicalSection
          if let errorMessage {
            Section {
              CatbirdNotice(tone: .danger, message: Text(errorMessage))
                .catbirdNoticeRow()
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
          Text(
            "Remove from Group?",
            comment: "Title of the confirmation before removing someone from an encrypted group"
          ),
          isPresented: Binding(get: { memberToRemove != nil }, set: { if !$0 { memberToRemove = nil } }),
          titleVisibility: .visible,
          presenting: memberToRemove
        ) { member in
          Button(role: .destructive) {
            Task { await onRemove(member) }
          } label: {
            Text(
              "Remove \(Self.name(of: member))",
              comment: "Confirms removing a person from an encrypted group. %@ is their name."
            )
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
        .onDisappear {
          savedFeedbackTask?.cancel()
          savedFeedbackTask = nil
        }
      }
    }

    static func hasHandle(_ member: MLSParticipantViewModel) -> Bool {
      !member.handle.isEmpty && !member.handle.hasPrefix("did:")
    }

    static func name(of member: MLSParticipantViewModel) -> String {
      if let displayName = member.displayName, !displayName.isEmpty { return displayName }
      if hasHandle(member) { return "@\(member.handle)" }
      return String(localized: "Someone", comment: "Name for a chat member whose profile has not loaded")
    }
  }

  extension MLSConversationInfoSheet {
    private func hasKeyChange(for member: MLSParticipantViewModel) -> Bool {
      let canonical = MLSProfileEnricher.canonicalDID(member.id)
      return peerKeyChangeDIDs.contains(canonical) || peerKeyChangeDIDs.contains(member.id)
    }

    private var keyChangedMembers: [MLSParticipantViewModel] {
      members.filter { hasKeyChange(for: $0) }
    }

    private var kindSection: some View {
      Section {
        VStack(alignment: .leading, spacing: Space.md) {
          Label {
            VStack(alignment: .leading, spacing: Space.hairline) {
              Text(ChatConversationKind.encrypted.infoTitle)
              Text(ChatConversationKind.encrypted.infoDetail)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.text(.secondary))
            }
          } icon: {
            Image(systemName: "lock.shield.fill")
              .foregroundStyle(theme.semantic(.encryptionShield))
          }

          if let firstChanged = keyChangedMembers.first {
            CatbirdHairline()
            keyChangeSummaryRow(firstChanged: firstChanged)
          }
        }
        .padding(.vertical, Space.xs)
        .accessibilityIdentifier("chatInfo.kind")
      }
    }

    private func keyChangeSummaryRow(firstChanged: MLSParticipantViewModel) -> some View {
      HStack(alignment: .center, spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(
            String(
              localized: "\(keyChangedMembers.count) safety key change to review",
              comment: "Encryption header summary when one or more group members have changed safety keys"
            )
          )
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(theme.semantic(.warning))

          Text(
            String(
              localized: "Compare safety keys out of band to re-pin changed devices.",
              comment: "Subtitle when safety key changes need review"
            )
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
        }

        Spacer(minLength: Space.sm)

        if let onVerifyMember {
          Button {
            onVerifyMember(firstChanged)
          } label: {
            Text(
              String(
                localized: "Review",
                comment: "Button in chat info header to review a changed safety key"
              )
            )
          }
          .buttonStyle(.catbird(.tonal, size: .sm))
          .accessibilityIdentifier("chatInfo.verifySummaryAction")
        }
      }
      .accessibilityIdentifier("chatInfo.verificationSummary")
    }

    private var membersSection: some View {
      Section {
        ForEach(members) { member in
          memberRow(member)
        }
        if canManageGroup, let onAddMembers {
          Button(action: onAddMembers) {
            Label {
              Text(
                "Add Members…",
                comment: "Admin button in encrypted group info to invite or add new members"
              )
            } icon: {
              Image(systemName: "person.badge.plus")
            }
          }
          .accessibilityIdentifier("chatInfo.addMembers")
        }
      } header: {
        Text("People", comment: "Section header listing the people in an encrypted chat")
      }
    }

    private func memberRow(_ member: MLSParticipantViewModel) -> some View {
      let keyChanged = hasKeyChange(for: member)
      return HStack(spacing: Space.sm) {
        memberProfileButton(member, keyChanged: keyChanged)

        if keyChanged, let onVerifyMember {
          Button {
            onVerifyMember(member)
          } label: {
            Image(systemName: "exclamationmark.shield.fill")
              .catbirdSymbol(.row, weight: .medium)
              .foregroundStyle(theme.semantic(.warning))
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.borderless)
          .accessibilityLabel(
            Text(
              "Review safety key for \(Self.name(of: member))",
              comment: "VoiceOver label for the safety key review button on a member row"
            )
          )
          .accessibilityIdentifier("chatInfo.verifyMember.\(member.id)")
        }

        memberActionsMenu(member, keyChanged: keyChanged)
      }
      .accessibilityElement(children: .contain)
    }

    private func memberProfileButton(_ member: MLSParticipantViewModel, keyChanged: Bool) -> some View {
      Button {
        onSelectMember(member)
      } label: {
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
            if keyChanged {
              HStack(spacing: Space.xs) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .catbirdSymbol(.inline)
                  .foregroundStyle(theme.semantic(.warning))
                  .accessibilityHidden(true)
                Text("Key changed", comment: "Member safety key status when key needs review")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.semantic(.warning))
              }
            }
          }
          Spacer(minLength: Space.xs)
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .accessibilityHint(
        Text("Opens profile", comment: "Accessibility hint on a participant row in encrypted chat info")
      )
    }

    private func memberActionsMenu(_ member: MLSParticipantViewModel, keyChanged: Bool) -> some View {
      Menu {
        memberActionsMenuItems(member, keyChanged: keyChanged)
      } label: {
        Image(systemName: "ellipsis.circle")
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.accentText)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(
        Text(
          "Actions for \(Self.name(of: member))",
          comment: "VoiceOver for the actions menu on a person in encrypted chat info. %@ is their name."
        )
      )
    }

    @ViewBuilder
    private func memberActionsMenuItems(_ member: MLSParticipantViewModel, keyChanged: Bool) -> some View {
      if keyChanged, let onVerifyMember {
        Button {
          onVerifyMember(member)
        } label: {
          Label(
            String(
              localized: "Review Safety Key",
              comment: "Menu action to open the safety key sheet for a member whose key changed"
            ),
            systemImage: "key.viewfinder"
          )
        }
      }
      Button {
        onSelectMember(member)
      } label: {
        Label(
          String(localized: "View Profile", comment: "Opens a participant's profile from encrypted chat info"),
          systemImage: "person.circle"
        )
      }
      Button {
        onReport(member)
      } label: {
        Label(
          String(localized: "Report…", comment: "Reports a person from encrypted chat info"),
          systemImage: "exclamationmark.bubble"
        )
      }
      Button(role: .destructive) {
        onBlock(member)
      } label: {
        Label(
          String(localized: "Block…", comment: "Blocks a person from encrypted chat info"),
          systemImage: "hand.raised"
        )
      }
      if canManageGroup, members.count > 1 {
        Button(role: .destructive) {
          memberToRemove = member
        } label: {
          Label(
            String(localized: "Remove from Group", comment: "Removes a person from an encrypted group"),
            systemImage: "person.badge.minus"
          )
        }
      }
    }
  }
#endif
