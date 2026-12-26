import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

// MARK: - Awaiting-Welcome Store (`Spec §7.4`)

/// Tracks conversations a user just joined via open invite link (`joinedAwaitingLeaf`)
/// until another member's device delivers their MLS Welcome and a local group row appears.
@MainActor
@Observable
final class MLSAwaitingWelcomeBannerStore {
  static let shared = MLSAwaitingWelcomeBannerStore()

  private var titlesByConversationId: [String: String] = [:]

  func markAwaitingWelcome(conversationId: String, title: String?) {
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    titlesByConversationId[conversationId] = (trimmed?.isEmpty == false)
      ? (trimmed ?? "")
      : String(localized: "this group", comment: "Fallback group name in waiting-for-Welcome banner")
  }

  func awaitingTitle(for conversationId: String) -> String? {
    titlesByConversationId[conversationId]
  }

  func isAwaitingWelcome(_ conversationId: String) -> Bool {
    titlesByConversationId[conversationId] != nil
  }

  func clear(conversationId: String) {
    titlesByConversationId.removeValue(forKey: conversationId)
  }
}

// MARK: - Link Option Presets (`Spec §7.4`)

enum MLSInviteExpiryPreset: String, CaseIterable, Identifiable, Sendable {
  case never
  case hours24
  case days7
  case days30

  var id: String { rawValue }

  var label: String {
    switch self {
    case .never: String(localized: "Never", comment: "No expiry preset for invite link")
    case .hours24: String(localized: "24 Hours", comment: "24-hour expiry preset for invite link")
    case .days7: String(localized: "7 Days", comment: "7-day expiry preset for invite link")
    case .days30: String(localized: "30 Days", comment: "30-day expiry preset for invite link")
    }
  }

  func iso8601Value(from now: Date = Date()) -> String? {
    switch self {
    case .never: nil
    case .hours24: MLSInviteLinkDefaults.iso8601Expiry(adding: 24 * 60 * 60, from: now)
    case .days7: MLSInviteLinkDefaults.iso8601Expiry(adding: 7 * 24 * 60 * 60, from: now)
    case .days30: MLSInviteLinkDefaults.iso8601Expiry(adding: 30 * 24 * 60 * 60, from: now)
    }
  }
}

enum MLSInviteMaxUsesPreset: String, CaseIterable, Identifiable, Sendable {
  case unlimited
  case five
  case ten
  case twentyFive
  case custom

  var id: String { rawValue }

  var label: String {
    switch self {
    case .unlimited: String(localized: "Unlimited", comment: "Unlimited uses preset for invite link")
    case .five: "5"
    case .ten: "10"
    case .twentyFive: "25"
    case .custom: String(localized: "Custom", comment: "Custom max-uses preset for invite link")
    }
  }

  func resolvedMaxUses(customInput: String) -> UInt32? {
    switch self {
    case .unlimited: return nil
    case .five: return 5
    case .ten: return 10
    case .twentyFive: return 25
    case .custom:
      guard let parsed = UInt32(customInput.trimmingCharacters(in: .whitespacesAndNewlines)),
            (1 ... 100).contains(parsed) else {
        return nil
      }
      return parsed
    }
  }
}

// MARK: - Group Settings: Invite Links & Join Requests (`Spec §7.4`)

