import CatbirdMLSCore
import OSLog
import SwiftUI

/// Presents a decrypted encrypted-group invite link preview and walks the user through
/// joining (including inline encrypted-chat setup, Spaces eligibility gating, and `D-2`
/// `pending_approval` device unlock without losing the invite context — `Spec §6.4`).
struct MLSEncryptedGroupInviteSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let rawUrlOrFragment: String
  var preloadedPreview: InviteLinkPreviewInfo?

  #if DEBUG
  /// Optional deterministic preview state used by `-CatbirdCatalog` visual QA.
  enum DebugFixtureState {
    case preview(InviteLinkPreviewInfo, mlsEnabled: Bool, isPendingApproval: Bool, existingRequest: OwnJoinRequestInfo?, alreadyMember: Bool)
    case inactive(reason: String?)
  }
  var debugFixture: DebugFixtureState?
  #endif

  @State private var isLoading = true
  @State private var preview: InviteLinkPreviewInfo?
  @State private var loadError: String?
  @State private var isInvalidLink = false

  @State private var isSettingUpMLS = false
  @State private var showingSpacesGate = false
  @State private var isDevicePendingApproval = false
  @State private var deviceApprovalModel = DeviceApprovalModel()
  @State private var autoRedeemAfterUnlock = false

  @State private var existingMemberConversationId: String?
  @State private var pendingOwnRequest: OwnJoinRequestInfo?
  @State private var isRedeeming = false
  @State private var isWithdrawing = false
  @State private var actionError: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSEncryptedGroupInviteSheet")

  init(rawFragment: String, preloadedPreview: InviteLinkPreviewInfo? = nil) {
    self.rawUrlOrFragment = ExternalURLIntent.canonicalEncryptedGroupJoinURL(rawFragment: rawFragment)
    self.preloadedPreview = preloadedPreview
  }

  init(rawUrlOrFragment: String, preloadedPreview: InviteLinkPreviewInfo? = nil) {
    self.rawUrlOrFragment = rawUrlOrFragment
    self.preloadedPreview = preloadedPreview
  }

  #if DEBUG
  init(debugFixture: DebugFixtureState) {
    self.rawUrlOrFragment = "https://catbird.blue/join#fixture"
    self.preloadedPreview = nil
    self.debugFixture = debugFixture
  }
  #endif

  private var mlsEnabled: Bool {
    #if DEBUG
    if case .preview(_, let enabled, _, _, _) = debugFixture {
      return enabled
    }
    #endif
    return appState.isMLSRuntimeAllowed
  }

  private var effectiveSpacesIneligible: SpacesEligibilityStatus? {
    #if DEBUG
    if debugFixture != nil { return nil }
    #endif
    if let eligibility = appState.spacesEligibility, !eligibility.eligible {
      return eligibility
    }
    return nil
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.lg) {
          contentBody
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(Text("Encrypted Group Invite", comment: "Navigation bar title for encrypted group invite sheet"))
      .modifier(InlineTitleDisplayModeModifier())
      .catbirdSheetToolbar(cancelTitle: "Close", onCancel: { dismiss() })
    }
    .catbirdSheetChrome(detents: [.medium, .large])
    .modifier(DeviceApprovalTracking(model: deviceApprovalModel))
    .task {
      await loadInitialState()
    }
    .onChange(of: deviceApprovalModel.state?.isPending) { oldPending, newPending in
      if oldPending == true, newPending == false, isDevicePendingApproval {
        isDevicePendingApproval = false
        if autoRedeemAfterUnlock {
          autoRedeemAfterUnlock = false
          Task { @MainActor in
            await redeemInvite()
          }
        }
      }
    }
  }

  // MARK: - Content Body

  @ViewBuilder
  private var contentBody: some View {
    if isLoading {
      VStack(spacing: Space.md) {
        BirdSpinner(size: ControlHeight.lg)
        Text("Loading encrypted group invite…", comment: "Loading indicator while decrypting an encrypted group invite preview")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.x4l)
    } else if isInvalidLink {
      unavailableCard(
        systemImage: "link.badge.plus",
        title: String(localized: "Invalid Invite Link", comment: "Error title for a malformed encrypted group invite link"),
        message: String(localized: "This invite link isn’t valid or was copied incompletely. Ask a group admin for a new link.", comment: "Explanation for a malformed encrypted group invite link")
      )
    } else if let preview, !preview.active {
      unavailableCard(
        systemImage: "slash.circle",
        title: MLSInviteLinkErrorMapper.inactiveTitle(for: preview.inactiveReason),
        message: MLSInviteLinkErrorMapper.inactiveMessage(for: preview.inactiveReason)
      )
    } else if let preview {
      previewHeaderCard(preview)

      if showingSpacesGate, let eligibility = effectiveSpacesIneligible {
        MLSSpacesRequiredGateView(
          eligibility: eligibility,
          onReauthorizeScopes: { present in
            await appState.reauthorizeSpacesForMLS(present: present)
          },
          onRefreshCheck: {
            try? await appState.initializeMLS()
            if appState.spacesEligibility?.eligible == true {
              showingSpacesGate = false
              await continueAfterMLSSetup()
            }
          }
        )
        .catbirdCard(.panel)
      } else if isDevicePendingApproval {
        pendingDeviceUnlockSection(preview: preview)
      } else if let convoId = existingMemberConversationId {
        alreadyMemberSection(conversationId: convoId)
      } else if let ownRequest = pendingOwnRequest {
        pendingJoinRequestSection(request: ownRequest, preview: preview)
      } else {
        joinActionSection(preview: preview)
      }
    } else if let loadError {
      VStack(spacing: Space.lg) {
        CatbirdNotice(
          tone: .danger,
          title: Text("Couldn’t Load Invite", comment: "Error title when fetching an encrypted group invite preview fails"),
          message: Text(loadError)
        )
        Button {
          Task { await loadInitialState(forceRefresh: true) }
        } label: {
          Text("Try Again", comment: "Retry button when loading an encrypted group invite fails")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      }
    }
  }

  // MARK: - Preview Header Card

  private func previewHeaderCard(_ preview: InviteLinkPreviewInfo) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.md) {
        ZStack {
          Circle()
            .fill(theme.surface(.card))
            .frame(width: AvatarSize.lg, height: AvatarSize.lg)
            .overlay {
              Circle()
                .strokeBorder(theme.border(.subtle), lineWidth: 1)
            }
          Image(systemName: "lock.shield.fill")
            .catbirdSymbol(.toolbar, weight: .semibold)
            .foregroundStyle(theme.semantic(.encryptionShield))
            .accessibilityHidden(true)
        }

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(preview.title?.isEmpty == false ? (preview.title ?? "") : String(localized: "Encrypted Group", comment: "Fallback group title on invite sheet"))
            .appFont(AppTextRole.title3.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)

          if let inviterHandle = preview.inviterHandle, !inviterHandle.isEmpty {
            Text(
              "Invited by @\(inviterHandle)",
              comment: "Attribution line showing who created the invite link (%@ = handle without @)"
            )
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
          }
        }

        Spacer(minLength: 0)
      }

      if let description = preview.description, !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }

      CatbirdHairline()

      HStack(spacing: Space.sm) {
        if let memberCount = preview.memberCount {
          CatbirdBadge(
            Text(
              "\(memberCount) \(memberCount == 1 ? "member" : "members")",
              comment: "Member count badge on encrypted group invite sheet"
            ),
            systemImage: "person.2.fill",
            tone: .neutral
          )
        }

        if preview.mode == .approvalRequired {
          CatbirdBadge(
            "Requires admin approval",
            systemImage: "person.badge.shield.checkmark",
            tone: .warning
          )
        } else {
          CatbirdBadge(
            "Open invite",
            systemImage: "lock.open.fill",
            tone: .success
          )
        }

        if preview.restrictedByAllowlist {
          CatbirdBadge("Invite-only", systemImage: "checkmark.seal", tone: .accent)
        }
      }

      if let expiresAt = preview.expiresAt, let formatted = formatExpiry(expiresAt) {
        Text(
          "Link expires \(formatted)",
          comment: "Expiry footnote on encrypted group invite sheet (%@ = formatted date)"
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.tertiary))
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel)
    .accessibilityIdentifier("mlsInviteSheet.previewCard")
  }

  // MARK: - Action Sections

  @ViewBuilder
  private func joinActionSection(preview: InviteLinkPreviewInfo) -> some View {
    VStack(spacing: Space.md) {
      if let actionError {
        CatbirdNotice(tone: .danger, message: Text(actionError))
      }

      if !mlsEnabled {
        CatbirdNotice(
          tone: .info,
          title: Text("End-to-End Encrypted Chat", comment: "Notice title when encrypted chat is off during invite redemption"),
          message: Text("Turn on encrypted chat for this account to join this group. Your messages stay private between group members.", comment: "Notice body explaining inline encrypted chat opt-in")
        )

        Button {
          Task { await setupMLSAndJoin() }
        } label: {
          Text("Set Up Encrypted Chat & Join", comment: "Primary CTA to enable encrypted chat and join the invited group")
        }
        .buttonStyle(.catbird(.brand, size: .lg, fullWidth: true, isLoading: isSettingUpMLS))
        .disabled(isSettingUpMLS)
        .accessibilityIdentifier("mlsInviteSheet.setupAndJoin")
      } else {
        let ctaTitle: LocalizedStringKey = preview.mode == .approvalRequired
          ? "Request to Join"
          : "Join Group"

        Button {
          Task { await redeemInvite() }
        } label: {
          Text(ctaTitle)
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isRedeeming))
        .disabled(isRedeeming)
        .accessibilityIdentifier("mlsInviteSheet.joinButton")

        Text(
          preview.mode == .approvalRequired
            ? "An admin will review your request and add your device to the encrypted group."
            : "Another member’s device will finish setting up encryption as soon as you join.",
          comment: "Footnote explaining how joining an encrypted group completes"
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
      }
    }
  }

  @ViewBuilder
  private func pendingDeviceUnlockSection(preview: InviteLinkPreviewInfo) -> some View {
    VStack(spacing: Space.md) {
      CatbirdNotice(
        tone: .warning,
        title: Text("Approve This Device to Join", comment: "Notice title when a pending_approval sibling device opens an invite link"),
        message: Text(
          "Once you approve this device or restore your encrypted chat backup, Catbird will automatically join \(preview.title ?? "this group").",
          comment: "Notice explaining invite context is preserved across device approval (%@ = group title)"
        )
      )

      if deviceApprovalModel.copy != nil {
        DeviceApprovalCard(model: deviceApprovalModel)
      } else {
        VStack(spacing: Space.sm) {
          Button {
            deviceApprovalModel.presentedSheet = .restore
          } label: {
            Text("Restore Backup or Approve Device", comment: "Fallback button to open device restore/approval flow")
          }
          .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

          Button {
            Task { await recheckDeviceApproval() }
          } label: {
            Text("Check Approval Status", comment: "Button to recheck whether device approval completed")
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        }
      }
    }
    .accessibilityIdentifier("mlsInviteSheet.pendingDeviceUnlock")
  }

  private func alreadyMemberSection(conversationId: String) -> some View {
    VStack(spacing: Space.md) {
      CatbirdNotice(
        tone: .success,
        title: Text("You’re Already in This Group", comment: "Status banner when viewer is already an active participant"),
        message: Text("Open the conversation to view messages.", comment: "Subtext when already a member of the invited encrypted group")
      )

      Button {
        navigateToConversation(conversationId)
      } label: {
        Text("Open Encrypted Group", comment: "Primary button opening an encrypted group the viewer already belongs to")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .accessibilityIdentifier("mlsInviteSheet.openExistingGroup")
    }
  }

  private func pendingJoinRequestSection(
    request: OwnJoinRequestInfo,
    preview: InviteLinkPreviewInfo
  ) -> some View {
    VStack(spacing: Space.md) {
      CatbirdNotice(
        tone: .info,
        title: Text("Request Sent", comment: "Heading when a join request for an approval-required encrypted group is pending"),
        message: Text(
          "An admin will review your request to join \(preview.title ?? "this group"). You’ll be added automatically once approved.",
          comment: "Explanation for pending encrypted group join request (%@ = group title)"
        )
      )

      if let actionError {
        CatbirdNotice(tone: .danger, message: Text(actionError))
      }

      Button {
        dismiss()
      } label: {
        Text("Done", comment: "Done button dismissing the invite sheet after submitting a join request")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

      Button {
        Task { await withdrawRequest(request) }
      } label: {
        Text("Cancel Request", comment: "Button withdrawing a pending encrypted group join request")
      }
      .buttonStyle(.catbird(.destructive, size: .md, fullWidth: true, isLoading: isWithdrawing))
      .disabled(isWithdrawing)
      .accessibilityIdentifier("mlsInviteSheet.cancelRequest")
    }
    .accessibilityIdentifier("mlsInviteSheet.pendingRequest")
  }

  private func unavailableCard(systemImage: String, title: String, message: String) -> some View {
    VStack(spacing: Space.md) {
      Image(systemName: systemImage)
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)

      Text(title)
        .appFont(AppTextRole.title3.weight(.semibold))
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.center)

      Text(message)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)

      Button {
        dismiss()
      } label: {
        Text("Close", comment: "Close button on unavailable invite card")
      }
      .buttonStyle(.catbird(.tonal, size: .md))
      .padding(.top, Space.sm)
    }
    .padding(Space.xl)
    .frame(maxWidth: .infinity)
    .catbirdCard(.panel)
    .accessibilityIdentifier("mlsInviteSheet.unavailable")
  }

  // MARK: - Actions & State Loading

  @MainActor
  private func loadInitialState(forceRefresh: Bool = false) async {
    #if DEBUG
    if let fixture = debugFixture {
      isLoading = false
      switch fixture {
      case .preview(let info, _, let pendingApproval, let ownReq, let alreadyMember):
        preview = info
        isDevicePendingApproval = pendingApproval
        pendingOwnRequest = ownReq
        existingMemberConversationId = alreadyMember ? (info.conversationId ?? "fixture-convo") : nil
      case .inactive(let reason):
        preview = InviteLinkPreviewInfo(
          inviteLinkId: "11111111-2222-4333-8444-555555555555",
          sequencerDid: "did:web:chat.catbird.blue",
          active: false,
          inactiveReason: reason,
          mode: nil,
          conversationId: nil,
          title: nil,
          description: nil,
          inviterHandle: nil,
          memberCount: nil,
          expiresAt: nil,
          restrictedByAllowlist: false
        )
      }
      return
    }
    #endif

    isLoading = true
    loadError = nil
    isInvalidLink = false
    actionError = nil
    defer { isLoading = false }

    do {
      _ = try MLSClientCoordinator.parseInviteLinkUrl(rawUrlOrFragment)
    } catch {
      isInvalidLink = true
      return
    }

    let coordinator: MLSClientCoordinator? = appState.isMLSRuntimeAllowed
      ? await appState.getOrOpenMLSCoordinator()
      : nil

    do {
      let resolvedPreview: InviteLinkPreviewInfo
      if !forceRefresh, let preloadedPreview {
        resolvedPreview = preloadedPreview
      } else {
        resolvedPreview = try await MLSInviteLinkPreviewCache.shared.preview(
          for: rawUrlOrFragment,
          coordinator: coordinator,
          forceRefresh: forceRefresh
        )
      }
      preview = resolvedPreview
      guard resolvedPreview.active else { return }

      if let coordinator {
        await refreshCoordinatorMembershipAndApproval(coordinator: coordinator, preview: resolvedPreview)
      }
    } catch {
      logger.error("Failed to load encrypted invite preview: \(error.localizedDescription, privacy: .public)")
      loadError = MLSInviteLinkErrorMapper.redeemErrorMessage(for: error)
    }
  }

  @MainActor
  private func refreshCoordinatorMembershipAndApproval(
    coordinator: MLSClientCoordinator,
    preview: InviteLinkPreviewInfo
  ) async {
    if let convoId = preview.conversationId {
      if appState.mlsConversations.contains(where: { $0.id == convoId }) {
        existingMemberConversationId = convoId
        return
      }
      if let rows = try? await coordinator.listConversations(limit: 200),
         rows.contains(where: { $0.conversationId == convoId }) {
        existingMemberConversationId = convoId
        return
      }
    }

    if let ownRequests = try? await coordinator.listOwnJoinRequests(includeResolved: false),
       let matching = ownRequests.first(where: {
         $0.inviteLinkId == preview.inviteLinkId && $0.status == "pending"
       }) {
      pendingOwnRequest = matching
      return
    }

    if (try? await coordinator.isDevicePendingApproval()) == true {
      isDevicePendingApproval = true
      autoRedeemAfterUnlock = true
      await deviceApprovalModel.refresh(appState: appState)
    }
  }

  @MainActor
  private func setupMLSAndJoin() async {
    isSettingUpMLS = true
    actionError = nil
    defer { isSettingUpMLS = false }

    do {
      try await appState.optInToMLSChat()
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        showingSpacesGate = true
        return
      }
      await continueAfterMLSSetup()
    } catch {
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        showingSpacesGate = true
        return
      }
      actionError = MLSInviteLinkErrorMapper.redeemErrorMessage(for: error)
    }
  }

  @MainActor
  private func continueAfterMLSSetup() async {
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        showingSpacesGate = true
      } else {
        actionError = String(
          localized: "Encrypted chat is still getting ready. Try again in a moment.",
          comment: "Message when MLS coordinator is not yet ready after opt-in"
        )
      }
      return
    }

    if (try? await coordinator.isDevicePendingApproval()) == true {
      isDevicePendingApproval = true
      autoRedeemAfterUnlock = true
      await deviceApprovalModel.refresh(appState: appState)
      return
    }

    await redeemInvite()
  }

  @MainActor
  private func recheckDeviceApproval() async {
    await deviceApprovalModel.refresh(appState: appState)
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else { return }
    let stillPending = (try? await coordinator.isDevicePendingApproval()) ?? true
    isDevicePendingApproval = stillPending
    if !stillPending {
      autoRedeemAfterUnlock = false
      await redeemInvite()
    }
  }

  @MainActor
  private func redeemInvite() async {
    guard !isRedeeming else { return }
    isRedeeming = true
    actionError = nil
    defer { isRedeeming = false }

    guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        showingSpacesGate = true
      } else {
        actionError = String(
          localized: "Encrypted chat isn’t ready on this device yet.",
          comment: "Fallback error when coordinator is unavailable during invite redemption"
        )
      }
      return
    }

    if (try? await coordinator.isDevicePendingApproval()) == true {
      isDevicePendingApproval = true
      autoRedeemAfterUnlock = true
      await deviceApprovalModel.refresh(appState: appState)
      return
    }

    do {
      let result = try await coordinator.redeemInviteLink(rawUrlOrFragment)
      await MLSInviteLinkPreviewCache.shared.invalidate(rawUrlOrFragment: rawUrlOrFragment)

      switch result.outcome {
      case .joinedAwaitingLeaf:
        MLSAwaitingWelcomeBannerStore.shared.markAwaitingWelcome(
          conversationId: result.conversationId,
          title: preview?.title
        )
        await appState.reloadMLSConversations()
        navigateToConversation(result.conversationId)

      case .alreadyParticipant:
        MLSAwaitingWelcomeBannerStore.shared.clear(conversationId: result.conversationId)
        await appState.reloadMLSConversations()
        navigateToConversation(result.conversationId)

      case .joinRequested:
        if let req = result.joinRequest {
          pendingOwnRequest = OwnJoinRequestInfo(
            joinRequestId: req.joinRequestId,
            conversationId: req.conversationId,
            sequencerDid: result.sequencerDid,
            inviteLinkId: req.inviteLinkId,
            status: req.status,
            requestedAt: req.requestedAt,
            resolvedAt: req.resolvedAt
          )
        } else if let ownRequests = try? await coordinator.listOwnJoinRequests(includeResolved: false),
                  let matching = ownRequests.first(where: { $0.inviteLinkId == result.inviteLinkId }) {
          pendingOwnRequest = matching
        }
      }
    } catch {
      logger.error("Failed to redeem invite link: \(error.localizedDescription, privacy: .public)")
      if MLSInviteLinkErrorMapper.isPendingDeviceApproval(error) {
        isDevicePendingApproval = true
        autoRedeemAfterUnlock = true
        await deviceApprovalModel.refresh(appState: appState)
        return
      }
      actionError = MLSInviteLinkErrorMapper.redeemErrorMessage(for: error)
    }
  }

  @MainActor
  private func withdrawRequest(_ request: OwnJoinRequestInfo) async {
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else { return }
    isWithdrawing = true
    actionError = nil
    defer { isWithdrawing = false }

    do {
      _ = try await coordinator.withdrawJoinRequest(
        conversationId: request.conversationId,
        sequencerDid: request.sequencerDid,
        joinRequestId: request.joinRequestId
      )
      await MLSInviteLinkPreviewCache.shared.invalidate(rawUrlOrFragment: rawUrlOrFragment)
      pendingOwnRequest = nil
    } catch {
      actionError = MLSInviteLinkErrorMapper.redeemErrorMessage(for: error)
    }
  }

  @MainActor
  private func navigateToConversation(_ conversationId: String) {
    dismiss()
    #if os(iOS)
    let navigation = sceneContext.navigationManager
    navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
    navigation.tabSelection?(AppNavigationManager.chatTabIndex)
    #endif
    sceneContext.navigationManager.targetMLSConversationId = conversationId
  }

  private func formatExpiry(_ isoString: String) -> String? {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = parser.date(from: isoString) ?? ISO8601DateFormatter().date(from: isoString)
    guard let date else { return nil }
    return date.formatted(date: .abbreviated, time: .shortened)
  }
}

private struct InlineTitleDisplayModeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
