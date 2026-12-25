import AuthenticationServices
import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

// MARK: - Upgrade Planner (Pure, Unit-Testable)

/// Pure planning helper for upgrading an existing Bluesky group or 1:1 DM into a new
/// end-to-end encrypted group (`Spec §7.2`).
enum MLSBlueskyUpgradePlanner {
  struct UpgradePlan: Equatable, Sendable {
    let sourceConvoId: String
    let isSourceGroup: Bool
    let defaultTitle: String
    let directNativeDIDs: [String]
    let scopedInviteDIDs: [String]
    let excludedAllowIncomingNoneDIDs: [String]
    let excludedBlockedDIDs: [String]

    var needsScopedInviteLink: Bool { !scopedInviteDIDs.isEmpty }
    var scopedLinkMaxUses: UInt32? {
      scopedInviteDIDs.isEmpty ? nil : UInt32(scopedInviteDIDs.count)
    }
    var sortedScopedAllowedDIDs: [String]? {
      scopedInviteDIDs.isEmpty ? nil : scopedInviteDIDs.sorted()
    }
    var totalEligibleCount: Int { directNativeDIDs.count + scopedInviteDIDs.count }
  }

  static func makePlan(
    sourceConvoId: String,
    isSourceGroup: Bool,
    sourceGroupName: String?,
    members: [MLSParticipantViewModel],
    viewerDID: String,
    smartSplit: MLSGroupSmartSplitResult
  ) -> UpgradePlan {
    let eligibleSet = Set(smartSplit.directNativeInvite + smartSplit.scopedInviteLink)
    let eligibleParticipants = members.filter { eligibleSet.contains($0.id) && $0.id != viewerDID }
    let title = MLSGroupTitleHelper.effectiveTitle(
      customTitle: sourceGroupName,
      participants: eligibleParticipants
    )
    return UpgradePlan(
      sourceConvoId: sourceConvoId,
      isSourceGroup: isSourceGroup,
      defaultTitle: title,
      directNativeDIDs: smartSplit.directNativeInvite,
      scopedInviteDIDs: smartSplit.scopedInviteLink,
      excludedAllowIncomingNoneDIDs: smartSplit.excludedAllowIncomingNone,
      excludedBlockedDIDs: smartSplit.excludedBlocked
    )
  }
}

// MARK: - Upgrade Bluesky Chat Sheet (`Spec §7.2`)