/// Admin Invite Link management + Scoped Invites + Join Requests sections rendered inside
/// `MLSConversationDetailView`'s Group Settings sheet.
struct MLSGroupInviteSettingsSection: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let conversationId: String
  let groupTitle: String
  let groupDescription: String
  @Binding var inviteLinks: [InviteLinkInfo]
  @Binding var joinRequests: [JoinRequestInfo]
  let isAdmin: Bool
  var onRefresh: () async -> Void

  @State private var isMutating = false
  @State private var errorMessage: String?
  @State private var didCopyURL = false
  @State private var copiedScopedLinkID: String?
  @State private var copyFeedbackResetTask: Task<Void, Never>?
  @State private var dmShareLink: MLSInviteRoutingLink?
  @State private var showingQRCode = false
  @State private var showingResetConfirmation = false
  @State private var showingModeRotationConfirmation = false
  @State private var pendingModeChange: InviteLinkModeDto?
  @State private var showingOptions = false
  @State private var expiryPreset: MLSInviteExpiryPreset?
  @State private var maxUsesPreset: MLSInviteMaxUsesPreset?
  @State private var customMaxUsesText = "15"

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSGroupInviteSettings")

  private var activeLinks: [InviteLinkInfo] {
    inviteLinks.filter { $0.status == "active" && $0.revokedAt == nil }
  }

  private var generalLink: InviteLinkInfo? {
    activeLinks.first { ($0.allowedDids ?? []).isEmpty }
  }

  private var scopedLinks: [InviteLinkInfo] {
    activeLinks.filter { !($0.allowedDids ?? []).isEmpty }
  }

  private var pendingJoinRequests: [JoinRequestInfo] {
    joinRequests.filter { $0.status == "pending" }
  }

  private var resolvedTitle: String {
    let trimmed = groupTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty
      ? String(localized: "Encrypted Group", comment: "Fallback title when creating invite link from Group Settings")
      : trimmed
  }

  var body: some View {
    if isAdmin {
      inviteLinkSection
      if !scopedLinks.isEmpty {
        scopedInvitesSection
      }
      joinRequestsSection
    }
  }

  // MARK: - Invite Link Section

  private var inviteLinkSection: some View {
    Section {
      Toggle(isOn: Binding(
        get: { generalLink != nil },
        set: { enabled in
          Task {
            if enabled {
              await createGeneralLink(mode: .open, replaceId: nil)
            } else if let current = generalLink {
              await revokeLink(current)
            }
          }
        }
      )) {
        Label("Invite Link", systemImage: "link")
      }
      .disabled(isMutating)
      .accessibilityIdentifier("mlsGroupSettings.inviteLinkToggle")

      if let link = generalLink {
        if let inviteUrl = link.inviteUrl {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(verbatim: inviteUrl)
              .appFont(AppTextRole.caption.monospaced())
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(2)
              .textSelection(.enabled)

            HStack(spacing: Space.xs) {
              CatbirdBadge(
                link.mode == .approvalRequired ? "Approval required" : "Open invite",
                systemImage: link.mode == .approvalRequired ? "person.badge.shield.checkmark" : "lock.open.fill",
                tone: link.mode == .approvalRequired ? .warning : .success
              )
              if let maxUses = link.maxUses {
                CatbirdBadge(
                  Text("\(link.useCount)/\(maxUses) used", comment: "Invite link use count badge"),
                  tone: .neutral
                )
              }
            }

            if let expiresAt = link.expiresAt, let formatted = MLSInviteLinkDefaults.formattedExpiry(expiresAt) {
              Text("Link expires \(formatted)", comment: "Expiration of the current group invite link")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
            }
          }
          .padding(.vertical, Space.xs)

          Button {
            copyLinkURL(inviteUrl)
          } label: {
            Label(
              didCopyURL
                ? String(localized: "Copied Invite Link", comment: "Confirmation after copying group invite link")
                : String(localized: "Copy Invite Link", comment: "Action to copy active group invite link"),
              systemImage: didCopyURL ? "checkmark" : "doc.on.doc"
            )
          }
          .accessibilityIdentifier("mlsGroupSettings.copyLink")

          if let routingLink = MLSInviteRoutingLink(link) {
            Button {
              dmShareLink = routingLink
            } label: {
              Label("Send via Bluesky DM", systemImage: "paperplane.fill")
            }
            .accessibilityIdentifier("mlsGroupSettings.sendViaBlueskyDM")
          }

          if let shareURL = URL(string: inviteUrl) {
            Button {
              PlatformApplication.presentSharing(items: [shareURL], from: nil)
            } label: {
              Label("Share Invite Link", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("mlsGroupSettings.shareLink")
          }

          Button {
            showingQRCode = true
          } label: {
            Label("Show QR Code", systemImage: "qrcode")
          }
          .accessibilityIdentifier("mlsGroupSettings.showQR")
          .sheet(isPresented: $showingQRCode) {
            MLSInviteQRCodeSheet(
              groupTitle: resolvedTitle,
              inviteURLString: inviteUrl,
              mode: link.mode
            )
          }
        } else {
          VStack(alignment: .leading, spacing: Space.sm) {
            Text("Created by another admin. Only the admin who created this link has its shareable URL.", comment: "Explanation when another admin owns the invite link secret")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))

            Button("Replace with My Link") {
              Task { await rotateGeneralLink(link) }
            }
            .buttonStyle(.catbird(.tonal, size: .sm))
            .disabled(isMutating)
          }
          .padding(.vertical, Space.xs)
        }

        Toggle(isOn: Binding(
          get: { link.mode == .approvalRequired },
          set: { requireApproval in
            let nextMode: InviteLinkModeDto = requireApproval ? .approvalRequired : .open
            if nextMode != link.mode {
              pendingModeChange = nextMode
              showingModeRotationConfirmation = true
            }
          }
        )) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text("Require Admin Approval")
            Text("Changing this rotates the link immediately so older copies stop working.", comment: "Explanation under Require Admin Approval toggle")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(theme.text(.secondary))
          }
        }
        .disabled(isMutating)
        .accessibilityIdentifier("mlsGroupSettings.requireApprovalToggle")

        DisclosureGroup("Link Options", isExpanded: $showingOptions) {
          Picker("Expires", selection: $expiryPreset) {
            Text("Keep Current Expiry").tag(nil as MLSInviteExpiryPreset?)
            ForEach(MLSInviteExpiryPreset.allCases) { preset in
              Text(preset.label).tag(Optional(preset))
            }
          }

          Picker("Max Uses", selection: $maxUsesPreset) {
            Text("Keep Current Limit").tag(nil as MLSInviteMaxUsesPreset?)
            ForEach(MLSInviteMaxUsesPreset.allCases) { preset in
              Text(preset.label).tag(Optional(preset))
            }
          }

          if maxUsesPreset == .custom {
            TextField("Max uses (1–100)", text: $customMaxUsesText)
              .modifier(NumericKeyboardModifier())
          }

          Button {
            Task { await applyLinkOptions(to: link) }
          } label: {
            Text("Apply Options & Rotate Link", comment: "Button applying expiry/maxUses options via atomic link rotation")
          }
          .buttonStyle(.catbird(.tonal, size: .sm, fullWidth: true, isLoading: isMutating))
          .disabled(isMutating || (maxUsesPreset == .custom && maxUsesPreset?.resolvedMaxUses(customInput: customMaxUsesText) == nil))
          .padding(.vertical, Space.xs)
        }

        Button(role: .destructive) {
          showingResetConfirmation = true
        } label: {
          Label("Reset Link", systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(isMutating)
        .accessibilityIdentifier("mlsGroupSettings.resetLink")
      }

      if let errorMessage {
        CatbirdNotice(tone: .danger, message: Text(errorMessage))
      }
    } header: {
      Text("Invite Link")
    } footer: {
      Text("Anyone with an active open link can join this encrypted group. Invite secrets stay end-to-end encrypted and never leave your devices.")
    }
    .onChange(of: generalLink?.inviteLinkId) { _, _ in
      expiryPreset = nil
      maxUsesPreset = nil
    }
    .sheet(item: $dmShareLink) { routingLink in
      MLSSoloSendViaBlueskySheet(
        groupTitle: resolvedTitle,
        inviteLink: routingLink
      )
      .applyAppStateEnvironment(appState)
    }
    .onDisappear {
      copyFeedbackResetTask?.cancel()
      copyFeedbackResetTask = nil
    }
    .confirmationDialog(
      "Reset Invite Link?",
      isPresented: $showingResetConfirmation,
      titleVisibility: .visible
    ) {
      Button("Reset Link", role: .destructive) {
        if let current = generalLink {
          Task { await rotateGeneralLink(current) }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The previous link will stop working immediately and any pending requests from it will be cancelled.")
    }
    .confirmationDialog(
      pendingModeChange == .approvalRequired ? "Require Admin Approval?" : "Allow Open Joining?",
      isPresented: $showingModeRotationConfirmation,
      titleVisibility: .visible
    ) {
      Button("Rotate Link & Apply") {
        if let current = generalLink, let nextMode = pendingModeChange {
          Task { await rotateGeneralLink(current, mode: nextMode) }
        }
        pendingModeChange = nil
      }
      Button("Cancel", role: .cancel) {
        pendingModeChange = nil
      }
    } message: {
      Text("Switching approval mode atomically replaces the current link with a new one so previously shared copies cannot bypass the new rule.")
    }
  }

  // MARK: - Scoped Invites Section

  private var scopedInvitesSection: some View {
    Section {
      ForEach(scopedLinks, id: \.inviteLinkId) { link in
        let allowedCount = link.allowedDids?.count ?? 0
        let remainingText: String = {
          if let maxUses = link.maxUses {
            let remaining = max(0, Int(maxUses) - Int(link.useCount))
            return String(localized: "\(remaining) of \(maxUses) uses left", comment: "Remaining uses label on scoped invite link row")
          }
          return String(localized: "\(link.useCount) used", comment: "Use count label on scoped invite link row")
        }()

        HStack(spacing: Space.md) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(
              "Invite-only (\(allowedCount) \(allowedCount == 1 ? "person" : "people"))",
              comment: "Title for an allowedDids-scoped invite link in Group Settings"
            )
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(theme.text(.primary))

            Text(remainingText)
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
          }

          Spacer()

          if let url = link.inviteUrl {
            let isCopied = copiedScopedLinkID == link.inviteLinkId
            CatbirdIconButton(
              systemImage: isCopied ? "checkmark" : "doc.on.doc",
              label: Text(
                isCopied
                  ? String(localized: "Copied Private Invite Link", comment: "Accessibility label after copying a private invite link")
                  : String(localized: "Copy Private Invite Link", comment: "Accessibility label for copying a private invite link")
              ),
              kind: .tonal,
              size: .sm
            ) {
              copyLinkURL(url, scopedLinkID: link.inviteLinkId)
            }

            if let routingLink = MLSInviteRoutingLink(link) {
              CatbirdIconButton(
                systemImage: "paperplane.fill",
                label: Text("Send Private Invite via Bluesky DM", comment: "Accessibility label for sending a scoped invite link via Bluesky DM"),
                kind: .tonal,
                size: .sm
              ) {
                dmShareLink = routingLink
              }
            }
          }

          Button("Revoke", role: .destructive) {
            Task { await revokeLink(link) }
          }
          .buttonStyle(.catbird(.destructive, size: .sm))
          .disabled(isMutating)
        }
      }
    } header: {
      Text("Scoped Invites (\(scopedLinks.count))")
    } footer: {
      Text("Scoped links are restricted to specific Bluesky accounts and expire automatically.")
    }
  }

  // MARK: - Join Requests Section

  private var joinRequestsSection: some View {
    Section("Join Requests") {
      NavigationLink {
        MLSJoinRequestsQueueView(
          conversationId: conversationId,
          requests: $joinRequests,
          onRefresh: onRefresh
        )
      } label: {
        HStack {
          Label("Join Requests", systemImage: "person.crop.circle.badge.questionmark")
          Spacer()
          if !pendingJoinRequests.isEmpty {
            CatbirdBadge(
              Text("\(pendingJoinRequests.count)"),
              tone: .warning
            )
          }
        }
      }
      .accessibilityIdentifier("mlsGroupSettings.joinRequestsLink")
    }
  }

  // MARK: - Coordinator Mutations

  @MainActor
  private func copyLinkURL(_ url: String, scopedLinkID: String? = nil) {
    PlatformApplication.copySensitiveToClipboard(url)
    if let scopedLinkID {
      copiedScopedLinkID = scopedLinkID
    } else {
      didCopyURL = true
    }
    appState.toastManager.show(
      ToastItem(
        message: String(localized: "Invite link copied", comment: "Toast shown after copying a group invite link"),
        icon: "checkmark.circle.fill"
      )
    )
    copyFeedbackResetTask?.cancel()
    copyFeedbackResetTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      didCopyURL = false
      copiedScopedLinkID = nil
    }
  }

  @MainActor
  private func rotateGeneralLink(_ link: InviteLinkInfo, mode: InviteLinkModeDto? = nil) async {
    await createGeneralLink(
      mode: mode ?? link.mode,
      replaceId: link.inviteLinkId,
      maxUses: link.maxUses,
      expiresAt: link.expiresAt
    )
  }

  @MainActor
  private func applyLinkOptions(to link: InviteLinkInfo) async {
    let maxUses = if let maxUsesPreset {
      maxUsesPreset.resolvedMaxUses(customInput: customMaxUsesText)
    } else {
      link.maxUses
    }
    if maxUsesPreset == .custom, maxUses == nil { return }

    let expiry = if let expiryPreset {
      expiryPreset.iso8601Value()
    } else {
      link.expiresAt
    }
    await createGeneralLink(mode: link.mode, replaceId: link.inviteLinkId, maxUses: maxUses, expiresAt: expiry)
  }

  @MainActor
  private func createGeneralLink(
    mode: InviteLinkModeDto,
    replaceId: String?,
    maxUses: UInt32? = nil,
    expiresAt: String? = nil
  ) async {
    guard !isMutating, let coordinator = appState.mlsCoordinator else { return }
    isMutating = true
    errorMessage = nil
    didCopyURL = false
    defer { isMutating = false }

    do {
      let input = CreateInviteLinkInput(
        conversationId: conversationId,
        mode: mode,
        allowedDids: nil,
        maxUses: maxUses,
        expiresAt: expiresAt,
        replaceInviteLinkId: replaceId,
        previewTitle: resolvedTitle,
        previewDescription: groupDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : groupDescription,
        inviterHandle: appState.currentUserProfile?.handle.description
      )
      _ = try await coordinator.createInviteLink(input)
      await MLSInviteLinkPreviewCache.shared.invalidate(conversationId: conversationId)
      await onRefresh()
    } catch {
      logger.error("Failed to create/rotate invite link: \(error.localizedDescription, privacy: .public)")
      errorMessage = MLSInviteLinkErrorMapper.redeemErrorMessage(for: error)
    }
  }

  @MainActor
  private func revokeLink(_ link: InviteLinkInfo) async {
    guard !isMutating, let coordinator = appState.mlsCoordinator else { return }
    isMutating = true
    errorMessage = nil
    defer { isMutating = false }

    do {
      try await coordinator.revokeInviteLink(
        conversationId: conversationId,
        inviteLinkId: link.inviteLinkId
      )
      await MLSInviteLinkPreviewCache.shared.invalidate(inviteLinkId: link.inviteLinkId)
      await onRefresh()
    } catch {
      logger.error("Failed to revoke invite link: \(error.localizedDescription, privacy: .public)")
      errorMessage = MLSInviteLinkErrorMapper.redeemErrorMessage(for: error)
    }
  }
}

