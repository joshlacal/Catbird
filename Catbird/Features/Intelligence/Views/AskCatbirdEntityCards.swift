import OSLog
import Petrel
import SwiftUI

// MARK: - Static Relative Timestamps & Engagement Formatting

/// Shared static timestamp formatters for Ask Catbird embeds, history rows, and expiry badges.
/// Never uses SwiftUI `Text(date, style: .relative/.timer)` so cards never show live ticking clocks.
enum AskCatbirdTimestampFormatting {
  /// Compact static relative timestamp matching Catbird's app-wide post headers ("now", "5m", "3h", "2d").
  static func relativeTimestamp(from date: Date, relativeTo now: Date = Date()) -> String {
    shortTimeAgoString(from: date, relativeTo: now)
  }

  /// Accessible full relative timestamp ("3 hours ago") without live timer ticking.
  static func accessibleRelativeTimestamp(from date: Date, relativeTo now: Date = Date()) -> String {
    formatTimeAgo(from: date, forAccessibility: true, relativeTo: now)
  }

  /// Static future expiration label for muted-word badges ("Expires in 24h", "Expires in 7d", "Expires Apr 12").
  static func expiryLabel(until date: Date, relativeTo now: Date = Date()) -> String {
    let remaining = date.timeIntervalSince(now)
    if remaining <= 60 {
      return String(localized: "Expires soon", comment: "Static muted word expiry label under a minute.")
    }
    if remaining < 3600 {
      let minutes = max(1, Int((remaining / 60).rounded()))
      return String(localized: "Expires in \(minutes)m", comment: "Static muted word expiry label in minutes.")
    }
    if remaining < 48 * 3600 {
      let hours = max(1, Int((remaining / 3600).rounded()))
      return String(localized: "Expires in \(hours)h", comment: "Static muted word expiry label in hours.")
    }
    if remaining < 14 * 86_400 {
      let days = max(1, Int((remaining / 86_400).rounded()))
      return String(localized: "Expires in \(days)d", comment: "Static muted word expiry label in days.")
    }
    return String(
      localized: "Expires \(date.formatted(date: .abbreviated, time: .omitted))",
      comment: "Static muted word expiry label showing calendar date."
    )
  }

  /// Compact count formatting ("42", "1.2K", "3.4M") matching Catbird post engagement bars.
  static func compactCount(_ count: Int) -> String {
    if count >= 1_000_000 {
      return String(format: "%.1fM", Double(count) / 1_000_000.0)
    }
    if count >= 1_000 {
      return String(format: "%.1fK", Double(count) / 1_000.0)
    }
    return "\(count)"
  }
}

// MARK: - Entity Moderation Reconstruction & Fail-Closed Guards

enum AskCatbirdEntityModeration {
  /// Reconstructs `[ComAtprotoLabelDefs.Label]` from persisted `(src, val)` tuples so
  /// `CatbirdAvatar(..., labels:)` conceals moderated avatars before any network fetch.
  static func reconstructedLabels(
    from stored: [CopilotModerationLabel]?,
    targetURI: String
  ) -> [ComAtprotoLabelDefs.Label]? {
    guard let stored, !stored.isEmpty else { return nil }
    let now = ATProtocolDate(date: Date())
    let parsedURI = URI(uriString: targetURI)
    let mapped = stored.compactMap { item -> ComAtprotoLabelDefs.Label? in
      guard let issuer = try? DID(didString: item.src) else { return nil }
      return ComAtprotoLabelDefs.Label(
        src: issuer,
        uri: parsedURI,
        val: item.val,
        neg: nil,
        cts: now
      )
    }
    return mapped.isEmpty ? nil : mapped
  }

  static func reconstructedLabels(for entity: CopilotEntity) -> [ComAtprotoLabelDefs.Label]? {
    reconstructedLabels(from: entity.moderationLabels, targetURI: entity.id)
  }

