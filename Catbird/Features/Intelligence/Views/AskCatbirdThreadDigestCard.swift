//
//  AskCatbirdThreadDigestCard.swift
//  Catbird
//

import Foundation
import OSLog
import Petrel
import SwiftUI

/// Pure eligibility and handoff helpers for the opt-in long-thread digest pill.
enum AskCatbirdThreadDigestPolicy {
  static let minimumReplyCount = 12
  static let minimumOPThreadPostCount = 6

  static func isEligible(
    visibilityContext: PostVisibilityContext,
    isCopilotAvailable: Bool,
    isSettingEnabled: Bool,
    accountDID: String,
    isAccountSwitchSuspended: Bool,
    allowsGeneralContent: Bool,
    replyCount: Int,
    opThreadPostCount: Int
  ) -> Bool {
    visibilityContext == .public
      && isCopilotAvailable
      && isSettingEnabled
      && !accountDID.isEmpty
      && !isAccountSwitchSuspended
      && allowsGeneralContent
      && (replyCount >= minimumReplyCount || opThreadPostCount >= minimumOPThreadPostCount)
  }

  static func collapsedTitle(replyCount: Int, opThreadPostCount: Int) -> String {
    if replyCount >= minimumReplyCount {
      return String(
        localized: "Summarize \(replyCount) replies",
        comment: "Plain-text opt-in pill title to summarize a long public Bluesky thread."
      )
    }
    return String(
      localized: "Summarize \(opThreadPostCount)-post thread",
      comment: "Plain-text opt-in pill title to summarize a long self-threaded public Bluesky post."
    )
  }

  static func navigationDestination(for url: URL) -> NavigationDestination? {
    AskCatbirdLinkRouter.navigationDestination(for: url)
  }

  static func navigationDestination(forRawURI raw: String) -> NavigationDestination? {
    AskCatbirdLinkRouter.navigationDestination(forRawURI: raw)
  }

  static func permittedPreviewAvatarURL(
    authorDID: String,
    authorLabels: [ComAtprotoLabelDefs.Label]?,
    candidateURL: URL?,
    policy: ModerationPolicy
  ) -> URL? {
    guard let candidateURL else { return nil }
    let activeLabels = authorLabels?.filter { $0.neg != true } ?? []
    if !activeLabels.isEmpty && !policy.isConfirmed {
      return nil
    }
    let effectivePolicy = policy.isConfirmed ? policy : .failClosed
    return effectivePolicy.concealsAvatar(did: authorDID, labels: authorLabels) ? nil : candidateURL
  }

  static func seedTurnsForHandoff(
    digestText: String,
    sources: [CopilotSource],
    allowedLinkKeys: Set<String> = [],
    route: CopilotModelRoute?
  ) -> [CopilotStoredTurn] {
    let trimmed = digestText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let sortedKeys = Array(allowedLinkKeys).sorted()
    return [
      CopilotStoredTurn(
        role: .user,
        text: String(
          localized: "Summarize this thread",
          comment: "Seeded user question when handing off an inline thread digest to Ask Catbird."
        )
      ),
      CopilotStoredTurn(
        role: .assistant,
        text: trimmed,
        route: route,
        sources: sources.isEmpty ? nil : sources,
        allowedLinkKeys: sortedKeys.isEmpty ? nil : sortedKeys
      )
    ]
  }
}