// MARK: - Join Requests Queue (`Spec §7.4`)

/// Admin review queue for off-coordinate `approvalRequired` join requests.
/// Approving calls `resolveJoinRequest(approve: true)` which immediately triggers `fulfill_leaf_recovery`.
struct MLSJoinRequestsQueueView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let conversationId: String
  @Binding var requests: [JoinRequestInfo]
  var onRefresh: () async -> Void

  #if DEBUG
  var fixtureProfiles: [String: MLSProfileEnricher.ProfileData]?
  #endif

  @State private var profiles: [String: MLSProfileEnricher.ProfileData] = [:]
  @State private var processingRequestIDs: Set<String> = []
  @State private var statusBanner: String?
  @State private var errorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSJoinRequestsQueue")

  private var pendingRequests: [JoinRequestInfo] {
    requests.filter { $0.status == "pending" }
  }

  var body: some View {
    SettingsList {
      if let statusBanner {
        Section {
          CatbirdNotice(tone: .success, message: Text(statusBanner))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
      }

      if let errorMessage {
        Section {
          CatbirdNotice(tone: .danger, message: Text(errorMessage))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
      }

      if pendingRequests.isEmpty {
        Section {
          VStack(spacing: Space.md) {
            Image(systemName: "person.crop.circle.badge.checkmark")
              .catbirdSymbol(.hero)
              .foregroundStyle(theme.text(.tertiary))
            Text("No Pending Join Requests", comment: "Empty state title in encrypted group Join Requests queue")
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
            Text("When someone requests to join using an approval-required invite link, they’ll appear here.", comment: "Empty state description in Join Requests queue")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.xxl)
          .listRowBackground(Color.clear)
        }
      } else {
        Section {
          ForEach(pendingRequests, id: \.joinRequestId) { request in
            joinRequestRow(request)
          }
        } header: {
          Text("Pending (\(pendingRequests.count))")
        } footer: {
          Text("Approving immediately adds their device to the encrypted group so they can read messages as soon as they reconnect.")
        }
      }
    }
    .navigationTitle(Text("Join Requests", comment: "Navigation bar title for encrypted group Join Requests queue"))
    .modifier(JoinRequestsInlineTitleModifier())
    .refreshable {
      await onRefresh()
      await hydrateProfiles()
    }
    .task {
      await hydrateProfiles()
    }
  }

  private func joinRequestRow(_ request: JoinRequestInfo) -> some View {
    let canonical = MLSProfileEnricher.canonicalDID(request.requesterDid)
    let profile = profiles[canonical]
    let isBusy = processingRequestIDs.contains(request.joinRequestId)

    return VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: profile?.avatarURL,
          displayName: profile?.displayName,
          handle: profile?.handle,
          size: AvatarSize.md,
          did: request.requesterDid
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(verbatim: profile?.displayName ?? profile.map { "@\($0.handle)" } ?? request.requesterDid)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          if let handle = profile?.handle {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }

          if let relative = relativeTimestamp(request.requestedAt) {
            Text(
              "Requested \(relative)",
              comment: "Relative timestamp on a join request row (%@ = formatted relative time)"
            )
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.tertiary))
          }
        }

        Spacer(minLength: 0)
      }

      HStack(spacing: Space.sm) {
        Button {
          Task { await resolve(request, approve: false) }
        } label: {
          Text("Reject", comment: "Button rejecting an encrypted group join request")
        }
        .buttonStyle(.catbird(.outline, size: .sm, fullWidth: true))
        .disabled(isBusy)
        .accessibilityIdentifier("mlsJoinRequest.reject.\(request.joinRequestId)")

        Button {
          Task { await resolve(request, approve: true) }
        } label: {
          Text("Approve", comment: "Button approving an encrypted group join request and immediately fulfilling MLS Welcome")
        }
        .buttonStyle(.catbird(.primary, size: .sm, fullWidth: true, isLoading: isBusy))
        .disabled(isBusy)
        .accessibilityIdentifier("mlsJoinRequest.approve.\(request.joinRequestId)")
      }
    }
    .padding(.vertical, Space.xs)
  }

  @MainActor
  private func resolve(_ request: JoinRequestInfo, approve: Bool) async {
    guard let coordinator = appState.mlsCoordinator else { return }
    processingRequestIDs.insert(request.joinRequestId)
    errorMessage = nil
    statusBanner = nil
    defer { processingRequestIDs.remove(request.joinRequestId) }

    do {
      let result = try await coordinator.resolveJoinRequest(
        conversationId: conversationId,
        joinRequestId: request.joinRequestId,
        approve: approve
      )
      requests.removeAll { $0.joinRequestId == request.joinRequestId }
      await MLSInviteLinkPreviewCache.shared.invalidate(conversationId: conversationId)
      if approve {
        statusBanner = result.fulfilledWelcome
          ? String(localized: "Approved and added to group encryption.", comment: "Confirmation after approving join request with immediate MLS Welcome fulfillment")
          : String(localized: "Approved. Their device will finish joining when it syncs.", comment: "Confirmation after approving join request when Welcome awaits follow-up recovery")
      }
      await onRefresh()
    } catch {
      logger.error("Failed to resolve join request: \(error.localizedDescription, privacy: .public)")
      errorMessage = MLSInviteLinkErrorMapper.redeemErrorMessage(for: error)
    }
  }

  @MainActor
  private func hydrateProfiles() async {
    #if DEBUG
    if let fixtureProfiles {
      profiles = fixtureProfiles
      return
    }
    #endif

    let dids = pendingRequests.map(\.requesterDid)
    guard !dids.isEmpty else { return }
    let cached = await appState.mlsProfileEnricher.getCachedProfiles(for: dids)
    for (k, v) in cached {
      profiles[k] = v
    }
    if let client = appState.atProtoClient {
      let fetched = await appState.mlsProfileEnricher.ensureProfiles(
        for: dids,
        using: client,
        currentUserDID: appState.userDID
      )
      for (k, v) in fetched {
        profiles[k] = v
      }
    }
  }

  private func relativeTimestamp(_ isoString: String) -> String? {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = parser.date(from: isoString) ?? ISO8601DateFormatter().date(from: isoString)
    guard let date else { return nil }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return formatter.localizedString(for: date, relativeTo: Date())
  }
}

