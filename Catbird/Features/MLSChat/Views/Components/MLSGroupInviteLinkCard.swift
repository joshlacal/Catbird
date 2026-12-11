import CatbirdMLSCore
import Petrel
import SwiftUI

// MARK: - Link Detection & Card State (Pure, Unit-Testable)

/// Detects Catbird encrypted group invite links (`catbird.blue/join#...` and
/// `catmos.catbird.blue/join#...`) inside Bluesky chat messages (`Spec §7.3`).
enum MLSGroupInviteLinkDetector {
  /// Extracts the first valid encrypted group invite URL from a Bluesky message's link facets
  /// or plaintext fallback.
  static func extractInviteLinkURL(from messageView: ChatBskyConvoDefs.MessageView) -> String? {
    extractInviteLinkURL(facets: messageView.facets, text: messageView.text)
  }

  static func extractInviteLinkURL(
    facets: [AppBskyRichtextFacet]?,
    text: String
  ) -> String? {
    // 1. Prefer explicit `app.bsky.richtext.facet#link` facets.
    if let facets {
      for facet in facets {
        for feature in facet.features {
          if case .appBskyRichtextFacetLink(let link) = feature {
            if let normalized = validatedHTTPSInviteURL(link.uri.uriString()) {
              return normalized
            }
          }
        }
      }
    }

    // 2. Fallback scan of raw message text (covers clients that omit facets).
    let pattern = #"https://(?:catbird\.blue|catmos\.catbird\.blue)/join#[A-Za-z0-9_-]+"#
    if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
      let nsText = text as NSString
      let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
      for match in matches {
        guard let range = Range(match.range, in: text) else { continue }
        let candidate = String(text[range])
        if let normalized = validatedHTTPSInviteURL(candidate) {
          return normalized
        }
      }
    }
    return nil
  }

  private static func validatedHTTPSInviteURL(_ raw: String) -> String? {
    guard let url = URL(string: raw),
          url.scheme?.lowercased() == "https",
          let fragment = ExternalURLIntent.parseEncryptedGroupJoinFragment(from: url) else {
      return nil
    }
    let canonical = ExternalURLIntent.canonicalEncryptedGroupJoinURL(rawFragment: fragment)
    // Fail closed if the CBOR fragment fails strict v1 protocol parsing.
    guard (try? MLSClientCoordinator.parseInviteLinkUrl(canonical)) != nil else {
      return nil
    }
    return canonical
  }
}

/// Pure, unit-testable presentation state for `MLSGroupInviteLinkCard` (`Spec §7.3`).
enum MLSGroupInviteCardState: Equatable, Sendable {
  case loading
  case alreadyMember(conversationId: String, title: String, memberCount: UInt32?)
  case requestPending(request: OwnJoinRequestInfo, title: String, memberCount: UInt32?)
  case joinable(preview: InviteLinkPreviewInfo)
  case expired(reason: String?)
  case unavailable

  static func resolve(
    preview: InviteLinkPreviewInfo,
    localConversationIDs: Set<String>,
    ownJoinRequests: [OwnJoinRequestInfo]
  ) -> MLSGroupInviteCardState {
    guard preview.active else {
      return .expired(reason: preview.inactiveReason)
    }

    let resolvedTitle = preview.title?.isEmpty == false
      ? (preview.title ?? "")
      : String(localized: "Encrypted Group", comment: "Fallback title on inline Bluesky invite card")

    if let conversationId = preview.conversationId, localConversationIDs.contains(conversationId) {
      return .alreadyMember(
        conversationId: conversationId,
        title: resolvedTitle,
        memberCount: preview.memberCount
      )
    }

    if let pending = ownJoinRequests.first(where: {
      $0.inviteLinkId == preview.inviteLinkId && $0.status == "pending"
    }) {
      return .requestPending(
        request: pending,
        title: resolvedTitle,
        memberCount: preview.memberCount
      )
    }

    return .joinable(preview: preview)
  }
}

// MARK: - Native Bluesky Chat Invite Card (`Spec §7.3`)