  /// Resolves the author/subject DID for a proposal target's avatar moderation check.
  static func resolvedAvatarDID(for targetInfo: CopilotProposalTargetInfo) -> String? {
    if let authorDID = targetInfo.authorDID, !authorDID.isEmpty {
      return authorDID
    }
    if targetInfo.targetID.hasPrefix("did:") {
      return targetInfo.targetID
    }
    if targetInfo.targetID.hasPrefix("at://"),
       let uri = try? ATProtocolURI(uriString: targetInfo.targetID),
       uri.authority.hasPrefix("did:") {
      return uri.authority
    }
    return nil
  }

  /// Fail-closed thumbnail gate re-evaluated against live `ModerationPolicy`.
  /// Whenever an entity carries any non-negated moderation label, thumbnails are omitted
  /// unless the active policy is confirmed and explicitly allows every label without blur/filter.
  static func permittedThumbnailURL(
    for entity: CopilotEntity,
    policy: ModerationPolicy
  ) -> URL? {
    guard let thumbnailURL = entity.thumbnailURL else { return nil }
    guard let stored = entity.moderationLabels, !stored.isEmpty else { return thumbnailURL }
    guard policy.isConfirmed else { return nil }
    guard let labels = reconstructedLabels(for: entity), labels.count == stored.count else {
      return nil
    }
    let subjectDID = entity.authorDID ?? entity.id
    if policy.concealsAvatar(did: subjectDID, labels: labels) {
      return nil
    }
    let mediaUI = policy.profileImageUI(.contentMedia, did: subjectDID, labels: labels)
    let listUI = policy.profileImageUI(.contentList, did: subjectDID, labels: labels)
    if mediaUI.blur || mediaUI.alert || listUI.filter || listUI.blur {
      return nil
    }
    for label in labels {
      guard let definition = policy.definition(for: label) else {
        return nil
      }
      if definition.flags.contains(.adult) && !policy.adultContentEnabled {
        return nil
      }
      if definition.blurs != "none" || definition.severity == "alert" {
        return nil
      }
    }
    return thumbnailURL
  }

  /// Strips a leading `@` when passing handle strings to Kit components that prepend `@`.
  static func normalizedHandle(_ raw: String?) -> String {
    guard let raw else { return "" }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
  }
}

// MARK: - Entity Card Dispatcher

struct AskCatbirdEntityCardView: View {
  let entity: CopilotEntity
  let expectedAccountDID: String
  let onOpen: (CopilotEntity) -> Void
  let onReplyPost: ((AppBskyFeedDefs.PostView) -> Void)?
  let onError: (String) -> Void

  init(
    entity: CopilotEntity,
    expectedAccountDID: String,
    onOpen: @escaping (CopilotEntity) -> Void,
    onReplyPost: ((AppBskyFeedDefs.PostView) -> Void)? = nil,
    onError: @escaping (String) -> Void
  ) {
    self.entity = entity
    self.expectedAccountDID = expectedAccountDID
    self.onOpen = onOpen
    self.onReplyPost = onReplyPost
    self.onError = onError
  }

  var body: some View {
    switch entity.kind {
    case .profile:
      AskCatbirdProfileCard(
        entity: entity,
        expectedAccountDID: expectedAccountDID,
        onOpen: { onOpen(entity) },
        onError: onError
      )
    case .feed:
      AskCatbirdFeedCard(
        entity: entity,
        onOpen: { onOpen(entity) }
      )
    case .post:
      AskCatbirdPostCard(
        entity: entity,
        expectedAccountDID: expectedAccountDID,
        onOpen: { onOpen(entity) },
        onReplyPost: onReplyPost,
        onError: onError
      )
    case .list, .starterPack:
      if entity.kind != .list || entity.viewerState?.isCuratedList != false {
        AskCatbirdCollectionCard(
          entity: entity,
          onOpen: { onOpen(entity) }
        )
      }
    }
  }
}

// MARK: - 1. Profile Card