/// Guides the user through spinning up a new, independent end-to-end encrypted group from an
/// existing Bluesky group chat or 1:1 DM, with viewer-aware Smart Split (`2a`) and a pre-filled
/// explicit confirmation composer targeting `convo.id` (NEVER sends silently).
struct UpgradeBlueskyChatSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let conversationId: String
  let isGroupConversation: Bool
  let initialMembers: [MLSParticipantViewModel]
  let initialGroupName: String?
  var onOpenEncryptedGroup: ((String) -> Void)?

  #if DEBUG
  var debugFixtureSplit: MLSGroupSmartSplitResult?
  var debugFixtureCreatedLinkURL: String?
  #endif

  private enum Phase {
    case preview
    case confirmPostInvite(createdConversationId: String, inviteURL: String)
  }

  @State private var phase: Phase = .preview
  @State private var groupTitle: String
  @State private var smartSplit: MLSGroupSmartSplitResult = .empty
  @State private var isLoadingSplit = true
  @State private var isSettingUpMLS = false
  @State private var isCreating = false
  @State private var isPostingToBluesky = false
  @State private var composerText = ""
  @State private var didCopyLink = false
  @State private var errorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "UpgradeBlueskyChatSheet")

  init(
    conversation: ChatBskyConvoDefs.ConvoView,
    currentUserDID: String,
    onOpenEncryptedGroup: ((String) -> Void)? = nil
  ) {
    let nonSelfMembers = conversation.members
      .filter { member in
        let did = member.did.didString()
        return did != currentUserDID && !member.isDeletedBlueskyChatAccount
      }
      .map { member in
        MLSParticipantViewModel(
          id: member.did.didString(),
          handle: member.handle.description,
          displayName: member.displayName,
          avatarURL: member.finalAvatarURL()
        )
      }
    self.conversationId = conversation.id
    self.isGroupConversation = conversation.isGroupConversation
    self.initialMembers = nonSelfMembers
    self.initialGroupName = conversation.groupMetadata?.name
    self.onOpenEncryptedGroup = onOpenEncryptedGroup
    self._groupTitle = State(
      initialValue: MLSGroupTitleHelper.effectiveTitle(
        customTitle: conversation.groupMetadata?.name,
        participants: nonSelfMembers
      )
    )
  }

  #if DEBUG
  init(
    fixtureTitle: String,
    isGroup: Bool,
    members: [MLSParticipantViewModel],
    split: MLSGroupSmartSplitResult,
    createdLinkURL: String? = nil
  ) {
    self.conversationId = "fixture-bsky-convo"
    self.isGroupConversation = isGroup
    self.initialMembers = members
    self.initialGroupName = fixtureTitle
    self.onOpenEncryptedGroup = nil
    self.debugFixtureSplit = split
    self.debugFixtureCreatedLinkURL = createdLinkURL
    self._groupTitle = State(initialValue: fixtureTitle)
  }
  #endif

  private var mlsEnabled: Bool {
    #if DEBUG
    if debugFixtureSplit != nil { return true }
    #endif
    return appState.isMLSRuntimeAllowed
  }

  private var memberByDID: [String: MLSParticipantViewModel] {
    Dictionary(uniqueKeysWithValues: initialMembers.map { ($0.id, $0) })
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          switch phase {
          case .preview:
            previewPhaseContent
          case .confirmPostInvite(let createdId, let inviteURL):
            confirmComposerPhaseContent(createdConversationId: createdId, inviteURL: inviteURL)
          }
        }
        .padding(Space.screenMargin)
      }
      .background(theme.surface(.canvas))
      .navigationTitle(
        Text(
          isGroupConversation
            ? String(localized: "Upgrade to Encrypted Group", comment: "Navigation title for upgrading a Bluesky group chat")
            : String(localized: "Upgrade to Encrypted Chat", comment: "Navigation title for upgrading a Bluesky 1:1 DM")
        )
      )
      .modifier(UpgradeInlineTitleModifier())
      .catbirdSheetToolbar(cancelTitle: "Cancel", onCancel: { dismiss() })
    }
    .catbirdSheetChrome(detents: [.large])
    .task {
      await loadSmartSplit()
    }
  }

  // MARK: - Phase 1: Preview & Smart Split

  @ViewBuilder
  private var previewPhaseContent: some View {
    CatbirdNotice(
      tone: .info,
      title: Text(
        isGroupConversation
          ? String(localized: "New Encrypted Group", comment: "Reassurance notice title in UpgradeBlueskyChatSheet for a group")
          : String(localized: "New Encrypted Chat", comment: "Reassurance notice title in UpgradeBlueskyChatSheet for a 1:1 DM")
      ),
      message: Text(
        isGroupConversation
          ? String(localized: "Your existing Bluesky group stays untouched. Only members of this chat can use the private invite link.", comment: "Reassurance notice in UpgradeBlueskyChatSheet for a group")
          : String(localized: "Your existing Bluesky DM stays untouched. If a private invite link is needed, only this person can use it.", comment: "Reassurance notice in UpgradeBlueskyChatSheet for a 1:1 DM")
      )
    )

    if !mlsEnabled {
      VStack(spacing: Space.md) {
        Text("Turn on encrypted chat for your account to upgrade this conversation.", comment: "Explanation when encrypted chat is off during Bluesky chat upgrade")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))

        Button {
          Task { await setupMLS() }
        } label: {
          Text("Set Up Encrypted Chat", comment: "CTA to enable encrypted chat inside UpgradeBlueskyChatSheet")
        }
        .buttonStyle(.catbird(.brand, size: .lg, fullWidth: true, isLoading: isSettingUpMLS))
        .disabled(isSettingUpMLS)
      }
      .padding(Space.lg)
      .catbirdCard(.embed, radius: .lg)
    } else if let eligibility = appState.spacesEligibility, !eligibility.eligible {
      MLSSpacesRequiredGateView(
        eligibility: eligibility,
        onReauthorizeScopes: { present in
          await appState.reauthorizeSpacesForMLS(present: present)
        },
        onRefreshCheck: {
          try? await appState.initializeMLS()
        }
      )
      .catbirdCard(.embed, radius: .lg)
    } else {
      if isGroupConversation {
        VStack(alignment: .leading, spacing: Space.sm) {
          CatbirdSectionHeader("Group Name")

          TextField(
            String(localized: "Group name (optional)", comment: "Placeholder for editable group title in UpgradeBlueskyChatSheet"),
            text: $groupTitle
          )
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .padding(Space.md)
          .catbirdCard(.embed)
          .accessibilityIdentifier("upgradeBlueskyChat.titleField")
        }
      }

      smartSplitCard

      if let errorMessage {
        CatbirdNotice(tone: .danger, message: Text(errorMessage))
      }

      Button {
        Task { await createEncryptedGroup() }
      } label: {
        Text(
          isGroupConversation
            ? String(localized: "Create Encrypted Group", comment: "Primary CTA creating the encrypted counterpart to a Bluesky group chat")
            : String(localized: "Create Encrypted Chat", comment: "Primary CTA creating the encrypted counterpart to a 1:1 Bluesky DM")
        )
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isCreating))
      .disabled(isCreating || isLoadingSplit || smartSplit.totalEligibleCount == 0)
      .accessibilityIdentifier("upgradeBlueskyChat.createButton")
    }
  }

  private var smartSplitCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      CatbirdSectionHeader(
        "Member Breakdown",
        subtitle: isLoadingSplit ? "Checking encrypted chat and privacy settings…" : "\(initialMembers.count) \(initialMembers.count == 1 ? "member" : "members") in this Bluesky chat"
      )

      if isLoadingSplit {
        HStack(spacing: Space.sm) {
          ProgressView()
            .controlSize(.small)
          Text("Checking who can join directly…", comment: "Loading text while computing Smart Split for Bluesky chat upgrade")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .padding(.vertical, Space.sm)
      } else {
        if !smartSplit.directNativeInvite.isEmpty {
          upgradeBucketSection(
            title: String(localized: "Direct Encrypted Invite (\(smartSplit.directNativeInvite.count))", comment: "Direct invite bucket header in UpgradeBlueskyChatSheet"),
            badgeText: "Direct",
            badgeTone: .success,
            dids: smartSplit.directNativeInvite,
            reason: nil
          )
        }
        if !smartSplit.scopedInviteLink.isEmpty {
          upgradeBucketSection(
            title: String(localized: "Private Invite Link (\(smartSplit.scopedInviteLink.count))", comment: "Private invite link bucket header in UpgradeBlueskyChatSheet"),
            badgeText: String(localized: "Private Link · 14d", comment: "Badge for private invite link expiring in 14 days"),
            badgeTone: .accent,
            dids: smartSplit.scopedInviteLink,
            reason: nil
          )
        }
        if !smartSplit.excludedAllowIncomingNone.isEmpty {
          upgradeBucketSection(
            title: String(localized: "Not Accepting Invites (\(smartSplit.excludedAllowIncomingNone.count))", comment: "Excluded allowIncoming == none header in UpgradeBlueskyChatSheet"),
            badgeText: "Excluded",
            badgeTone: .neutral,
            dids: smartSplit.excludedAllowIncomingNone,
            reason: String(localized: "Not accepting encrypted group invites", comment: "Excluded allowIncoming == none reason")
          )
        }
        if !smartSplit.excludedBlocked.isEmpty {
          upgradeBucketSection(
            title: String(localized: "Blocked (\(smartSplit.excludedBlocked.count))", comment: "Excluded blocked header in UpgradeBlueskyChatSheet"),
            badgeText: "Blocked",
            badgeTone: .danger,
            dids: smartSplit.excludedBlocked,
            reason: String(localized: "Blocked", comment: "Excluded blocked reason")
          )
        }
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
    .accessibilityIdentifier("upgradeBlueskyChat.smartSplitCard")
  }

  private func upgradeBucketSection(
    title: String,
    badgeText: String,
    badgeTone: CatbirdTone,
    dids: [String],
    reason: String?
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
        Spacer()
        CatbirdBadge(Text(verbatim: badgeText), tone: badgeTone)
      }

      ForEach(dids, id: \.self) { did in
        let profile = memberByDID[did]
        HStack(spacing: Space.sm) {
          CatbirdAvatar(
            url: profile?.avatarURL,
            displayName: profile?.displayName,
            handle: profile?.handle,
            size: AvatarSize.xs,
            did: did
          )
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(verbatim: profile?.displayName ?? profile.map { "@\($0.handle)" } ?? did)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(reason == nil ? theme.text(.primary) : theme.text(.secondary))
              .lineLimit(1)
            if let reason {
              Text(reason)
                .appFont(AppTextRole.caption2)
                .foregroundStyle(theme.text(.tertiary))
            }
          }
          Spacer()
        }
      }
    }
  }

  // MARK: - Phase 2: Pre-Filled Explicit Confirmation Composer

  private func confirmComposerPhaseContent(
    createdConversationId: String,
    inviteURL: String
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .success,
        title: Text(
          isGroupConversation
            ? String(localized: "Encrypted Group Created", comment: "Confirmation banner after encrypted group is created in UpgradeBlueskyChatSheet")
            : String(localized: "Encrypted Chat Created", comment: "Confirmation banner after 1:1 encrypted chat is created in UpgradeBlueskyChatSheet")
        ),
        message: Text(
          isGroupConversation
            ? String(localized: "Post this private invite link in your Bluesky group so the remaining members can join. Only members of this chat can redeem it.", comment: "Explanation before explicitly posting invite link into Bluesky group chat")
            : String(localized: "Post this private invite link in your Bluesky DM so they can join your encrypted chat. Only they can redeem it.", comment: "Explanation before explicitly posting invite link into 1:1 Bluesky DM")
        )
      )

      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader(
          "Message to Bluesky Chat",
          subtitle: "Nothing is sent until you tap Post Invite."
        )

        TextField("Invite message", text: $composerText, axis: .vertical)
          .lineLimit(3 ... 6)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .padding(Space.md)
          .catbirdCard(.embed)
          .accessibilityIdentifier("upgradeBlueskyChat.composerField")
      }

      if let errorMessage {
        CatbirdNotice(tone: .danger, message: Text(errorMessage))
      }

      VStack(spacing: Space.sm) {
        Button {
          Task { await postInviteAndOpen(createdConversationId: createdConversationId) }
        } label: {
          Label("Post Invite in Bluesky Chat", systemImage: "paperplane.fill")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isPostingToBluesky))
        .disabled(isPostingToBluesky || composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("upgradeBlueskyChat.postInviteButton")

        HStack(spacing: Space.sm) {
          Button {
            PlatformApplication.copySensitiveToClipboard(inviteURL)
            didCopyLink = true
          } label: {
            Label(
              didCopyLink
                ? String(localized: "Copied", comment: "Copied confirmation on UpgradeBlueskyChatSheet")
                : String(localized: "Copy Link", comment: "Copy link button on UpgradeBlueskyChatSheet"),
              systemImage: didCopyLink ? "checkmark" : "doc.on.doc"
            )
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))

          Button {
            openEncryptedGroup(createdConversationId)
          } label: {
            Text(
              isGroupConversation
                ? String(localized: "Skip — Open Encrypted Group", comment: "Button skipping Bluesky post and opening the new encrypted group directly")
                : String(localized: "Skip — Open Encrypted Chat", comment: "Button skipping Bluesky post and opening the new 1:1 encrypted chat directly")
            )
          }
          .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
          .accessibilityIdentifier("upgradeBlueskyChat.skipAndOpen")
        }
      }
    }
  }

  // MARK: - Actions

  @MainActor
  private func loadSmartSplit() async {
    #if DEBUG
    if let fixtureSplit = debugFixtureSplit {
      smartSplit = fixtureSplit
      isLoadingSplit = false
      if let createdURL = debugFixtureCreatedLinkURL {
        composerText = MLSInviteLinkDefaults.defaultInviteMessage(groupTitle: groupTitle, inviteUrl: createdURL)
        phase = .confirmPostInvite(createdConversationId: "fixture-mls-convo", inviteURL: createdURL)
      }
      return
    }
    #endif

    isLoadingSplit = true
    defer { isLoadingSplit = false }
    smartSplit = await MLSGroupInviteEligibilityResolver.resolve(
      dids: initialMembers.map(\.id),
      viewerDID: appState.userDID,
      client: appState.atProtoClient
    )
  }

  @MainActor
  private func setupMLS() async {
    isSettingUpMLS = true
    errorMessage = nil
    defer { isSettingUpMLS = false }
    do {
      try await appState.optInToMLSChat(using: webAuthenticationSession)
    } catch {
      logger.error("Failed to opt in to MLS chat: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "set up encrypted chat", comment: "Action phrase when opting in to encrypted chat fails")
      )
    }
  }

  @MainActor
  private func createEncryptedGroup() async {
    guard !isCreating else { return }
    isCreating = true
    defer { isCreating = false }
    let accountDID = appState.userDID
    errorMessage = nil
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
      errorMessage = appState.spacesEligibility.flatMap { $0.eligible ? nil : $0.userMessage }
        ?? String(localized: "Encrypted chat isn’t ready on this device yet.", comment: "Error when coordinator unavailable in UpgradeBlueskyChatSheet")
      return
    }

    guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }

    let plan = MLSBlueskyUpgradePlanner.makePlan(
      sourceConvoId: conversationId,
      isSourceGroup: isGroupConversation,
      sourceGroupName: groupTitle,
      members: initialMembers,
      viewerDID: accountDID,
      smartSplit: smartSplit
    )

    guard plan.totalEligibleCount > 0 else {
      errorMessage = isGroupConversation
        ? String(
            localized: "None of the members in this chat can be invited to an encrypted group right now.",
            comment: "Error when all members of a Bluesky group chat are excluded from encrypted upgrade"
          )
        : String(
            localized: "This person can’t be invited to an encrypted chat right now.",
            comment: "Error when a 1:1 Bluesky DM peer is excluded from encrypted upgrade"
          )
      return
    }

    let newConversationId = UUID().uuidString.lowercased()
    do {
      let created = try await coordinator.createGroup(
        conversationId: newConversationId,
        sequencerDid: appState.defaultMLSSequencerDID,
        memberDids: plan.directNativeDIDs,
        title: plan.defaultTitle,
        description: nil
      )

      guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }

      if plan.needsScopedInviteLink, let allowedDids = plan.sortedScopedAllowedDIDs {
        let link = try? await coordinator.createInviteLink(
          CreateInviteLinkInput(
            conversationId: created.conversationId,
            mode: .open,
            allowedDids: allowedDids,
            maxUses: plan.scopedLinkMaxUses,
            expiresAt: MLSInviteLinkDefaults.defaultScopedLinkExpiry(),
            replaceInviteLinkId: nil,
            previewTitle: plan.defaultTitle,
            previewDescription: nil,
            inviterHandle: appState.currentUserProfile?.handle.description
          )
        )
        await appState.reloadMLSConversations()
        guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
        if let inviteURL = link?.inviteUrl {
          composerText = MLSInviteLinkDefaults.defaultInviteMessage(
            groupTitle: plan.defaultTitle,
            inviteUrl: inviteURL
          )
          phase = .confirmPostInvite(createdConversationId: created.conversationId, inviteURL: inviteURL)
          return
        }
        appState.toastManager.show(ToastItem(message: MLSInviteLinkDefaults.linkUnavailableAfterCreation))
        openEncryptedGroup(created.conversationId)
        return
      }

      await appState.reloadMLSConversations()
      guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
      openEncryptedGroup(created.conversationId)
    } catch {
      logger.error("Failed to upgrade Bluesky chat to encrypted group: \(error.localizedDescription, privacy: .public)")
      errorMessage = ChatFailureMessage.text(for: error, context: .createEncryptedGroup)
    }
  }

  @MainActor
  private func postInviteAndOpen(createdConversationId: String) async {
    let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isPostingToBluesky, !trimmed.isEmpty else { return }
    isPostingToBluesky = true
    errorMessage = nil
    defer { isPostingToBluesky = false }

    let sent = await appState.chatManager.sendInviteLinkMessage(
      convoId: conversationId,
      text: trimmed
    )
    if sent {
      openEncryptedGroup(createdConversationId)
    } else {
      errorMessage = appState.chatManager.errorState.flatMap { UserFacingError.message(for: $0) }
        ?? (
          isGroupConversation
            ? String(localized: "Couldn’t post the invite in Bluesky Chat. You can copy the link or open the encrypted group directly.", comment: "Error when posting group upgrade invite to Bluesky chat fails")
            : String(localized: "Couldn’t post the invite in Bluesky Chat. You can copy the link or open the encrypted chat directly.", comment: "Error when posting 1:1 upgrade invite to Bluesky chat fails")
        )
    }
  }

  @MainActor
  private func openEncryptedGroup(_ createdConversationId: String) {
    dismiss()
    if let onOpenEncryptedGroup {
      onOpenEncryptedGroup(createdConversationId)
      return
    }
    #if os(iOS)
    let navigation = sceneContext.navigationManager
    navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
    navigation.tabSelection?(AppNavigationManager.chatTabIndex)
    #endif
    sceneContext.navigationManager.targetMLSConversationId = createdConversationId
  }
}

private struct UpgradeInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
