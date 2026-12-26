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
  /// Invite links, history backup and other per-chat settings.
  @ViewBuilder let settings: () -> Settings

  @Environment(\.catbirdTheme) private var theme
  @State private var confirmingLeave = false
  @State private var memberToRemove: MLSParticipantViewModel?
  @State private var isSavingDetails = false
  @State private var didSaveDetails = false
  @State private var savedFeedbackTask: Task<Void, Never>?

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
      .onDisappear {
        savedFeedbackTask?.cancel()
        savedFeedbackTask = nil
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
      if canManageGroup, let onAddMembers {
        Button(action: onAddMembers) {
          Label {
            Text("Add Members…", comment: "Admin button in encrypted group info to invite or add new members")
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
    HStack(spacing: Space.md) {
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
          }
          Spacer(minLength: Space.sm)
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint(Text("Opens profile", comment: "Accessibility hint on a participant row in encrypted chat info"))

      Menu {
        Button {
          onSelectMember(member)
        } label: {
          Label { Text("View Profile", comment: "Opens a participant's profile from encrypted chat info") } icon: {
            Image(systemName: "person.circle")
          }
        }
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
        if canManageGroup, members.count > 1 {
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
              Image(systemName: "person.2.fill")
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
          .foregroundStyle(theme.semantic(.danger))
      }
      .accessibilityIdentifier("chatInfo.leave")
    }
  }

  @ViewBuilder
  private var detailsSection: some View {
    if canManageGroup {
      Section {
        TextField(
          text: Binding(
            get: { title ?? "" },
            set: {
              title = $0.isEmpty ? nil : $0
              didSaveDetails = false
            }
          )
        ) {
          Text("Group Name", comment: "Placeholder for an encrypted group's name")
        }
        TextField(
          text: Binding(
            get: { groupDescription },
            set: {
              groupDescription = $0
              didSaveDetails = false
            }
          ),
          axis: .vertical
        ) {
          Text("Description", comment: "Placeholder for an encrypted group's description")
        }
        .lineLimit(2...5)
        Button {
          saveDetails()
        } label: {
          HStack(spacing: Space.sm) {
            if isSavingDetails {
              ProgressView()
                .controlSize(.small)
              Text("Saving…", comment: "Progress label while saving group name and description")
            } else if didSaveDetails {
              Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.semantic(.success))
              Text("Saved", comment: "Confirmation label after saving group name and description")
                .foregroundStyle(theme.semantic(.success))
            } else {
              Text("Save Name and Description", comment: "Saves an encrypted group's name and description")
            }
          }
        }
        .disabled(isSavingDetails)
        .accessibilityIdentifier("chatInfo.saveDetails")
      } header: {
        Text("Group Details", comment: "Section header for an encrypted group's name and description")
      }
    } else if !(title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                || !groupDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      Section {
        if let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedTitle.isEmpty {
          LabeledContent("Group Name", value: trimmedTitle)
        }
        let trimmedDescription = groupDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDescription.isEmpty {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Description")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
            Text(verbatim: trimmedDescription)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
          }
        }
      } header: {
        Text("Group Details", comment: "Section header for read-only encrypted group details")
      } footer: {
        Text("Only group admins can edit the group name and description.")
      }
    }
  }

  private func saveDetails() {
    guard !isSavingDetails else { return }
    isSavingDetails = true
    didSaveDetails = false
    savedFeedbackTask?.cancel()
    Task { @MainActor in
      let succeeded = await onSaveDetails()
      isSavingDetails = false
      if succeeded {
        didSaveDetails = true
        savedFeedbackTask = Task { @MainActor in
          try? await Task.sleep(for: .seconds(2.5))
          guard !Task.isCancelled else { return }
          didSaveDetails = false
        }
      }
    }
  }

  private var technicalSection: some View {
    Section {
      DisclosureGroup {
        technicalValue(
          Text("Conversation ID", comment: "Label for an encrypted chat's identifier"), conversationID)
        if let spaceURI {
          technicalValue(Text("Storage Location", comment: "Label for an encrypted chat's Space URI in technical details"), spaceURI)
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

/// Admin sheet to add members to an existing encrypted group using ContactSearchList
/// and Smart Split (direct add for eligible contacts + Private Invite Link routing for others).
struct MLSAddGroupMembersSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let conversationId: String
  let groupTitle: String
  let existingMemberDIDs: Set<String>
  let onMembersUpdated: () async -> Void

  @State private var selectedDIDs: Set<String> = []
  @State private var selectionOrder: [String] = []
  @State private var selectedProfiles: [String: MLSParticipantViewModel] = [:]
  @State private var isAdding = false
  @State private var errorMessage: String?
  @State private var routingPayload: RoutingPayload?

  private struct RoutingPayload: Identifiable, Hashable {
    let id = UUID()
    let inviteLink: MLSInviteRoutingLink
    let directMembers: [MLSParticipantViewModel]
    let scopedRecipients: [MLSParticipantViewModel]
    let excludedAllowIncomingNone: [MLSParticipantViewModel]
    let excludedBlocked: [MLSParticipantViewModel]
  }

  private var newSelectedDIDs: [String] {
    selectionOrder.filter { did in
      !existingMemberDIDs.contains(MLSProfileEnricher.canonicalDID(did))
        && !existingMemberDIDs.contains(did.lowercased())
    }
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if let errorMessage {
          CatbirdNotice(tone: .danger, message: Text(verbatim: errorMessage))
            .padding(.horizontal, Space.screenMargin)
            .padding(.vertical, Space.sm)
        }

        ContactSearchList(
          selectionMode: .multi,
          showMLSStatus: true,
          requiresBlueskyMessageability: false,
          allowSmartSplitSelection: true,
          selectedDIDs: $selectedDIDs,
          selectionOrder: $selectionOrder,
          selectedProfiles: $selectedProfiles
        )
      }
      .navigationTitle(Text("Add Members", comment: "Navigation bar title for admin Add Members sheet in encrypted group"))
      .navigationBarTitleDisplayMode(.inline)
      .catbirdSheetToolbar(
        cancelTitle: "Cancel",
        onCancel: { dismiss() },
        confirmTitle: newSelectedDIDs.isEmpty
          ? "Add"
          : "Add (\(newSelectedDIDs.count))",
        confirmDisabled: newSelectedDIDs.isEmpty || isAdding,
        onConfirm: { Task { await addSelectedMembers() } }
      )
      .navigationDestination(item: $routingPayload) { payload in
        MLSInviteRoutingSheet(
          groupTitle: groupTitle,
          inviteLink: payload.inviteLink,
          directMembers: payload.directMembers,
          recipients: payload.scopedRecipients,
          excludedAllowIncomingNone: payload.excludedAllowIncomingNone,
          excludedBlocked: payload.excludedBlocked,
          embeddedInNavigationStack: true,
          openGroupButtonTitle: String(localized: "Done", comment: "Finishes invite routing after adding members to a group"),
          onOpenGroup: {
            routingPayload = nil
            dismiss()
          }
        )
        .applyAppStateEnvironment(appState)
      }
    }
    .catbirdSheetChrome(detents: [.large])
  }

  @MainActor
  private func addSelectedMembers() async {
    let candidateDIDs = newSelectedDIDs
    guard !candidateDIDs.isEmpty, !isAdding else { return }
    guard let coordinator = appState.mlsCoordinator else {
      errorMessage = String(localized: "Encrypted chat isn’t ready right now. Try again.", comment: "Error when MLS coordinator is unavailable while adding group members")
      return
    }

    isAdding = true
    errorMessage = nil
    defer { isAdding = false }

    let split = await MLSGroupInviteEligibilityResolver.resolve(
      dids: candidateDIDs,
      viewerDID: appState.userDID,
      client: appState.atProtoClient
    )

    let directDIDs = split.directNativeInvite
    let scopedDIDs = split.scopedInviteLink
    let directMembers = directDIDs.compactMap { selectedProfiles[$0] }
    let scopedMembers = scopedDIDs.compactMap { selectedProfiles[$0] }
    let excludedNone = split.excludedAllowIncomingNone.compactMap { selectedProfiles[$0] }
    let excludedBlocked = split.excludedBlocked.compactMap { selectedProfiles[$0] }

    if !directDIDs.isEmpty {
      do {
        _ = try await coordinator.addGroupMembers(
          conversationId: conversationId,
          memberDids: directDIDs
        )
        await onMembersUpdated()
      } catch {
        errorMessage = ChatFailureMessage.text(for: error, context: .addMembers)
        return
      }
    }

    if !scopedDIDs.isEmpty {
      let sortedScoped = scopedDIDs.sorted()
      let effectiveTitle = groupTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? String(localized: "Encrypted Group", comment: "Fallback group name for scoped invite link")
        : groupTitle
      do {
        let link = try await coordinator.createInviteLink(
          CreateInviteLinkInput(
            conversationId: conversationId,
            mode: .open,
            allowedDids: sortedScoped,
            maxUses: UInt32(sortedScoped.count),
            expiresAt: MLSInviteLinkDefaults.defaultScopedLinkExpiry(),
            replaceInviteLinkId: nil,
            previewTitle: effectiveTitle,
            previewDescription: nil,
            inviterHandle: appState.currentUserProfile?.handle.description
          )
        )
        await onMembersUpdated()
        if let routingLink = MLSInviteRoutingLink(link) {
          routingPayload = RoutingPayload(
            inviteLink: routingLink,
            directMembers: directMembers,
            scopedRecipients: scopedMembers,
            excludedAllowIncomingNone: excludedNone,
            excludedBlocked: excludedBlocked
          )
          return
        }
      } catch {
        errorMessage = ChatFailureMessage.text(for: error, context: .addMembers)
        return
      }
    }

    if directDIDs.isEmpty && scopedDIDs.isEmpty {
      errorMessage = String(
        localized: "None of the selected people can be added because of their privacy or block settings.",
        comment: "Error when Smart Split excludes every selected contact while adding members"
      )
      return
    }

    dismiss()
  }
}
#endif