// MARK: - In-Thread Banners (`Spec §7.1`, `§7.4`)

/// Hero banner shown at the top of a newly created 0-member solo encrypted group (`Spec §7.1`).
struct MLSSoloGroupInviteHeroBanner: View {
  @Environment(\.catbirdTheme) private var theme

  let groupTitle: String
  let inviteURLString: String
  let mode: InviteLinkModeDto
  var onCopyFeedback: (() -> Void)? = nil
  var onSendViaBlueskyDM: () -> Void
  var onDismiss: () -> Void

  @State private var didCopy = false
  @State private var copyResetTask: Task<Void, Never>?
  @State private var showingQR = false

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.sm) {
        Image(systemName: "person.badge.plus")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(theme.accentChrome)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("Invite People", comment: "Hero banner title inside newly created solo encrypted group")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
          Text("Share this link or QR code to bring people into your encrypted group.", comment: "Hero banner subtitle inside solo encrypted group")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }

        Spacer(minLength: Space.xs)

        CatbirdIconButton(
          systemImage: "xmark",
          label: Text("Dismiss invite banner", comment: "Accessibility label to dismiss solo group invite hero banner"),
          kind: .quiet,
          size: .sm,
          action: onDismiss
        )
      }

      HStack(spacing: Space.sm) {
        Button {
          PlatformApplication.copySensitiveToClipboard(inviteURLString)
          didCopy = true
          onCopyFeedback?()
          copyResetTask?.cancel()
          copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            didCopy = false
          }
        } label: {
          Label(
            didCopy
              ? String(localized: "Copied", comment: "Short copied confirmation in solo banner")
              : String(localized: "Copy Link", comment: "Copy link button in solo group hero banner"),
            systemImage: didCopy ? "checkmark" : "doc.on.doc"
          )
        }
        .buttonStyle(.catbird(.primary, size: .sm, fullWidth: true))

        if let url = URL(string: inviteURLString) {
          Button {
            PlatformApplication.presentSharing(items: [url], from: nil)
          } label: {
            Label("Share", systemImage: "square.and.arrow.up")
          }
          .buttonStyle(.catbird(.tonal, size: .sm, fullWidth: true))
        }

        Button {
          showingQR = true
        } label: {
          Label("QR", systemImage: "qrcode")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
      }

      Button(action: onSendViaBlueskyDM) {
        Label("Send via Bluesky DM", systemImage: "paperplane.fill")
      }
      .buttonStyle(.catbird(.outline, size: .sm, fullWidth: true))
    }
    .padding(Space.md)
    .catbirdCard(.panel)
    .sheet(isPresented: $showingQR) {
      MLSInviteQRCodeSheet(
        groupTitle: groupTitle,
        inviteURLString: inviteURLString,
        mode: mode
      )
    }
    .onDisappear {
      copyResetTask?.cancel()
      copyResetTask = nil
    }
    .accessibilityIdentifier("mlsThread.soloInviteBanner")
  }
}