/// Rich inline encrypted-group invite card rendered inside Catbird's Bluesky chats when a
/// message contains a `catbird.blue/join#...` or `catmos.catbird.blue/join#...` link.
struct MLSGroupInviteLinkCard: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme

  let urlString: String

  #if DEBUG
  var debugFixtureState: MLSGroupInviteCardState?
  #endif

  @State private var cardState: MLSGroupInviteCardState = .loading
  @State private var loadedPreview: InviteLinkPreviewInfo?
  @State private var showingInviteSheet = false

  init(urlString: String) {
    self.urlString = urlString
  }

  #if DEBUG
  init(urlString: String = "https://catbird.blue/join#fixture", debugFixtureState: MLSGroupInviteCardState) {
    self.urlString = urlString
    self.debugFixtureState = debugFixtureState
    self._cardState = State(initialValue: debugFixtureState)
  }
  #endif

  var body: some View {
    Group {
      switch cardState {
      case .loading:
        loadingContent
      case .alreadyMember(let convoId, let title, let memberCount):
        activeCardContent(
          title: title,
          description: nil,
          memberCount: memberCount,
          badgeText: "Joined",
          badgeIcon: "checkmark.shield.fill",
          badgeTone: .success,
          ctaTitle: String(localized: "Open Encrypted Group", comment: "CTA on Bluesky chat invite card when user is already a member"),
          ctaKind: .tonal
        ) {
          openEncryptedConversation(convoId)
        }
      case .requestPending(_, let title, let memberCount):
        activeCardContent(
          title: title,
          description: String(localized: "Waiting for an admin to review your request.", comment: "Subtitle on Bluesky chat invite card when join request is pending"),
          memberCount: memberCount,
          badgeText: "Request Pending",
          badgeIcon: "clock.fill",
          badgeTone: .warning,
          ctaTitle: String(localized: "Request Pending", comment: "CTA opening status/cancel sheet for a pending encrypted group join request"),
          ctaKind: .outline
        ) {
          showingInviteSheet = true
        }
      case .joinable(let preview):
        let isApproval = preview.mode == .approvalRequired
        activeCardContent(
          title: preview.title?.isEmpty == false ? (preview.title ?? "") : String(localized: "Encrypted Group", comment: "Fallback title on joinable invite card"),
          description: preview.description,
          memberCount: preview.memberCount,
          badgeText: isApproval ? "Approval required" : "Encrypted Group",
          badgeIcon: isApproval ? "person.badge.shield.checkmark" : "lock.shield.fill",
          badgeTone: isApproval ? .warning : .accent,
          ctaTitle: isApproval
            ? String(localized: "Request to Join", comment: "CTA on Bluesky chat invite card for approval-required group")
            : String(localized: "Join Encrypted Group", comment: "CTA on Bluesky chat invite card for open encrypted group"),
          ctaKind: .primary
        ) {
          showingInviteSheet = true
        }
      case .expired(let reason):
        expiredContent(reason: reason)
      case .unavailable:
        expiredContent(reason: nil)
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
    .contextMenu {
      Button {
        PlatformApplication.copySensitiveToClipboard(urlString)
      } label: {
        Label("Copy Invite Link", systemImage: "doc.on.doc")
      }
    }
    .sheet(isPresented: $showingInviteSheet, onDismiss: {
      Task { await loadCardState(forceRefresh: true) }
    }) {
      MLSEncryptedGroupInviteSheet(
        rawUrlOrFragment: urlString,
        preloadedPreview: loadedPreview
      )
      .platformAgeProtected(.groupMessaging)
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
    }
    .task(id: "\(appState.userDID):\(urlString):\(appState.mlsConversations.count)") {
      await loadCardState(forceRefresh: false)
    }
    .accessibilityIdentifier("mlsGroupInviteCard")
  }

  // MARK: - Subviews

  private var loadingContent: some View {
    HStack(spacing: Space.sm) {
      ProgressView()
        .controlSize(.small)
      Text("Loading encrypted group invite…", comment: "Loading state on inline Bluesky invite card")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func activeCardContent(
    title: String,
    description: String?,
    memberCount: UInt32?,
    badgeText: String,
    badgeIcon: String,
    badgeTone: CatbirdTone,
    ctaTitle: String,
    ctaKind: CatbirdButtonKind,
    action: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .center, spacing: Space.sm) {
        Image(systemName: "lock.shield.fill")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(theme.semantic(.encryptionShield))
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)

          if let memberCount {
            Text(
              "\(memberCount) \(memberCount == 1 ? "member" : "members") · End-to-end encrypted",
              comment: "Subtitle on inline Bluesky invite card showing member count"
            )
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
          }
        }

        Spacer(minLength: Space.xs)

        CatbirdBadge(Text(verbatim: badgeText), systemImage: badgeIcon, tone: badgeTone)
      }

      if let description, !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(2)
      }

      Button(action: action) {
        Text(ctaTitle)
      }
      .buttonStyle(.catbird(ctaKind, size: .sm, fullWidth: true))
      .accessibilityIdentifier("mlsGroupInviteCard.cta")
    }
  }

  private func expiredContent(reason: String?) -> some View {
    HStack(spacing: Space.sm) {
      Image(systemName: "lock.slash")
        .catbirdSymbol(.compact)
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(
          reason == "revoked"
            ? String(localized: "Invite link revoked", comment: "Muted title on inline Bluesky card when invite link was revoked")
            : String(localized: "Invite link expired", comment: "Muted title on inline Bluesky card when invite link expired or is unavailable")
        )
        .appFont(AppTextRole.caption.weight(.medium))
        .foregroundStyle(theme.text(.secondary))
        Text("Ask a group admin for a new encrypted invite link.", comment: "Muted subtitle on expired inline Bluesky invite card")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.tertiary))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityIdentifier("mlsGroupInviteCard.expired")
  }

  // MARK: - Loading & Navigation

  @MainActor
  private func loadCardState(forceRefresh: Bool) async {
    #if DEBUG
    if let debugFixtureState {
      cardState = debugFixtureState
      return
    }
    #endif

    let coordinator: MLSClientCoordinator? = appState.isMLSRuntimeAllowed
      ? await appState.getOrOpenMLSCoordinator()
      : nil

    do {
      let preview = try await MLSInviteLinkPreviewCache.shared.preview(
        for: urlString,
        coordinator: coordinator,
        forceRefresh: forceRefresh
      )
      loadedPreview = preview

      var localIDs = Set(appState.mlsConversations.map(\.id))
      var ownRequests: [OwnJoinRequestInfo] = []

      if let coordinator, !coordinator.isClosedForSession {
        if let rows = try? await coordinator.listConversations(limit: 200) {
          for row in rows {
            localIDs.insert(row.conversationId)
          }
        }
        if let fetchedRequests = try? await coordinator.listOwnJoinRequests(includeResolved: false) {
          ownRequests = fetchedRequests
        }
      }

      cardState = MLSGroupInviteCardState.resolve(
        preview: preview,
        localConversationIDs: localIDs,
        ownJoinRequests: ownRequests
      )
    } catch {
      cardState = .unavailable
    }
  }

  @MainActor
  private func openEncryptedConversation(_ conversationId: String) {
    #if os(iOS)
    let navigation = sceneContext.navigationManager
    navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
    navigation.tabSelection?(AppNavigationManager.chatTabIndex)
    #endif
    sceneContext.navigationManager.targetMLSConversationId = conversationId
  }
}
