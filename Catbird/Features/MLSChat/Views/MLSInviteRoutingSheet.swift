import CatbirdMLSCore
import OSLog
import SwiftUI

/// Post-creation explicit invite-routing sheet shown when Smart Split routes one or more
/// selected contacts to an `allowedDids`-scoped invite link (`Spec §7.1`).
///
/// Anti-goal: NEVER sends a Bluesky DM or Bluesky group message silently. Every Bluesky
/// send requires an explicit user tap on a pre-filled editable composer.
struct MLSInviteRoutingSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let conversationId: String
  let groupTitle: String
  let inviteURLString: String
  let directMembers: [MLSParticipantViewModel]
  let scopedMembers: [MLSParticipantViewModel]
  let excludedAllowIncomingNone: [MLSParticipantViewModel]
  let excludedBlocked: [MLSParticipantViewModel]
  var onOpenGroup: () -> Void

  #if DEBUG
  var fixtureCanMessageByDID: [String: Bool]?
  #endif

  @State private var messageText: String
  @State private var canMessageByDID: [String: Bool] = [:]
  @State private var isCheckingDM = true
  @State private var sentDIDs: Set<String> = []
  @State private var sendingDIDs: Set<String> = []
  @State private var isSendingGroupDM = false
  @State private var didSendGroupDM = false
  @State private var didCopyLink = false
  @State private var showingQRCode = false
  @State private var errorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSInviteRoutingSheet")

  init(
    conversationId: String,
    groupTitle: String,
    inviteURLString: String,
    directMembers: [MLSParticipantViewModel],
    scopedMembers: [MLSParticipantViewModel],
    excludedAllowIncomingNone: [MLSParticipantViewModel] = [],
    excludedBlocked: [MLSParticipantViewModel] = [],
    onOpenGroup: @escaping () -> Void
  ) {
    self.conversationId = conversationId
    self.groupTitle = groupTitle
    self.inviteURLString = inviteURLString
    self.directMembers = directMembers
    self.scopedMembers = scopedMembers
    self.excludedAllowIncomingNone = excludedAllowIncomingNone
    self.excludedBlocked = excludedBlocked
    self.onOpenGroup = onOpenGroup
    self._messageText = State(
      initialValue: MLSInviteLinkDefaults.defaultInviteMessage(
        groupTitle: groupTitle,
        inviteUrl: inviteURLString
      )
    )
  }

  #if DEBUG
  init(
    conversationId: String,
    groupTitle: String,
    inviteURLString: String,
    directMembers: [MLSParticipantViewModel],
    scopedMembers: [MLSParticipantViewModel],
    excludedAllowIncomingNone: [MLSParticipantViewModel] = [],
    excludedBlocked: [MLSParticipantViewModel] = [],
    fixtureCanMessageByDID: [String: Bool],
    onOpenGroup: @escaping () -> Void
  ) {
    self.init(
      conversationId: conversationId,
      groupTitle: groupTitle,
      inviteURLString: inviteURLString,
      directMembers: directMembers,
      scopedMembers: scopedMembers,
      excludedAllowIncomingNone: excludedAllowIncomingNone,
      excludedBlocked: excludedBlocked,
      onOpenGroup: onOpenGroup
    )
    self.fixtureCanMessageByDID = fixtureCanMessageByDID
  }
  #endif

  private var routingPlan: MLSInviteRoutingPlan {
    MLSInviteRoutingPlan.make(
      scopedDIDs: scopedMembers.map(\.id),
      canMessageByDID: canMessageByDID
    )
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
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          summarySection
          messageComposerSection
          shareLinkSection
          scopedContactsSection

          if !excludedAllowIncomingNone.isEmpty || !excludedBlocked.isEmpty {
            excludedContactsSection
          }

          if let errorMessage {
            CatbirdNotice(tone: .danger, message: Text(errorMessage))
          }

          Button {
            onOpenGroup()
          } label: {
            Text("Open Encrypted Group", comment: "Primary CTA finishing invite routing and opening the newly created encrypted group")
          }
          .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
          .accessibilityIdentifier("mlsInviteRouting.openGroup")
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(Text("Send Invite Link", comment: "Navigation bar title for post-creation encrypted group invite routing sheet"))
      .modifier(RoutingInlineTitleModifier())
      .catbirdSheetToolbar(cancelTitle: "Skip", onCancel: { onOpenGroup() })
    }
    .catbirdSheetChrome(detents: [.large])
    .sheet(isPresented: $showingQRCode) {
      MLSInviteQRCodeSheet(
        groupTitle: groupTitle,
        inviteURLString: inviteURLString,
        mode: .open,
        restrictedByAllowlist: true
      )
    }
    .task {
      await checkBlueskyAvailability()
    }
  }

  // MARK: - Sections

  private var summarySection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "lock.shield.fill")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(theme.semantic(.encryptionShield))
        Text(groupTitle)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        Spacer()
        CatbirdBadge("Invite-only · 14d", systemImage: "checkmark.seal", tone: .accent)
      }

      if !directMembers.isEmpty {
        Text(
          "\(directMembers.count) \(directMembers.count == 1 ? "person was" : "people were") added directly. Send this scoped invite link to the remaining \(scopedMembers.count) \(scopedMembers.count == 1 ? "person" : "people") — only they can use it.",
          comment: "Summary when some members joined directly and others need a scoped invite link"
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
      } else {
        Text(
          "Your encrypted group is ready. Send this scoped invite link to the \(scopedMembers.count) \(scopedMembers.count == 1 ? "person" : "people") you selected — only they can use it.",
          comment: "Summary when all selected members are invited via a scoped invite link"
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel)
  }

  private var messageComposerSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Invite Message",
        subtitle: "Sent via Bluesky Chat only when you tap Send."
      )

      TextField(
        "Invite message",
        text: $messageText,
        axis: .vertical
      )
      .lineLimit(3 ... 6)
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.primary))
      .padding(Space.md)
      .catbirdCard(.embed)
      .accessibilityIdentifier("mlsInviteRouting.messageField")

      if !isCheckingDM, routingPlan.supportsBlueskyGroupDM {
        Button {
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
      }
    }
  }

  private var shareLinkSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader("Share Link Directly")

      HStack(spacing: Space.sm) {
        Button {
          PlatformApplication.copyToClipboard(inviteURLString)
          didCopyLink = true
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
          ShareLink(item: shareURL) {
            Label("Share", systemImage: "square.and.arrow.up")
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        }

        Button {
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
        "People to Invite (\(scopedMembers.count))",
        subtitle: isCheckingDM ? "Checking Bluesky DM availability…" : "Send individually or share the link directly."
      )

      VStack(spacing: 0) {
        ForEach(Array(scopedMembers.enumerated()), id: \.element.id) { index, member in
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
    let canDM = canMessageByDID[member.id] == true
    let isSent = sentDIDs.contains(member.id) || (didSendGroupDM && canDM)
    let isSending = sendingDIDs.contains(member.id)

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

        if !isCheckingDM && !canDM {
          Text("Bluesky DMs closed — copy or share link instead", comment: "Fallback caption when a contact does not accept Bluesky DMs")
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
      } else if canDM {
        Button {
          Task { await sendDirectDM(to: member) }
        } label: {
          Text("Send", comment: "Explicit send button for sending an invite link to one contact via Bluesky DM")
        }
        .buttonStyle(.catbird(.primary, size: .sm, isLoading: isSending))
        .disabled(isSending || messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("mlsInviteRouting.send.\(member.id)")
      } else {
        Button {
          PlatformApplication.copyToClipboard(inviteURLString)
          didCopyLink = true
        } label: {
          Text("Copy", comment: "Fallback copy link button when Bluesky DM is closed")
        }
        .buttonStyle(.catbird(.outline, size: .sm))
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
  private func checkBlueskyAvailability() async {
    #if DEBUG
    if let fixtureCanMessageByDID {
      canMessageByDID = fixtureCanMessageByDID
      isCheckingDM = false
      return
    }
    #endif

    isCheckingDM = true
    defer { isCheckingDM = false }
    let viewerDID = appState.userDID
    var map: [String: Bool] = [:]
    for member in scopedMembers {
      let allowed = await appState.chatManager.canMessage(members: [viewerDID, member.id])
      map[member.id] = (allowed == true)
    }
    canMessageByDID = map
  }

  @MainActor
  private func sendDirectDM(to member: MLSParticipantViewModel) async {
    let text = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    sendingDIDs.insert(member.id)
    errorMessage = nil
    defer { sendingDIDs.remove(member.id) }

    guard let convoId = await appState.chatManager.startConversationWith(userDID: member.id) else {
      errorMessage = appState.chatManager.errorState?.localizedDescription
        ?? String(localized: "Couldn’t open a Bluesky DM with @\(member.handle).", comment: "Error when starting Bluesky DM for invite routing")
      return
    }
    let ok = await appState.chatManager.sendInviteLinkMessage(convoId: convoId, text: text)
    if ok {
      sentDIDs.insert(member.id)
    } else {
      errorMessage = appState.chatManager.errorState?.localizedDescription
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
      errorMessage = appState.chatManager.errorState?.localizedDescription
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
      errorMessage = appState.chatManager.errorState?.localizedDescription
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
