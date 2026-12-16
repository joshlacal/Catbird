import CatbirdShared
import Foundation
import Observation
import Petrel
import WidgetKit

enum TrendingWidgetTopics {
  /// Reuse the app's strict link resolver and muted-text matching, including
  /// categories and descriptions that a compact presentation might hide.
  static func make(
    from trends: [AppBskyUnspeccedDefs.TrendView], accountDID: String,
    policy: ModerationPolicy, mutedWords: [MutedWord], now: Date
  ) -> [TrendingWidgetSnapshot.Topic] {
    guard !accountDID.isEmpty, policy.isConfirmed, policy.accountDID == accountDID else { return [] }
    let muted = mutedWords.filter { ($0.expiresAt ?? .distantFuture) > now }
    var seen = Set<String>()
    var result: [TrendingWidgetSnapshot.Topic] = []
    for trend in trends {
      let display = trend.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
      let title = display.isEmpty ? trend.topic.trimmingCharacters(in: .whitespacesAndNewlines) : display
      guard !title.isEmpty, let uri = TrendingTopicPreviewPolicy.feedURI(for: trend.link),
        !muted.contains(where: { TrendingTopicPresentation.matchesMutedText($0.value, topic: trend) }),
        trend.actors.allSatisfy({ actor in
          let view = policy.decide(profile: actor).ui(.contentList)
          return !view.filter && !view.blur && actor.viewer?.muted != true
            && actor.viewer?.blockedBy != true && actor.viewer?.blocking == nil
            && actor.viewer?.blockingByList == nil && actor.viewer?.mutedByList == nil
        }),
        seen.insert(uri.uriString()).inserted
      else { continue }
      let summary = TrendingTopicPresentation.description(for: trend).map { String($0.prefix(240)) }
      result.append(.init(title: String(title.prefix(100)), summary: summary, feedURI: uri.uriString()))
      if result.count == TrendingWidgetSnapshot.maxTopics { break }
    }
    return result
  }
}

#if os(iOS)
  /// Observes the account's existing list. Only an installed widget can initiate a
  /// request. Network replies reach the widget only via the cache's validated stores.
  @MainActor
  final class TrendingWidgetExporter {
    private let defaults = AppGroupConstants.sharedDefaults
    private weak var state: AppState?
    private var listObserver: UUID?
    private var generation = UUID()
    private var installed = false

    func activate(accountDID: String) {
      disconnect()
      guard let active = AppStateManager.shared.lifecycle.appState, active.userDID == accountDID else {
        clear()
        return
      }
      state = active
      let lists = active.trendingTopicMediaStore.lists
      listObserver = lists.addObserver(owner: self) { [weak self] owner in
        guard self?.state?.userDID == owner else { return }
        self?.refresh(allowRequest: false)
      }
      lists.onHardInvalidation = { [weak self] in self?.clear() }
      observeSettings()
      refresh()
    }

    func configurationsChanged(installed: Bool) {
      self.installed = installed
      refresh()
    }

    func signedOut(_ did: String) {
      if state?.userDID == did {
        disconnect()
        clear()
      } else if storedSnapshot()?.accountDID == did {
        clear()
      }
    }

    private func disconnect() {
      generation = UUID()
      if let listObserver { state?.trendingTopicMediaStore.lists.removeObserver(listObserver) }
      state?.trendingTopicMediaStore.lists.onHardInvalidation = nil
      listObserver = nil
      state = nil
    }

    private func observeSettings() {
      guard let state else { return }
      let token = generation
      withObservationTracking {
        _ = state.appSettings.showTrendingTopics
        _ = AppStateManager.shared.lifecycle.isAuthenticated
        _ = try? state.preferencesManager.confirmedFeedFilterPreferences()?.mutedWords
      } onChange: { [weak self] in
        Task { @MainActor in
          guard let self, self.generation == token else { return }
          self.observeSettings()
          self.refresh()
        }
      }
    }

    func refresh(allowRequest: Bool = true) {
      guard let state, case .authenticated(let active) = AppStateManager.shared.lifecycle,
        active === state, !state.isAccountSwitchSuspended, state.appSettings.showTrendingTopics,
        state.ageAccess.allows(.generalContent), state.moderationPolicy.isConfirmed,
        state.moderationPolicy.accountDID == state.userDID,
        let preferences = try? state.preferencesManager.confirmedFeedFilterPreferences(),
        preferences.accountDID == state.userDID
      else {
        clear()
        return
      }

      let owner = state.userDID
      let cache = state.trendingTopicMediaStore.cachedTrends(for: owner)
      guard let cache, cache.isFresh else {
        clear()
        guard allowRequest, installed, let client = state.atProtoClient else { return }
        Task { @MainActor [weak self, weak state] in
          guard let state, self?.state === state, self?.installed == true,
            state.appSettings.showTrendingTopics, !state.isAccountSwitchSuspended,
            state.ageAccess.allows(.generalContent)
          else { return }
          _ = try? await TrendingFeedContent.fetchTopics(appState: state, client: client)
        }
        return
      }

      let topics = TrendingWidgetTopics.make(
        from: cache.trends, accountDID: owner, policy: state.moderationPolicy,
        mutedWords: preferences.mutedWords, now: Date())
      let snapshot = TrendingWidgetSnapshot(accountDID: owner, fetchedAt: cache.fetchedAt, topics: topics)
      // The shared encoder stores dates to the second. Repeated list or policy events
      // with unchanged content need no WidgetKit refresh.
      if let previous = storedSnapshot(), previous.accountDID == owner, previous.topics == topics,
        abs(previous.fetchedAt.timeIntervalSince(cache.fetchedAt)) < 1
      {
        return
      }
      guard let data = SharedIPCSerialization.encode(snapshot, context: "TrendingWidgetExporter") else {
        clear()
        return
      }
      guard let defaults, defaults.data(forKey: TrendingWidgetSnapshot.key) != data else { return }
      defaults.set(data, forKey: TrendingWidgetSnapshot.key)
      WidgetCenter.shared.reloadTimelines(ofKind: TrendingWidgetSnapshot.kind)
    }

    private func storedSnapshot() -> TrendingWidgetSnapshot? {
      guard let data = defaults?.data(forKey: TrendingWidgetSnapshot.key) else { return nil }
      return SharedIPCSerialization.decode(TrendingWidgetSnapshot.self, from: data, context: "TrendingWidgetExporter")
    }

    private func clear() {
      guard let defaults, defaults.object(forKey: TrendingWidgetSnapshot.key) != nil else { return }
      defaults.removeObject(forKey: TrendingWidgetSnapshot.key)
      WidgetCenter.shared.reloadTimelines(ofKind: TrendingWidgetSnapshot.kind)
    }
  }
#endif