struct AskCatbirdProfileCard: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let entity: CopilotEntity
  let expectedAccountDID: String
  let onOpen: () -> Void
  let onError: (String) -> Void

  @State private var isFollowing: Bool
  @State private var hasLoadedFollowState: Bool = false
  @State private var isTogglingFollow: Bool = false

  init(
    entity: CopilotEntity,
    expectedAccountDID: String,
    onOpen: @escaping () -> Void,
    onError: @escaping (String) -> Void
  ) {
    self.entity = entity
    self.expectedAccountDID = expectedAccountDID
    self.onOpen = onOpen
    self.onError = onError
    _isFollowing = State(initialValue: entity.viewerState?.following ?? false)
  }

  private var reconstructedLabels: [ComAtprotoLabelDefs.Label]? {
    AskCatbirdEntityModeration.reconstructedLabels(for: entity)
  }

  private var isSelfProfile: Bool {
    !appState.userDID.isEmpty && entity.id == appState.userDID
  }

  private var followButtonState: FollowButtonState {
    isFollowing ? .following : .notFollowing
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: Space.md) {
        profileBodyButton
        if !isSelfProfile {
          followControl
        }
      }
      VStack(alignment: .leading, spacing: Space.md) {
        profileBodyButton
        if !isSelfProfile {
          followControl
        }
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
    .task(id: "\(appState.userDID):\(entity.id)") {
      guard !expectedAccountDID.isEmpty,
            appState.userDID == expectedAccountDID,
            !appState.isAccountSwitchSuspended else { return }
      let live = await appState.graphManager.isFollowing(did: entity.id)
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      isFollowing = live
      hasLoadedFollowState = true
    }
    .accessibilityIdentifier("ask-catbird-entity-profile")
  }

  private var profileBodyButton: some View {
    Button(action: onOpen) {
      HStack(alignment: .top, spacing: Space.md) {
        CatbirdAvatar(
          url: entity.avatarURL,
          displayName: entity.title,
          handle: AskCatbirdEntityModeration.normalizedHandle(entity.authorHandle ?? entity.subtitle),
          size: AvatarSize.md,
          shape: .circle,
          did: entity.id,
          labels: reconstructedLabels
        )
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(entity.title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          if let subtitle = entity.subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }
          if let summary = entity.summary, !summary.isEmpty {
            Text(summary)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens profile")
  }

  private var followControl: some View {
    FollowButton(
      state: followButtonState,
      isLoading: isTogglingFollow,
      size: .compact
    ) {
      Task { await toggleFollow() }
    }
    .disabled(isTogglingFollow || (!hasLoadedFollowState && entity.viewerState?.following == nil))
  }

  @MainActor
  private func toggleFollow() async {
    guard !isTogglingFollow else { return }
    guard !expectedAccountDID.isEmpty,
          appState.userDID == expectedAccountDID,
          !appState.isAccountSwitchSuspended else {
      if let message = UserFacingError.message(for: CopilotProposalError.accountChanged) {
        onError(message)
      }
      return
    }
    do {
      try appState.ageAccess.require(.generalContent)
    } catch {
      Logger(subsystem: "blue.catbird", category: "AskCatbirdEntityCards")
        .error("Age access check failed for follow toggle: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "follow this account", comment: "Action phrase when follow action fails age access check")
      ) {
        onError(message)
      }
      return
    }
    isTogglingFollow = true
    defer { isTogglingFollow = false }
    let targetState = !isFollowing
    do {
      if targetState {
        let succeeded = try await appState.follow(did: entity.id)
        guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
        if succeeded { isFollowing = true }
      } else {
        let succeeded = try await appState.unfollow(did: entity.id)
        guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
        if succeeded { isFollowing = false }
      }
    } catch {
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      Logger(subsystem: "blue.catbird", category: "AskCatbirdEntityCards")
        .error("Failed to toggle follow: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "update follow status", comment: "Action phrase when toggling follow from Ask Catbird card fails")
      ) {
        onError(message)
      }
    }
  }
}

// MARK: - 2. Custom Feed Card

struct AskCatbirdFeedCard: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.catbirdTheme) private var theme

  let entity: CopilotEntity
  let onOpen: () -> Void

  private var reconstructedLabels: [ComAtprotoLabelDefs.Label]? {
    AskCatbirdEntityModeration.reconstructedLabels(for: entity)
  }

  private var feedURI: ATProtocolURI? {
    try? ATProtocolURI(uriString: entity.id)
  }

  private var metadataLine: String? {
    var parts: [String] = []
    if let subtitle = entity.subtitle, !subtitle.isEmpty {
      parts.append(subtitle)
    }
    if let likes = entity.metrics?.likeCount, likes > 0 {
      parts.append(String(localized: "\(likes) likes", comment: "Like count on a feed card in Ask Catbird."))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      Button(action: onOpen) {
        HStack(alignment: .top, spacing: Space.md) {
          CatbirdAvatar(
            url: entity.avatarURL,
            displayName: entity.title,
            handle: entity.subtitle,
            size: AvatarSize.md,
            shape: .squircle(.sm),
            did: entity.authorDID,
            labels: reconstructedLabels
          )
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(entity.title)
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)
            if let metadataLine {
              Text(metadataLine)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.text(.secondary))
                .lineLimit(1)
            }
            if let summary = entity.summary, !summary.isEmpty {
              Text(summary)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.text(.secondary))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens custom feed")

      if let feedURI {
        FeedLibraryButton(
          uri: feedURI,
          displayName: entity.title,
          presentation: .capsule,
          size: dynamicTypeSize.isAccessibilitySize ? .iconOnly : .compact
        )
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
    .accessibilityIdentifier("ask-catbird-entity-feed")
  }
}

// MARK: - 3. Post Card (Sibling Action Bar Outside Combined Accessibility Container)

struct AskCatbirdPostCard: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.catbirdTheme) private var theme

  let entity: CopilotEntity
  let expectedAccountDID: String
  let onOpen: () -> Void
  let onReplyPost: ((AppBskyFeedDefs.PostView) -> Void)?
  let onError: (String) -> Void

  @State private var isBookmarked: Bool = false
  @State private var isUpdatingBookmark: Bool = false
  @State private var isLoadingReplyTarget: Bool = false

  init(
    entity: CopilotEntity,
    expectedAccountDID: String,
    onOpen: @escaping () -> Void,
    onReplyPost: ((AppBskyFeedDefs.PostView) -> Void)? = nil,
    onError: @escaping (String) -> Void
  ) {
    self.entity = entity
    self.expectedAccountDID = expectedAccountDID
    self.onOpen = onOpen
    self.onReplyPost = onReplyPost
    self.onError = onError
  }

  private var reconstructedLabels: [ComAtprotoLabelDefs.Label]? {
    AskCatbirdEntityModeration.reconstructedLabels(for: entity)
  }

  private var permittedThumbnailURL: URL? {
    AskCatbirdEntityModeration.permittedThumbnailURL(for: entity, policy: moderationPolicy)
  }

  private var cleanHandle: String {
    AskCatbirdEntityModeration.normalizedHandle(entity.authorHandle ?? entity.subtitle)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button(action: onOpen) {
        CompactPostCard(
          avatarURL: entity.avatarURL,
          displayName: entity.title,
          handle: cleanHandle,
          text: entity.summary ?? "",
          imageURL: permittedThumbnailURL,
          did: entity.authorDID,
          avatarLabels: reconstructedLabels,
          lineLimit: 3,
          showsChrome: false
        )
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens post")

      CatbirdHairline(extent: .fullWidth)

      // Sibling footer outside CompactPostCard's combined accessibility container so VoiceOver
      // exposes Bookmark, Reply, and Open as independent interactive controls.
      HStack(spacing: Space.xs) {
        postMetadataSummary
        Spacer(minLength: Space.xs)

        if entity.cid != nil {
          CatbirdIconButton(
            systemImage: isBookmarked ? "bookmark.fill" : "bookmark",
            label: Text(isBookmarked ? "Remove bookmark" : "Bookmark post"),
            kind: .quiet,
            size: .sm
          ) {
            Task { await toggleBookmark() }
          }
          .disabled(isUpdatingBookmark)
        }

        if isLoadingReplyTarget {
          ProgressView()
            .controlSize(.small)
            .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
            .accessibilityLabel("Loading post for reply")
        } else {
          CatbirdIconButton(
            systemImage: "arrowshape.turn.up.left",
            label: Text("Reply to post"),
            kind: .quiet,
            size: .sm
          ) {
            Task { await openReplyComposer() }
          }
        }

        CatbirdIconButton(
          systemImage: "arrow.up.right",
          label: Text("Open post"),
          kind: .quiet,
          size: .sm,
          action: onOpen
        )
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
    .task(id: "\(appState.userDID):\(entity.id)") {
      guard !expectedAccountDID.isEmpty,
            appState.userDID == expectedAccountDID,
            !appState.isAccountSwitchSuspended else { return }
      let shadowBookmarked = await appState.postShadowManager.isBookmarked(postUri: entity.id)
      let managerBookmarked = appState.bookmarksManager.isBookmarked(postUri: entity.id)
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      isBookmarked = shadowBookmarked || managerBookmarked
    }
    .accessibilityIdentifier("ask-catbird-entity-post")
  }

  @ViewBuilder
  private var postMetadataSummary: some View {
    HStack(spacing: Space.sm) {
      if let createdAt = entity.createdAt {
        Text(AskCatbirdTimestampFormatting.relativeTimestamp(from: createdAt))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .lineLimit(1)
          .accessibilityLabel(
            AskCatbirdTimestampFormatting.accessibleRelativeTimestamp(from: createdAt)
          )
      }
      if let likes = entity.metrics?.likeCount, likes > 0 {
        Label(AskCatbirdTimestampFormatting.compactCount(likes), systemImage: "heart")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .lineLimit(1)
      }
      if let replies = entity.metrics?.replyCount, replies > 0 {
        Label(AskCatbirdTimestampFormatting.compactCount(replies), systemImage: "bubble.right")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .lineLimit(1)
      }
    }
  }

  @MainActor
  private func toggleBookmark() async {
    guard !isUpdatingBookmark else { return }
    guard !expectedAccountDID.isEmpty,
          appState.userDID == expectedAccountDID,
          !appState.isAccountSwitchSuspended else {
      if let message = UserFacingError.message(for: CopilotProposalError.accountChanged) {
        onError(message)
      }
      return
    }
    guard let client = appState.atProtoClient,
          let rawCID = entity.cid,
          let postURI = try? ATProtocolURI(uriString: entity.id),
          let postCID = try? CIDString(cidString: rawCID) else {
      onError(String(localized: "This post cannot be bookmarked right now.", comment: "Error when bookmarking an Ask Catbird post card fails validation."))
      return
    }
    do {
      try appState.ageAccess.require(.generalContent)
    } catch {
      Logger(subsystem: "blue.catbird", category: "AskCatbirdEntityCards")
        .error("Age access check failed for bookmark toggle: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "update this bookmark", comment: "Action phrase when bookmark age access check fails")
      ) {
        onError(message)
      }
      return
    }

    isUpdatingBookmark = true
    defer { isUpdatingBookmark = false }
    let desiredBookmarked = !isBookmarked
    do {
      if desiredBookmarked {
        _ = try await appState.bookmarksManager.createBookmark(
          postUri: postURI,
          postCid: postCID,
          client: client
        )
      } else {
        try await appState.bookmarksManager.deleteBookmark(
          postUri: postURI,
          client: client
        )
      }
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      await appState.postShadowManager.setBookmarked(postUri: entity.id, isBookmarked: desiredBookmarked)
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      isBookmarked = desiredBookmarked
      PlatformHaptics.selection()
    } catch {
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      Logger(subsystem: "blue.catbird", category: "AskCatbirdEntityCards")
        .error("Failed to toggle bookmark: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "update this bookmark", comment: "Action phrase when toggling bookmark from Ask Catbird card fails")
      ) {
        onError(message)
      }
    }
  }

  @MainActor
  private func openReplyComposer() async {
    guard !isLoadingReplyTarget else { return }
    guard !expectedAccountDID.isEmpty,
          appState.userDID == expectedAccountDID,
          !appState.isAccountSwitchSuspended else {
      if let message = UserFacingError.message(for: CopilotProposalError.accountChanged) {
        onError(message)
      }
      return
    }
    guard let client = appState.atProtoClient,
          let postURI = try? ATProtocolURI(uriString: entity.id) else {
      onError(String(localized: "Sign in to reply to this post.", comment: "Error when replying from Ask Catbird without an active client."))
      return
    }
    do {
      try appState.ageAccess.require(.generalContent)
    } catch {
      Logger(subsystem: "blue.catbird", category: "AskCatbirdEntityCards")
        .error("Age access check failed for reply composer: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "reply to this post", comment: "Action phrase when opening reply composer fails age access check")
      ) {
        onError(message)
      }
      return
    }

    isLoadingReplyTarget = true
    defer { isLoadingReplyTarget = false }
    do {
      let (code, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: [postURI]))
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      guard (200...299).contains(code),
            let postView = output?.posts.first(where: { $0.uri.uriString() == entity.id }) else {
        onError(String(localized: "This post is no longer available to reply to.", comment: "Error when a post card's reply target was deleted or blocked."))
        return
      }
      if let onReplyPost {
        onReplyPost(postView)
      } else {
        sceneContext?.presentPostComposer(parentPost: postView)
      }
    } catch {
      guard appState.userDID == expectedAccountDID, !appState.isAccountSwitchSuspended else { return }
      onError(String(localized: "Couldn’t load this post to reply. Try again.", comment: "Error when fetching a post for reply from Ask Catbird fails."))
    }
  }
}

// MARK: - 4. Curated List & Starter Pack Card

struct AskCatbirdCollectionCard: View {
  @Environment(\.catbirdTheme) private var theme

  let entity: CopilotEntity
  let onOpen: () -> Void

  private var reconstructedLabels: [ComAtprotoLabelDefs.Label]? {
    AskCatbirdEntityModeration.reconstructedLabels(for: entity)
  }

  private var badgeTitle: String {
    entity.kind == .list
      ? String(localized: "List", comment: "Badge for a curated list card in Ask Catbird.")
      : String(localized: "Starter Pack", comment: "Badge for a starter pack card in Ask Catbird.")
  }

  private var metadataLine: String? {
    var parts: [String] = []
    if let subtitle = entity.subtitle, !subtitle.isEmpty {
      parts.append(subtitle)
    }
    if let members = entity.metrics?.memberCount, members > 0 {
      parts.append(String(localized: "\(members) people", comment: "Member count on a list or starter pack card in Ask Catbird."))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: Space.md) {
        collectionSummaryContent
        openButton
      }
      VStack(alignment: .leading, spacing: Space.md) {
        collectionSummaryContent
        openButton
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
    .accessibilityIdentifier(
      entity.kind == .list ? "ask-catbird-entity-list" : "ask-catbird-entity-starter-pack"
    )
  }

  private var collectionSummaryContent: some View {
    HStack(alignment: .top, spacing: Space.md) {
      CatbirdAvatar(
        url: entity.avatarURL,
        displayName: entity.title,
        handle: entity.subtitle,
        size: AvatarSize.md,
        shape: .squircle(.sm),
        did: entity.authorDID,
        labels: reconstructedLabels
      )

      VStack(alignment: .leading, spacing: Space.xs) {
        FlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.xs) {
          Text(entity.title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
          CatbirdBadge(Text(verbatim: badgeTitle), tone: .neutral)
        }
        if let metadataLine {
          Text(metadataLine)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
        if let summary = entity.summary, !summary.isEmpty {
          Text(summary)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var openButton: some View {
    Button("Open", action: onOpen)
      .buttonStyle(.catbird(.tonal, size: .sm))
  }
}