/// Opt-in inline plain-text digest pill & expandable streaming summary card shown on long public threads.
/// Performs zero inference until tapped, never uses a sparkles icon on the collapsed chip (avoiding
/// duplication with ThreadView's toolbar button), never silently downgrades PCC failures, and hands off
/// directly to Ask Catbird via `seedTurns` with zero regeneration.
struct AskCatbirdThreadDigestCard: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight

  let post: AppBskyFeedDefs.PostView
  let visibilityContext: PostVisibilityContext
  let opThreadPostCount: Int?
  @Binding var path: CatbirdNavigationPath

  @State private var isExpanded = false
  @State private var isStreaming = false
  @State private var digestText = ""
  @State private var sources: [CopilotSource] = []
  @State private var allowedLinkKeys: Set<String> = []
  @State private var resolvedRoute: CopilotModelRoute?
  @State private var activeRoute: CopilotModelRoute = .onDevice
  @State private var errorMessage: String?
  @State private var canRetryOnDevice = false
  @State private var streamTask: Task<Void, Never>?
  @State private var lastHeightInvalidation = Date.distantPast

  private var replyCount: Int {
    post.replyCount ?? 0
  }

  private var threadAnchorURI: String {
    post.uri.uriString()
  }

  private var isEligible: Bool {
    AskCatbirdThreadDigestPolicy.isEligible(
      visibilityContext: visibilityContext,
      isCopilotAvailable: CopilotAvailability.isAvailable,
      isSettingEnabled: AskCatbirdSettings.shared.showThreadSummarizePill(for: appState.userDID),
      accountDID: appState.userDID,
      isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
      allowsGeneralContent: appState.ageAccess.allows(.generalContent),
      replyCount: replyCount,
      opThreadPostCount: opThreadPostCount ?? 0
    )
  }

  private var collapsedTitle: String {
    AskCatbirdThreadDigestPolicy.collapsedTitle(
      replyCount: replyCount,
      opThreadPostCount: opThreadPostCount ?? 0
    )
  }

  private var contextPreview: AskCatbirdContextPreview {
    let authorDID = post.author.did.didString()
    let avatarURL = AskCatbirdThreadDigestPolicy.permittedPreviewAvatarURL(
      authorDID: authorDID,
      authorLabels: post.author.labels,
      candidateURL: post.author.finalAvatarURL(),
      policy: moderationPolicy
    )
    let rawText: String?
    if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
      rawText = feedPost.text
    } else {
      rawText = nil
    }
    let handle = post.author.handle.description
    let countLabel = replyCount > 0
      ? String(localized: "\(replyCount) replies", comment: "Reply count shown in Ask Catbird thread preview header.")
      : nil
    return AskCatbirdContextPreview(
      avatarURL: avatarURL,
      subtitle: "@\(handle)",
      excerpt: rawText,
      countLabel: countLabel
    )
  }

  var body: some View {
    if isEligible {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdHairline(extent: .fullWidth)

        if isExpanded {
          expandedDigestCard
        } else {
          HStack(spacing: Space.sm) {
            CatbirdChip(
              title: Text(verbatim: collapsedTitle),
              size: .sm
            ) {
              expandAndSummarize()
            }
            .accessibilityIdentifier("thread-digest-pill")
            Spacer(minLength: 0)
          }
        }
      }
      .padding(.top, Space.sm)
      .onChange(of: threadAnchorURI) { _, _ in
        resetState()
      }
      .onChange(of: appState.userDID) { _, _ in
        resetState()
      }
      .onDisappear {
        streamTask?.cancel()
        streamTask = nil
      }
    }
  }

  private var expandedDigestCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        if isStreaming {
          ProgressView()
            .controlSize(.small)
          Text("Summarizing thread…", comment: "Streaming status title inside opt-in thread digest card.")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
        } else {
          Text("Thread summary", comment: "Header title inside expanded opt-in thread digest card.")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
        }

        Spacer(minLength: Space.xs)

        CatbirdIconButton(
          systemImage: "chevron.up",
          label: Text("Collapse thread summary", comment: "Accessibility label to collapse inline thread summary."),
          kind: .quiet,
          size: .sm
        ) {
          collapse()
        }
      }

      if let errorMessage {
        AskCatbirdNoticeCard(
          tone: .warning,
          systemImage: "exclamationmark.circle",
          message: Text(errorMessage),
          trailing: { EmptyView() },
          actions: {
            FlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.xs) {
              Button("Try Again") {
                startDigest(routeOverride: activeRoute)
              }
              .buttonStyle(.catbird(.tonal, size: .sm))

              if canRetryOnDevice {
                Button("Use On Device") {
                  startDigest(routeOverride: .onDevice)
                }
                .buttonStyle(.catbird(.tonal, size: .sm))
              }
            }
          }
        )
      } else if !digestText.isEmpty {
        AskCatbirdMarkdownText(
          text: digestText,
          sources: sources,
          allowedLinkKeys: effectiveAllowedLinkKeys
        )
        .modifier(AskCatbirdURLRouting(onOpenURL: handleDigestURL))
      }

      if !isStreaming, errorMessage == nil, !digestText.isEmpty {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Space.sm) {
            if let resolvedRoute {
              AskCatbirdRouteBadge(route: resolvedRoute)
            }
            Spacer(minLength: Space.xs)
            askFollowUpButton
          }
          VStack(alignment: .leading, spacing: Space.xs) {
            if let resolvedRoute {
              AskCatbirdRouteBadge(route: resolvedRoute)
            }
            askFollowUpButton
          }
        }
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel)
    .accessibilityIdentifier("thread-digest-card")
  }

  private var askFollowUpButton: some View {
    Button("Ask follow-up…") {
      openFollowUpInCopilot()
    }
    .buttonStyle(.catbird(.quiet, size: .sm))
    .accessibilityIdentifier("thread-digest-follow-up")
  }

  private func expandAndSummarize() {
    isExpanded = true
    notifyHeightChanged(force: true)
    if digestText.isEmpty && !isStreaming {
      startDigest(routeOverride: nil)
    }
  }

  private func collapse() {
    let wasStreaming = isStreaming
    streamTask?.cancel()
    streamTask = nil
    isStreaming = false
    if wasStreaming {
      digestText = ""
      sources = []
      allowedLinkKeys = []
      resolvedRoute = nil
    }
    isExpanded = false
    notifyHeightChanged(force: true)
  }

  private func resetState() {
    streamTask?.cancel()
    streamTask = nil
    isExpanded = false
    isStreaming = false
    digestText = ""
    sources = []
    allowedLinkKeys = []
    resolvedRoute = nil
    errorMessage = nil
    canRetryOnDevice = false
  }

  private var effectiveAllowedLinkKeys: Set<String> {
    AskCatbirdLinkRegistry.effectiveAllowedKeys(
      explicitKeys: allowedLinkKeys,
      sources: sources
    )
  }

  private func openFollowUpInCopilot() {
    guard visibilityContext == .public,
          !appState.userDID.isEmpty,
          !appState.isAccountSwitchSuspended,
          appState.ageAccess.allows(.generalContent) else { return }
    let seedTurns = AskCatbirdThreadDigestPolicy.seedTurnsForHandoff(
      digestText: digestText,
      sources: sources,
      allowedLinkKeys: effectiveAllowedLinkKeys,
      route: resolvedRoute ?? activeRoute
    )
    sceneContext?.presentCopilot(
      context: .thread(anchorURI: threadAnchorURI),
      contextPreview: contextPreview,
      seedTurns: seedTurns
    )
  }

  private func handleDigestURL(_ url: URL) -> OpenURLAction.Result {
    AskCatbirdLinkRouter.open(
      url,
      allowedLinkKeys: effectiveAllowedLinkKeys,
      navigate: { destination in
        path.append(destination)
      }
    )
  }

  private func notifyHeightChanged(force: Bool = false) {
    let now = Date()
    guard force || now.timeIntervalSince(lastHeightInvalidation) >= 0.12 else { return }
    lastHeightInvalidation = now
    invalidateFeedRowHeight?()
  }

  @MainActor
  private func startDigest(routeOverride: CopilotModelRoute?) {
    streamTask?.cancel()
    let expectedAccountDID = appState.userDID
    let targetURI = threadAnchorURI
    let isPublic = visibilityContext == .public

    errorMessage = nil
    canRetryOnDevice = false
    digestText = ""
    sources = []
    allowedLinkKeys = []
    resolvedRoute = nil
    isStreaming = true
    notifyHeightChanged(force: true)

    streamTask = Task { @MainActor in
      guard isPublic,
            !expectedAccountDID.isEmpty,
            appState.userDID == expectedAccountDID,
            !appState.isAccountSwitchSuspended else {
        isStreaming = false
        errorMessage = UserFacingError.message(for: CopilotProposalError.accountChanged)
        notifyHeightChanged(force: true)
        return
      }

      do {
        try appState.ageAccess.require(.generalContent)
      } catch {
        Logger(subsystem: "blue.catbird", category: "AskCatbirdThreadDigest")
          .error("Age access check failed for thread digest: \(error.localizedDescription, privacy: .public)")
        isStreaming = false
        errorMessage = UserFacingError.message(
          for: error,
          action: String(localized: "summarize this thread", comment: "Action phrase when thread digest age access check fails")
        )
        notifyHeightChanged(force: true)
        return
      }

      let status = await CopilotTurnRecoveryHelper.awaitBoundedCloudStatus {
        await CopilotCloudStatus.current()
      }
      guard !Task.isCancelled,
            appState.userDID == expectedAccountDID,
            !appState.isAccountSwitchSuspended else { return }

      let route = CopilotTurnRecoveryHelper.effectiveRouteForTurn(
        accountDID: expectedAccountDID,
        preference: CopilotRoutePreference(),
        cloudStatus: status,
        routeOverride: routeOverride,
        selectedImageID: nil
      )
      activeRoute = route

      #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, *) {
        let stream = await appState.blueskyAgent.streamThreadDigest(
          at: targetURI,
          isPublicThread: isPublic,
          route: route,
          currentClient: appState.atProtoClient
        )
        do {
          for try await event in stream {
            guard !Task.isCancelled,
                  appState.userDID == expectedAccountDID,
                  !appState.isAccountSwitchSuspended else { return }
            switch event {
            case .route(let usedRoute):
              resolvedRoute = usedRoute
            case .textDelta(let delta):
              digestText += delta
              notifyHeightChanged()
            case .source(let source):
              if !sources.contains(source) {
                sources.append(source)
              }
            case .allowedLinks(let keys):
              allowedLinkKeys.formUnion(keys)
            case .completed:
              break
            default:
              break
            }
          }
          guard !Task.isCancelled,
                appState.userDID == expectedAccountDID,
                !appState.isAccountSwitchSuspended else { return }
          if resolvedRoute == nil {
            resolvedRoute = route
          }
          isStreaming = false
          notifyHeightChanged(force: true)
        } catch is CancellationError {
          return
        } catch {
          guard !Task.isCancelled,
                appState.userDID == expectedAccountDID,
                !appState.isAccountSwitchSuspended else { return }
          Logger(subsystem: "blue.catbird", category: "AskCatbirdThreadDigest")
            .error("Failed to stream thread digest: \(error.localizedDescription, privacy: .public)")
          isStreaming = false
          errorMessage = UserFacingError.message(
            for: error,
            action: String(localized: "summarize this thread", comment: "Action phrase when streaming thread digest fails")
          )
          canRetryOnDevice = route == .privateCloudCompute
            && (error is CopilotCloudTurnError || error is CopilotCloudUnavailableError)
          notifyHeightChanged(force: true)
        }
      } else {
        isStreaming = false
        errorMessage = String(localized: "Thread summaries require iOS 26 or later.", comment: "Error when OS does not support Ask Catbird thread digests.")
        notifyHeightChanged(force: true)
      }
      #else
      isStreaming = false
      errorMessage = String(localized: "Thread summaries aren’t available on this device.", comment: "Error when FoundationModels is unavailable for thread digests.")
      notifyHeightChanged(force: true)
      #endif
    }
  }
}
