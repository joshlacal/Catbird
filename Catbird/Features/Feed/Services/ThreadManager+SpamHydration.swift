import Foundation
import Petrel

extension ThreadManager {
  func cancelAllSpamHydrationTasks() {
    threadSpamHydrationTask?.cancel()
    threadSpamHydrationTask = nil
    hiddenRepliesSpamHydrationTask?.cancel()
    hiddenRepliesSpamHydrationTask = nil
    parentsSpamHydrationTask?.cancel()
    parentsSpamHydrationTask = nil
  }

  func cachedThreadSpamLabels(
    for items: [AppBskyUnspeccedGetPostThreadV2.ThreadItem]
  ) async -> CatbirdSpamLabelHydrator.CachedBatchLookup {
    let authorDIDs = items.compactMap { item -> String? in
      guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else { return nil }
      return itemPost.post.author.did.didString()
    }
    guard !authorDIDs.isEmpty else {
      return CatbirdSpamLabelHydrator.CachedBatchLookup(labelsByDID: [:], missingDIDs: [])
    }
    return await CatbirdSpamLabelHydrator.shared.cachedBatchLookup(for: authorDIDs)
  }

  func cachedOtherThreadSpamLabels(
    for items: [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem]
  ) async -> CatbirdSpamLabelHydrator.CachedBatchLookup {
    let authorDIDs = items.compactMap { item -> String? in
      guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else { return nil }
      return itemPost.post.author.did.didString()
    }
    guard !authorDIDs.isEmpty else {
      return CatbirdSpamLabelHydrator.CachedBatchLookup(labelsByDID: [:], missingDIDs: [])
    }
    return await CatbirdSpamLabelHydrator.shared.cachedBatchLookup(for: authorDIDs)
  }

  @MainActor
  func scheduleThreadSpamHydration(
    for missingDIDs: [String],
    client: ATProtoClient,
    generation: UInt64
  ) {
    threadSpamHydrationTask?.cancel()
    threadSpamHydrationTask = Task { @MainActor [weak self] in
      let labelsByDID = await CatbirdSpamLabelHydrator.shared.getSpamLabels(
        dids: missingDIDs,
        client: client
      )
      guard let self, !Task.isCancelled, self.circleGeneration == generation, !labelsByDID.isEmpty else {
        return
      }
      self.applyBackgroundThreadSpamLabels(labelsByDID)
    }
  }

  @MainActor
  func scheduleHiddenRepliesSpamHydration(
    for missingDIDs: [String],
    client: ATProtoClient,
    generation: UInt64
  ) {
    hiddenRepliesSpamHydrationTask?.cancel()
    hiddenRepliesSpamHydrationTask = Task { @MainActor [weak self] in
      let labelsByDID = await CatbirdSpamLabelHydrator.shared.getSpamLabels(
        dids: missingDIDs,
        client: client
      )
      guard let self, !Task.isCancelled, self.circleGeneration == generation, !labelsByDID.isEmpty else {
        return
      }
      if let patched = CatbirdSpamLabelHydrator.patchOtherThreadItems(
        self.hiddenReplies,
        labelsByDID: labelsByDID
      ) {
        self.hiddenReplies = patched
      }
    }
  }

  @MainActor
  func scheduleParentsSpamHydration(
    for missingDIDs: [String],
    client: ATProtoClient,
    generation: UInt64
  ) {
    parentsSpamHydrationTask?.cancel()
    parentsSpamHydrationTask = Task { @MainActor [weak self] in
      let labelsByDID = await CatbirdSpamLabelHydrator.shared.getSpamLabels(
        dids: missingDIDs,
        client: client
      )
      guard let self, !Task.isCancelled, self.circleGeneration == generation, !labelsByDID.isEmpty else {
        return
      }
      self.applyBackgroundThreadSpamLabels(labelsByDID)
    }
  }

  @MainActor
  private func applyBackgroundThreadSpamLabels(
    _ labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) {
    guard let currentData = self.threadData else { return }
    guard
      let patchedThread = CatbirdSpamLabelHydrator.patchThreadItems(
        currentData.thread,
        labelsByDID: labelsByDID
      )
    else {
      return
    }
    self.threadData = AppBskyUnspeccedGetPostThreadV2.Output(
      thread: patchedThread,
      threadgate: currentData.threadgate,
      hasOtherReplies: currentData.hasOtherReplies
    )
  }
}