/// Banner shown to a joining zero-leaf member waiting for another member's device to send Welcome (`Spec §7.4`).
struct MLSAwaitingWelcomeBanner: View {
  let groupName: String

  var body: some View {
    CatbirdNotice(
      tone: .info,
      title: Text("Setting Up Encryption", comment: "Title of waiting-for-Welcome banner in MLS thread"),
      message: Text(
        "You’ve joined \(groupName). Waiting for another member’s device to finish setting up encryption…",
        comment: "Required waiting-for-Welcome banner body (%@ = group name)"
      )
    )
    .accessibilityIdentifier("mlsThread.awaitingWelcomeBanner")
  }
}

/// Tappable admin pill shown at the top of an MLS group thread when join requests are pending (`Spec §7.4`).
struct MLSPendingJoinRequestsPill: View {
  @Environment(\.catbirdTheme) private var theme

  let pendingCount: Int
  var onReview: () -> Void

  var body: some View {
    Button(action: onReview) {
      HStack(spacing: Space.sm) {
        Image(systemName: "person.crop.circle.badge.questionmark")
          .catbirdSymbol(.compact, weight: .semibold)
          .foregroundStyle(theme.accentChrome)

        Text(
          "\(pendingCount) \(pendingCount == 1 ? "person" : "people") requested to join · Review",
          comment: "Tappable admin pill showing count of pending group join requests"
        )
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.text(.primary))
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdGlass(.regular, in: Capsule(), interactive: true)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("mlsThread.pendingJoinRequestsPill")
  }
}

/// Picker sheet allowing a solo group creator to choose Bluesky contacts and hand off to
/// `MLSInviteRoutingSheet` (pre-filled, explicit Send confirmation — never silent).
struct MLSSoloSendViaBlueskySheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let groupTitle: String
  let inviteLink: MLSInviteRoutingLink

