import Foundation
import Petrel

extension NotificationsViewModel {
  func cancelSpamHydrationTasks() {
    for task in spamHydrationTasks.values {
      task.cancel()
    }
    spamHydrationTasks.removeAll()
  }

  /// Awaits all currently scheduled background spam hydration tasks (used by unit tests).
  func waitForSpamHydration() async {
    while !spamHydrationTasks.isEmpty {
      let pending = Array(spamHydrationTasks.values)
      for task in pending {
        await task.value
      }
    }
  }

  func lookupCachedSpamLabels(
    for dids: [String]
  ) async -> CatbirdSpamLabelHydrator.CachedBatchLookup {
    guard !dids.isEmpty else {
      return CatbirdSpamLabelHydrator.CachedBatchLookup(labelsByDID: [:], missingDIDs: [])
    }
    if spamLabelFetcher != nil {
      return CatbirdSpamLabelHydrator.CachedBatchLookup(
        labelsByDID: [:],
        missingDIDs: CatbirdSpamLabelHydrator.normalizedUniqueDIDs(dids)
      )
    }
    guard pageLoader == nil, client != nil else {
      return CatbirdSpamLabelHydrator.CachedBatchLookup(labelsByDID: [:], missingDIDs: [])
    }
    return await CatbirdSpamLabelHydrator.shared.cachedBatchLookup(for: dids)
  }

  func scheduleBackgroundSpamHydration(
    for missingDIDs: [String],
    generation: Int,
    filter: NotificationFilter
  ) {
    guard !missingDIDs.isEmpty else { return }
    let taskID = UUID()
    let fetcher = spamLabelFetcher
    let client = self.client
    let hasCustomPageLoader = pageLoader != nil
    let task = Task { @MainActor [weak self] in
      let labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
      if let fetcher {
        labelsByDID = await fetcher(missingDIDs)
      } else if !hasCustomPageLoader, let client {
        labelsByDID = await CatbirdSpamLabelHydrator.shared.getSpamLabels(
          dids: missingDIDs,
          client: client
        )
      } else {
        labelsByDID = [:]
      }

      guard let self else { return }
      self.spamHydrationTasks.removeValue(forKey: taskID)
      guard !Task.isCancelled,
        self.fetchGeneration == generation,
        self.currentFilter == filter,
        !labelsByDID.isEmpty
      else {
        return
      }
      if let patched = Self.patchGroupedNotifications(
        self.unfilteredGroupedNotifications,
        labelsByDID: labelsByDID
      ) {
        self.unfilteredGroupedNotifications = patched
      }
    }
    spamHydrationTasks[taskID] = task
  }

  /// Returns an updated copy of `groups` only when at least one notification author,
  /// subject post author, or parent post author gained spam labels; returns `nil` otherwise.
  nonisolated static func patchGroupedNotifications(
    _ groups: [GroupedNotification],
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> [GroupedNotification]? {
    guard !labelsByDID.isEmpty else { return nil }
    var didChange = false
    let patched = groups.map { group -> GroupedNotification in
      let hydratedNotifications = CatbirdSpamLabelHydrator.hydrateNotifications(
        group.notifications,
        labelsByDID: labelsByDID
      )
      let notificationsChanged = zip(group.notifications, hydratedNotifications).contains {
        $0.author.labels?.count != $1.author.labels?.count
      }
      let hydratedSubject = group.subjectPost.map {
        CatbirdSpamLabelHydrator.hydratePost($0, labelsByDID: labelsByDID)
      }
      let subjectChanged =
        hydratedSubject?.author.labels?.count != group.subjectPost?.author.labels?.count
      let hydratedParent = group.parentPost.map {
        CatbirdSpamLabelHydrator.hydratePost($0, labelsByDID: labelsByDID)
      }
      let parentChanged =
        hydratedParent?.author.labels?.count != group.parentPost?.author.labels?.count

      guard notificationsChanged || subjectChanged || parentChanged else {
        return group
      }
      didChange = true
      return GroupedNotification(
        id: group.id,
        type: group.type,
        notifications: hydratedNotifications,
        subjectPost: hydratedSubject,
        parentPost: hydratedParent,
        pageNumber: group.pageNumber,
        relatedPostURIs: group.relatedPostURIs,
        reportedCount: group.reportedCount
      )
    }
    return didChange ? patched : nil
  }
}
