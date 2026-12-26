import CatbirdMLSCore
import OSLog
import SwiftUI

/// Explicit invite routing for scoped invitations and general-purpose group links.
///
/// Anti-goal: NEVER sends a Bluesky DM or Bluesky group message silently. Every Bluesky
/// send requires an explicit user tap on a pre-filled editable composer.
struct MLSInviteRoutingSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  let groupTitle: String
  let inviteLink: MLSInviteRoutingLink
  let directMembers: [MLSParticipantViewModel]
  let recipients: [MLSParticipantViewModel]
  let excludedAllowIncomingNone: [MLSParticipantViewModel]
  let excludedBlocked: [MLSParticipantViewModel]
  var embeddedInNavigationStack: Bool = false
  var openGroupButtonTitle: String? = nil
  var onOpenGroup: () -> Void

  #if DEBUG
  var fixtureCanMessageByDID: [String: Bool]?
  #endif

  @State private var messageText: String
  @State private var dmStatusByDID: [String: MLSInviteDMCheckStatus] = [:]
  @State private var isCheckingDM = true
  @State private var sentDIDs: Set<String> = []
  @State private var sendingDIDs: Set<String> = []
  @State private var isSendingGroupDM = false
  @State private var didSendGroupDM = false
  @State private var didCopyLink = false
  @State private var didCopyMessage = false
  @State private var copiedMemberIDs: Set<String> = []
  @State private var copyFeedbackResetTask: Task<Void, Never>?
  @State private var showingQRCode = false
  @State private var errorMessage: String?
  @FocusState private var isMessageFieldFocused: Bool

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSInviteRoutingSheet")
  private var inviteURLString: String { inviteLink.urlString }

  init(
    groupTitle: String,
    inviteLink: MLSInviteRoutingLink,
    directMembers: [MLSParticipantViewModel],
    recipients: [MLSParticipantViewModel],
    excludedAllowIncomingNone: [MLSParticipantViewModel] = [],
    excludedBlocked: [MLSParticipantViewModel] = [],
    initialNote: String? = nil,
    embeddedInNavigationStack: Bool = false,
    openGroupButtonTitle: String? = nil,
    onOpenGroup: @escaping () -> Void
  ) {
    self.groupTitle = groupTitle
    self.inviteLink = inviteLink
    self.directMembers = directMembers
    self.recipients = recipients
    self.excludedAllowIncomingNone = excludedAllowIncomingNone
    self.excludedBlocked = excludedBlocked
    self.embeddedInNavigationStack = embeddedInNavigationStack
    self.openGroupButtonTitle = openGroupButtonTitle
    self.onOpenGroup = onOpenGroup
    let baseMessage = MLSInviteLinkDefaults.defaultInviteMessage(
      groupTitle: groupTitle,
      inviteUrl: inviteLink.urlString
    )
    let trimmedNote = initialNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let composedMessage = trimmedNote.isEmpty ? baseMessage : "\(trimmedNote)\n\n\(baseMessage)"
    self._messageText = State(initialValue: composedMessage)
  }

  #if DEBUG
  init(
    groupTitle: String,
    inviteLink: MLSInviteRoutingLink,
    directMembers: [MLSParticipantViewModel],
    recipients: [MLSParticipantViewModel],
    excludedAllowIncomingNone: [MLSParticipantViewModel] = [],
    excludedBlocked: [MLSParticipantViewModel] = [],
    fixtureCanMessageByDID: [String: Bool],
    onOpenGroup: @escaping () -> Void
  ) {
    self.init(
      groupTitle: groupTitle,
      inviteLink: inviteLink,
      directMembers: directMembers,
      recipients: recipients,
      excludedAllowIncomingNone: excludedAllowIncomingNone,
      excludedBlocked: excludedBlocked,
      onOpenGroup: onOpenGroup
    )
    self.fixtureCanMessageByDID = fixtureCanMessageByDID
  }
  #endif

  private var routingPlan: MLSInviteRoutingPlan {
    MLSInviteRoutingPlan.make(
      scopedDIDs: recipients.map(\.id),
      dmStatusByDID: dmStatusByDID
    )
  }

  private var hasAnyDMOption: Bool {
    guard !recipients.isEmpty else { return false }
    if isCheckingDM { return true }
    return recipients.contains { member in
      (dmStatusByDID[member.id] ?? .unknown).allowsDirectSendAttempt
    }
  }

  private var messageableScopedDIDs: [String] {
    switch routingPlan {
    case .blueskyGroupDM(let messageable, _), .perContactDM(let messageable, _):
      return messageable
    case .manualShareOnly:
      return []
    }
  }

  var body: some View {
    Group {
      if embeddedInNavigationStack {
        routingContent
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button(openGroupButtonTitle ?? String(localized: "Done", comment: "Closes embedded invite routing view")) {
                onOpenGroup()
              }
            }
          }
      } else {
        NavigationStack {
          routingContent
            .catbirdSheetToolbar(cancelTitle: "Skip", onCancel: { onOpenGroup() })
        }
        .catbirdSheetChrome(detents: [.large])
      }
    }
    .sheet(isPresented: $showingQRCode) {
      MLSInviteQRCodeSheet(
        groupTitle: groupTitle,
        inviteURLString: inviteURLString,
        mode: inviteLink.mode,
        restrictedByAllowlist: inviteLink.restrictedByAllowlist
      )
    }
    .task {
      await checkBlueskyAvailability()
    }
    .onDisappear {
      copyFeedbackResetTask?.cancel()
      copyFeedbackResetTask = nil
    }
  }

  private var routingContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        summarySection
        shareLinkSection
        if !recipients.isEmpty {
          messageComposerSection
          scopedContactsSection
        }

        if !excludedAllowIncomingNone.isEmpty || !excludedBlocked.isEmpty {
          excludedContactsSection
        }

        if let errorMessage {
          CatbirdNotice(tone: .danger, message: Text(errorMessage))
        }

        Button {
          isMessageFieldFocused = false
          onOpenGroup()
        } label: {
          Text(
            openGroupButtonTitle
              ?? String(localized: "Open Encrypted Group", comment: "Primary CTA finishing invite routing and opening the newly created encrypted group")
          )
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .accessibilityIdentifier("mlsInviteRouting.openGroup")
      }
      .padding(Space.screenMargin)
    }
    .scrollDismissesKeyboard(.interactively)
    .background(theme.surface(.canvas))
    .navigationTitle(Text("Send Invite Link", comment: "Navigation bar title for post-creation encrypted group invite routing sheet"))
    .modifier(RoutingInlineTitleModifier())
  }

  // MARK: - Sections

  private var summarySection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "lock.shield.fill")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(theme.semantic(.encryptionShield))
          .accessibilityHidden(true)
        Text(groupTitle)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        Spacer()
        if inviteLink.restrictedByAllowlist {
          CatbirdBadge("Invite-only", systemImage: "checkmark.seal", tone: .accent)
        } else if inviteLink.mode == .approvalRequired {
          CatbirdBadge("Approval required", systemImage: "person.badge.shield.checkmark", tone: .warning)
        } else {
          CatbirdBadge("Open invite", systemImage: "lock.open.fill", tone: .success)
        }
      }

      if !directMembers.isEmpty {
        Text(
          "\(directMembers.count) \(directMembers.count == 1 ? "person was" : "people were") added directly.",
          comment: "Number of people added directly before sharing an invite link"
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
      }

      Text(linkAccessDescription)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))

      if let expiresAt = inviteLink.expiresAt, let formatted = MLSInviteLinkDefaults.formattedExpiry(expiresAt) {
        Text("Link expires \(formatted)", comment: "Expiry date for the invite being shared")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
  }

  private var linkAccessDescription: String {
    if inviteLink.restrictedByAllowlist {
      return String(localized: "Only the people this link was created for can use it.", comment: "Access for an invite restricted to specific accounts")
    }
    if inviteLink.mode == .approvalRequired {
      return String(localized: "Anyone with the link can request to join. An admin must approve them.", comment: "Access for an unrestricted invite that requires approval")
    }
    return String(localized: "Anyone with the link can use it, including anyone it’s forwarded to.", comment: "Access for an unrestricted invite")
  }

  private var messageComposerSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Invite Message",
        subtitle: hasAnyDMOption
          ? "Sent via Bluesky Chat only when you tap Send."
          : "Bluesky DMs are closed for these accounts. Copy or share the message below."
      )

      TextField(
        "Invite message",
        text: $messageText,
        axis: .vertical
      )
      .focused($isMessageFieldFocused)
      .lineLimit(3 ... 6)
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.primary))
      .padding(Space.md)
      .catbirdCard(.embed)
      .accessibilityIdentifier("mlsInviteRouting.messageField")

      if !isCheckingDM, routingPlan.supportsBlueskyGroupDM {
        Button {
          isMessageFieldFocused = false
          Task { await sendViaBlueskyGroupDM() }
        } label: {
          Label(
            didSendGroupDM
              ? String(localized: "Sent via Bluesky Group DM", comment: "Confirmation label after sending invite in a Bluesky group DM")
              : String(localized: "Send via Bluesky Group DM (\(messageableScopedDIDs.count))", comment: "Primary explicit button to send invite link via a Bluesky group DM"),
            systemImage: didSendGroupDM ? "checkmark.circle.fill" : "paperplane.fill"
          )
        }
        .buttonStyle(.catbird(didSendGroupDM ? .tonal : .brand, size: .lg, fullWidth: true, isLoading: isSendingGroupDM))
        .disabled(isSendingGroupDM || didSendGroupDM || messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("mlsInviteRouting.sendGroupDM")
      } else if !isCheckingDM, !hasAnyDMOption {
        Button {
          copyInviteMessage()
        } label: {
          Label(
            didCopyMessage
              ? String(localized: "Message Copied", comment: "Confirmation after copying full invite message when Bluesky DMs are closed")
              : String(localized: "Copy Invite Message", comment: "Button to copy full invite message when Bluesky DMs are closed"),
            systemImage: didCopyMessage ? "checkmark" : "doc.on.doc"
          )
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("mlsInviteRouting.copyMessage")
      }
    }
  }

  private var shareLinkSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader("Share Link Directly")

      HStack(spacing: Space.sm) {
        Button {
          copyInviteLink()
        } label: {
          Label(
            didCopyLink
              ? String(localized: "Copied", comment: "Short copied link confirmation")
              : String(localized: "Copy Link", comment: "Button to copy scoped invite link"),
            systemImage: didCopyLink ? "checkmark" : "doc.on.doc"
          )
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .accessibilityIdentifier("mlsInviteRouting.copyLink")

        if let shareURL = URL(string: inviteURLString) {
          Button {
            isMessageFieldFocused = false
            PlatformApplication.presentSharing(items: [shareURL], from: nil)
          } label: {
            Label("Share", systemImage: "square.and.arrow.up")
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
          .accessibilityIdentifier("mlsInviteRouting.shareLink")
        }

        Button {
          isMessageFieldFocused = false
          showingQRCode = true
        } label: {
          Label("QR", systemImage: "qrcode")
        }
        .buttonStyle(.catbird(.tonal, size: .md))
        .accessibilityIdentifier("mlsInviteRouting.showQR")
      }
    }
  }

  private var scopedContactsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "People to Invite (\(recipients.count))",
        subtitle: isCheckingDM
          ? "Checking Bluesky DM availability…"
          : (hasAnyDMOption
            ? "Send individually or share the link directly."
            : "Copy or share the invite link directly.")
      )

      VStack(spacing: 0) {
        ForEach(Array(recipients.enumerated()), id: \.element.id) { index, member in
          if index > 0 {
            CatbirdHairline()
          }
          scopedMemberRow(member)
        }
      }
      .padding(.horizontal, Space.md)
      .catbirdCard(.embed)
    }
  }

  private func scopedMemberRow(_ member: MLSParticipantViewModel) -> some View {
    let status = dmStatusByDID[member.id] ?? (isCheckingDM ? .checking : .unknown)
    let canDM = status == .available
    let isSent = sentDIDs.contains(member.id) || (didSendGroupDM && canDM)
    let isSending = sendingDIDs.contains(member.id)
    let isRowCopied = copiedMemberIDs.contains(member.id)

    return HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: member.avatarURL,
        displayName: member.displayName,
        handle: member.handle,
        size: AvatarSize.sm,
        did: member.id
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: member.displayName ?? "@\(member.handle)")
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Text(verbatim: "@\(member.handle)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)

        if !isCheckingDM && status == .closed {
          Text("Bluesky DMs closed — copy or share link instead", comment: "Fallback caption when a contact does not accept Bluesky DMs")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.tertiary))
        } else if !isCheckingDM && status == .unknown {
          Text("Couldn’t confirm Bluesky DM settings — try Send or copy link", comment: "Caption when checking Bluesky DM availability failed transiently")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.tertiary))
        }
      }

      Spacer(minLength: Space.xs)

      if isCheckingDM {
        ProgressView()
          .controlSize(.small)
      } else if isSent {
        CatbirdBadge("Sent", systemImage: "checkmark", tone: .success)
      } else if status.allowsDirectSendAttempt {
        Button {
          isMessageFieldFocused = false
          Task { await sendDirectDM(to: member) }
        } label: {
          Text("Send", comment: "Explicit send button for sending an invite link to one contact via Bluesky DM")
        }
        .buttonStyle(.catbird(canDM ? .primary : .tonal, size: .sm, isLoading: isSending))
        .disabled(isSending || messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("mlsInviteRouting.send.\(member.id)")
      } else {
        Button {
          copyInviteLink(forMemberID: member.id)
        } label: {
          Label(
            isRowCopied
              ? String(localized: "Copied", comment: "Copied confirmation on recipient row when Bluesky DM is closed")
              : String(localized: "Copy", comment: "Fallback copy link button when Bluesky DM is closed"),
            systemImage: isRowCopied ? "checkmark" : "doc.on.doc"
          )
        }
        .buttonStyle(.catbird(isRowCopied ? .tonal : .outline, size: .sm))
        .accessibilityIdentifier("mlsInviteRouting.copy.\(member.id)")
      }
    }
    .padding(.vertical, Space.md)
  }

  private var excludedContactsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Not Invited (\(excludedAllowIncomingNone.count + excludedBlocked.count))",
        subtitle: "Skipped based on privacy or block settings."
      )

      VStack(spacing: 0) {
        let combined: [(MLSParticipantViewModel, Bool)] =
          excludedAllowIncomingNone.map { ($0, false) } + excludedBlocked.map { ($0, true) }
        ForEach(Array(combined.enumerated()), id: \.element.0.id) { index, item in
          let (member, isBlocked) = item
          if index > 0 {
            CatbirdHairline()
          }
          HStack(spacing: Space.md) {
            CatbirdAvatar(
              url: member.avatarURL,
              displayName: member.displayName,
              handle: member.handle,
              size: AvatarSize.sm,
              did: member.id
            )
            VStack(alignment: .leading, spacing: Space.hairline) {
              Text(verbatim: member.displayName ?? "@\(member.handle)")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(theme.text(.secondary))
                .lineLimit(1)
              Text(
                isBlocked
                  ? String(localized: "Blocked", comment: "Muted reason label for blocked contact in invite routing")
                  : String(localized: "Not accepting encrypted group invites", comment: "Muted reason label when allowIncoming == none")
              )
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.tertiary))
            }
            Spacer()
            CatbirdBadge(
              isBlocked ? "Blocked" : "Opted out",
              tone: isBlocked ? .danger : .neutral
            )
          }
          .padding(.vertical, Space.sm)
        }
      }
      .padding(.horizontal, Space.md)
      .catbirdCard(.embed)
    }
  }

  // MARK: - Actions

  @MainActor
  private func copyInviteLink(forMemberID memberID: String? = nil) {
    isMessageFieldFocused = false
    PlatformApplication.copySensitiveToClipboard(inviteURLString)
    didCopyLink = true
    if let memberID {
      copiedMemberIDs.insert(memberID)
    }
    appState.toastManager.show(
      ToastItem(
        message: String(localized: "Invite link copied", comment: "Toast shown when an encrypted group invite link is copied"),
        icon: "checkmark.circle.fill"
      )
    )
    scheduleCopyFeedbackReset()
  }

  @MainActor
  private func copyInviteMessage() {
    isMessageFieldFocused = false
    let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
    let payload = trimmed.isEmpty ? inviteURLString : trimmed
    PlatformApplication.copySensitiveToClipboard(payload)
    didCopyMessage = true
    appState.toastManager.show(
      ToastItem(
        message: String(localized: "Invite message copied", comment: "Toast shown when an encrypted group invite message is copied"),
        icon: "checkmark.circle.fill"
      )
    )
    scheduleCopyFeedbackReset()
  }

  @MainActor
  private func scheduleCopyFeedbackReset() {
    copyFeedbackResetTask?.cancel()
    copyFeedbackResetTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      didCopyLink = false
      didCopyMessage = false
      copiedMemberIDs.removeAll()
    }
  }

  @MainActor
  private func checkBlueskyAvailability() async {
    #if DEBUG
    if let fixtureCanMessageByDID {
      dmStatusByDID = fixtureCanMessageByDID.mapValues { MLSInviteDMCheckStatus(canMessageResult: $0) }
      isCheckingDM = false
      return
    }
    #endif

    guard !recipients.isEmpty else {
      isCheckingDM = false
      return
    }

    isCheckingDM = true
    defer { isCheckingDM = false }
    let viewerDID = appState.userDID
    var map: [String: MLSInviteDMCheckStatus] = [:]
    for member in recipients {
      let allowed = await appState.chatManager.canMessage(
        members: [viewerDID, member.id],
        forceRefresh: true
      )
      map[member.id] = MLSInviteDMCheckStatus(canMessageResult: allowed)
    }
    dmStatusByDID = map
  }

  @MainActor
  private func sendDirectDM(to member: MLSParticipantViewModel) async {
    let text = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    sendingDIDs.insert(member.id)
    errorMessage = nil
    defer { sendingDIDs.remove(member.id) }

    guard let convoId = await appState.chatManager.startConversationWith(userDID: member.id) else {
      errorMessage = appState.chatManager.errorState.flatMap { UserFacingError.message(for: $0) }
        ?? String(localized: "Couldn’t open a Bluesky DM with @\(member.handle).", comment: "Error when starting Bluesky DM for invite routing")
      return
    }
    let ok = await appState.chatManager.sendInviteLinkMessage(convoId: convoId, text: text)
    if ok {
      sentDIDs.insert(member.id)
    } else {
      errorMessage = appState.chatManager.errorState.flatMap { UserFacingError.message(for: $0) }
        ?? String(localized: "Couldn’t send invite to @\(member.handle).", comment: "Error when sending Bluesky DM invite")
    }
  }

  @MainActor
  private func sendViaBlueskyGroupDM() async {
    let text = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
    let recipients = messageableScopedDIDs
    guard !text.isEmpty, recipients.count >= 2 else { return }

    isSendingGroupDM = true
    errorMessage = nil
    defer { isSendingGroupDM = false }

    guard let convoId = await appState.chatManager.startGroupConversation(
      memberDIDs: recipients,
      name: groupTitle
    ) else {
      logger.warning("Bluesky group DM creation failed; falling back to per-contact send")
      errorMessage = appState.chatManager.errorState.flatMap { UserFacingError.message(for: $0) }
        ?? String(localized: "Couldn’t create a Bluesky group DM. You can send individually below or copy the link.", comment: "Fallback error when Bluesky group DM creation fails")
      return
    }

    let ok = await appState.chatManager.sendInviteLinkMessage(convoId: convoId, text: text)
    if ok {
      didSendGroupDM = true
      for did in recipients {
        sentDIDs.insert(did)
      }
    } else {
      errorMessage = appState.chatManager.errorState.flatMap { UserFacingError.message(for: $0) }
        ?? String(localized: "Couldn’t send the invite message in the Bluesky group DM.", comment: "Error when posting invite link into newly created Bluesky group DM")
    }
  }
}

private struct RoutingInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
