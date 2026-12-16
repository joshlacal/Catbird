import Foundation
import Petrel

/// Every viewer-local input that changes what `TrendingTopicPreviewPolicy.select` returns
/// for the same cached posts. Equal tokens mean a memoized selection is still current.
struct TopicPreviewContextToken: Equatable {
  var viewerDID = ""
  var mutedUsers: Set<String> = []
  var blockedUsers: Set<String> = []
  var hiddenPosts: Set<String> = []
  var mutedWords: [MutedWord] = []
  var feedPreference: FeedViewPreference?
  var filters = FeedFilterSettings.ActiveFilterSignature()
  var contentLanguages: [String] = []
  var hidesNonPreferredLanguages = false
  var externalMediaConsents: [ExternalMediaConsent] = []
  var contentLabelPreferences: [ContentLabelPreference] = []
  /// Bumps when subscribed labeler definitions arrive; the definitions themselves stay unobserved.
  var labelDefinitionsGeneration = 0
}

extension AppState {
  /// One evaluation per render: preferences are read once and the preview is selected at most once,
  /// then reused as the participant fallback. `participants` is nil when `actors` is nil.
  @MainActor
  func topicArtwork(
    for link: String,
    actors: [AppBskyActorDefs.ProfileViewBasic]?
  ) -> (preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant]?) {
    guard let inputs = topicPreviewInputs() else { return (TrendingTopicPreview(), actors.map { _ in [] }) }
    return evaluateTopicArtwork(for: link, actors: actors, inputs: inputs, sharedAuthorContext: nil)
  }

  /// Off-main selection path for prefetchers: snapshots the cached entry & moderation context on
  /// `@MainActor`, runs `TrendingTopicPreviewPolicy.select` on a background `.utility` task, then
  /// stores the memoized selection back into `trendingTopicMediaStore` if the entry is still current.
  @MainActor
  func preselectTopicArtworkOffMain(
    for link: String,
    actors: [AppBskyActorDefs.ProfileViewBasic]
  ) async -> (preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant]) {
    guard let inputs = topicPreviewInputs() else { return (TrendingTopicPreview(), []) }
    let cacheKey = inputs.labelers + "|" + link
    let preview: TrendingTopicPreview
    var builtContext: TrendingTopicPreviewPolicy.Context?

    if let cached = trendingTopicMediaStore.cachedSelection(key: cacheKey, token: inputs.token) {
      preview = cached
    } else if let snapshot = trendingTopicMediaStore.entrySnapshot(for: cacheKey) {
      var context = topicPreviewContext(inputs.token, labelers: inputs.labelers)
      context.quotedPosts = snapshot.quotedPosts
      builtContext = context
      let work = TopicPreviewSelectionWork(posts: snapshot.posts, context: context)
      let selected = await Task.detached(priority: .utility) {
        TrendingTopicPreviewPolicy.select(work.posts, context: work.context)
      }.value
      trendingTopicMediaStore.storeSelectionIfCurrent(
        key: cacheKey,
        generation: snapshot.generation,
        token: inputs.token,
        preview: selected
      )
      preview = selected
    } else {
      preview = TrendingTopicPreview()
    }

    let participantContext = builtContext ?? topicAuthorPreviewContext(inputs.token, labelers: inputs.labelers)
    let participants = TrendingTopicPreviewPolicy.participants(
      actors: actors,
      fallback: preview.participants,
      context: participantContext
    )
    return (preview, participants)
  }

  /// Batch evaluation for multi-card surfaces (such as the trending interstitial) so preferences,
  /// labelers and moderation sets are read once across all cards instead of once per card.
  @MainActor
  func topicArtworks(
    for trends: ArraySlice<AppBskyUnspeccedDefs.TrendView>
  ) -> [(preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant])] {
    guard !trends.isEmpty else { return [] }
    guard let inputs = topicPreviewInputs() else {
      return trends.map { _ in (TrendingTopicPreview(), []) }
    }
    let authorContext = topicAuthorPreviewContext(inputs.token, labelers: inputs.labelers)
    return trends.map { trend in
      let evaluated = evaluateTopicArtwork(
        for: trend.link,
        actors: trend.actors,
        inputs: inputs,
        sharedAuthorContext: authorContext
      )
      return (evaluated.preview, evaluated.participants ?? [])
    }
  }

  /// Batch evaluation for localized cluster trends, registering sample post URIs and sharing
  /// one preference/labeler/moderation pass across all visible cards.
  @MainActor
  func topicArtworks(
    for clusterTrends: ArraySlice<ClusterTrendItem>
  ) -> [(preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant])] {
    guard !clusterTrends.isEmpty else { return [] }
    trendingTopicMediaStore.registerClusterTrends(Array(clusterTrends))
    guard let inputs = topicPreviewInputs() else {
      return clusterTrends.map { _ in (TrendingTopicPreview(), []) }
    }
    let authorContext = topicAuthorPreviewContext(inputs.token, labelers: inputs.labelers)
    return clusterTrends.map { trend in
      let evaluated = evaluateTopicArtwork(
        for: trend.resolvedFeedURIString,
        actors: [],
        inputs: inputs,
        sharedAuthorContext: authorContext
      )
      return (evaluated.preview, evaluated.participants ?? [])
    }
  }

  @MainActor
  func topicArtworks(
    for items: ArraySlice<TrendingTopicDisplayItem>
  ) -> [(preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant])] {
    guard !items.isEmpty else { return [] }
    let clusterItems = items.compactMap(\.clusterTrend)
    if !clusterItems.isEmpty {
      trendingTopicMediaStore.registerClusterTrends(clusterItems)
    }
    guard let inputs = topicPreviewInputs() else {
      return items.map { _ in (TrendingTopicPreview(), []) }
    }
    let authorContext = topicAuthorPreviewContext(inputs.token, labelers: inputs.labelers)
    return items.map { item in
      let evaluated = evaluateTopicArtwork(
        for: item.previewKey,
        actors: item.seedActors,
        inputs: inputs,
        sharedAuthorContext: authorContext
      )
      return (evaluated.preview, evaluated.participants ?? [])
    }
  }

  @MainActor
  private func evaluateTopicArtwork(
    for link: String,
    actors: [AppBskyActorDefs.ProfileViewBasic]?,
    inputs: (labelers: String, token: TopicPreviewContextToken),
    sharedAuthorContext: TrendingTopicPreviewPolicy.Context?
  ) -> (preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant]?) {
    var context: TrendingTopicPreviewPolicy.Context?
    let preview = trendingTopicMediaStore.preview(key: inputs.labelers + "|" + link, token: inputs.token) {
      let built = topicPreviewContext(inputs.token, labelers: inputs.labelers)
      context = built
      return built
    }
    guard let actors else { return (preview, nil) }
    let participantContext = context ?? sharedAuthorContext ?? topicAuthorPreviewContext(inputs.token, labelers: inputs.labelers)
    let participants = TrendingTopicPreviewPolicy.participants(
      actors: actors,
      fallback: preview.participants,
      context: participantContext
    )
    return (preview, participants)
  }

  /// Lightweight context carrying only the author-filtering inputs needed by
  /// `TrendingTopicPreviewPolicy.participants` so cache hits avoid rebuilding filter closures.
  @MainActor
  private func topicAuthorPreviewContext(
    _ token: TopicPreviewContextToken,
    labelers: String
  ) -> TrendingTopicPreviewPolicy.Context {
    TrendingTopicPreviewPolicy.Context(
      mutedUsers: token.mutedUsers,
      blockedUsers: token.blockedUsers,
      contentLabelPreferences: token.contentLabelPreferences,
      labelDefinitions: trendingTopicMediaStore.labelDefinitions(for: labelers)
    )
  }

  /// Reads every moderation input once. Nil whenever previews are not permitted.
  @MainActor
  private func topicPreviewInputs() -> (labelers: String, token: TopicPreviewContextToken)? {
    guard !isAccountSwitchSuspended, appSettings.showTrendingTopics,
          let preferences = try? preferencesManager.getLocalPreferences() else { return nil }
    let labelers = preferences.labelers.map { $0.did.didString() }
    guard TrendingTopicPreviewPolicy.permitsLabelerScope(local: labelers,
      applied: preferencesManager.appliedAcceptLabelerDIDs) else { return nil }
    let token = TopicPreviewContextToken(
      viewerDID: userDID,
      mutedUsers: graphManager.muteCache,
      blockedUsers: graphManager.blockCache,
      hiddenPosts: postHidingManager.hiddenPosts,
      mutedWords: preferences.mutedWords,
      feedPreference: preferences.feedViewPref,
      filters: feedFilterSettings.activeFilterSignature,
      contentLanguages: appSettings.contentLanguages,
      hidesNonPreferredLanguages: appSettings.hideNonPreferredLanguages,
      externalMediaConsents: ExternalMediaProvider.allCases.map { appSettings.externalMediaConsent(for: $0) },
      contentLabelPreferences: preferences.contentLabelPrefs,
      labelDefinitionsGeneration: trendingTopicMediaStore.labelDefinitionsGeneration
    )
    return (labelers.sorted().joined(separator: ","), token)
  }

  @MainActor
  private func topicPreviewContext(_ token: TopicPreviewContextToken, labelers: String) -> TrendingTopicPreviewPolicy.Context {
    let filters = feedFilterSettings.activeFilters
    let languageFilter = LanguageFilterProcessor(contentLanguages: token.contentLanguages)
    let consents = Dictionary(uniqueKeysWithValues: zip(ExternalMediaProvider.allCases, token.externalMediaConsents))
    return TrendingTopicPreviewPolicy.Context(
      mutedUsers: token.mutedUsers,
      blockedUsers: token.blockedUsers,
      hiddenPosts: token.hiddenPosts,
      mutedWords: token.mutedWords,
      preparedMutedWords: trendingTopicMediaStore.preparedMutedWords(for: token.mutedWords),
      feedPreference: token.feedPreference,
      currentUserDID: token.viewerDID,
      allowsExternal: { url in
        guard let provider = TrendingTopicExternalMediaPolicy.provider(for: url) else { return true }
        return consents[provider] != .hide
      },
      allowsPost: { item in
        let isOwnPost = !token.viewerDID.isEmpty && item.post.author.did.didString() == token.viewerDID
        if token.filters.hideBlockedEmbeds && !isOwnPost {
          if ContentFilterService.containsBlockedEmbed(item.post, blockedUsers: token.blockedUsers) {
            return false
          }
          if case .appBskyFeedDefsPostView(let parent) = item.reply?.parent,
             ContentFilterService.containsBlockedEmbed(parent, blockedUsers: token.blockedUsers) {
            return false
          }
          if case .appBskyFeedDefsPostView(let root) = item.reply?.root,
             ContentFilterService.containsBlockedEmbed(root, blockedUsers: token.blockedUsers) {
            return false
          }
        }
        if token.filters.hideReplyGatedPosts && !isOwnPost && item.post.viewer?.replyDisabled == true {
          return false
        }
        return filters.allSatisfy { $0.filterBlock(item) }
          && (!token.hidesNonPreferredLanguages || languageFilter.process(post: item))
      },
      contentLabelPreferences: token.contentLabelPreferences,
      labelDefinitions: trendingTopicMediaStore.labelDefinitions(for: labelers)
    )
  }
}

/// Transfers an immutable snapshot of feed posts + selection context to a detached background
/// task for off-main `TrendingTopicPreviewPolicy.select` evaluation.
private struct TopicPreviewSelectionWork: @unchecked Sendable {
  let posts: [AppBskyFeedDefs.FeedViewPost]
  let context: TrendingTopicPreviewPolicy.Context
}