  @State private var selectedDIDs: Set<String> = []
  @State private var selectionOrder: [String] = []
  @State private var selectedProfiles: [String: MLSParticipantViewModel] = [:]
  @State private var showingRouting = false

  private var selectedParticipants: [MLSParticipantViewModel] {
    selectionOrder.compactMap { selectedProfiles[$0] }
  }

  var body: some View {
    NavigationStack {
      ContactSearchList(
        selectionMode: .multi,
        showMLSStatus: false,
        selectedDIDs: $selectedDIDs,
        selectionOrder: $selectionOrder,
        selectedProfiles: $selectedProfiles
      )
      .navigationTitle(Text("Choose People to Invite", comment: "Navigation bar title when picking Bluesky friends to send a solo group invite link"))
      .modifier(JoinRequestsInlineTitleModifier())
      .catbirdSheetToolbar(
        cancelTitle: "Cancel",
        onCancel: { dismiss() },
        confirmTitle: "Next",
        confirmDisabled: selectedDIDs.isEmpty,
        onConfirm: { showingRouting = true }
      )
      .navigationDestination(isPresented: $showingRouting) {
        MLSInviteRoutingSheet(
          groupTitle: groupTitle,
          inviteLink: inviteLink,
          directMembers: [],
          recipients: selectedParticipants,
          embeddedInNavigationStack: true,
          openGroupButtonTitle: String(localized: "Done", comment: "Finishes sending an invite link via Bluesky DM"),
          onOpenGroup: {
            showingRouting = false
            dismiss()
          }
        )
        .applyAppStateEnvironment(appState)
      }
    }
    .catbirdSheetChrome(detents: [.large])
  }
}

// MARK: - Cross-Platform Modifiers

private struct NumericKeyboardModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.keyboardType(.numberPad)
    #else
    content
    #endif
  }
}

private struct JoinRequestsInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
