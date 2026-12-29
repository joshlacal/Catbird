import Foundation
import OSLog
import Observation
import Petrel
import SwiftUI

extension StarterPackLandingView {
  // MARK: - Actions

  func handleDismiss() {
    if appStateManager.lifecycle.isAuthenticated {
      confirmation.cancel()
    } else {
      confirmation.abandon(flowID: flowID, manager: .shared)
    }
    if let onDismiss {
      onDismiss()
    } else {
      dismiss()
    }
  }

  func joinStarterPackAction() {
    guard let pack = starterPack else { return }
    confirmAndPresentAuth(for: pack, entryIntent: .signup, target: .signup)
  }

  func signinWithPackAction() {
    guard let pack = starterPack else { return }
    confirmAndPresentAuth(for: pack, entryIntent: .existingAccountLogin, target: .login)
  }

  func signupWithoutPackAction() {
    confirmation.continueWithoutPack(manager: .shared)
    logger.info("Cleared pending starter pack context; proceeding to standard signup")
    presentAuthFlow(.signup)
  }

  private func makePendingContext(
    for pack: AppBskyGraphDefs.StarterPackView,
    entryIntent: StarterPackEntryIntent,
    confirmedMemberDIDs: [String]
  ) -> StarterPackPendingContext {
    let packName: String? = {
      if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self),
        !starterpack.name.isEmpty
      {
        return starterpack.name
      }
      return nil
    }()

    let curatedFeedURIs: [String]? = pack.feeds.map { feeds in
      feeds
        .map { $0.uri.uriString() }
        .filter { !excludedFeedURIs.contains($0) }
    }

    return StarterPackPendingContext(
      flowID: flowID,
      uri: pack.uri.uriString(),
      cid: pack.cid.string,
      name: packName,
      creatorDID: pack.creator.did.didString(),
      listUri: pack.list?.uri.uriString(),
      feedUris: curatedFeedURIs,
      entryIntent: entryIntent,
      excludedMemberDIDs: nil,
      selectedMemberDIDs: confirmedMemberDIDs,
      selectedMemberCount: confirmedMemberDIDs.count
    )
  }

  private func confirmAndPresentAuth(
    for pack: AppBskyGraphDefs.StarterPackView,
    entryIntent: StarterPackEntryIntent,
    target: PendingAuthSheet
  ) {
    guard !isConfirmingSelection else { return }
    if let confirmedMemberDIDs = memberCuration.confirmedMemberDIDs {
      saveContextAndPresentAuth(
        for: pack,
        entryIntent: entryIntent,
        target: target,
        confirmedMemberDIDs: confirmedMemberDIDs
      )
      return
    }

    confirmation.start(flowID: flowID, manager: .shared) {
      await self.fetchRemainingMemberPages(for: pack)
    } onConfirmed: {
      guard let confirmedMemberDIDs = self.memberCuration.confirmedMemberDIDs else { return }
      self.saveContextAndPresentAuth(
        for: pack,
        entryIntent: entryIntent,
        target: target,
        confirmedMemberDIDs: confirmedMemberDIDs
      )
    }
  }

  private func saveContextAndPresentAuth(
    for pack: AppBskyGraphDefs.StarterPackView,
    entryIntent: StarterPackEntryIntent,
    target: PendingAuthSheet,
    confirmedMemberDIDs: [String]
  ) {
    guard StarterPackOnboardingManager.shared.joinAccountDID == nil else { return }
    let pending = makePendingContext(
      for: pack,
      entryIntent: entryIntent,
      confirmedMemberDIDs: confirmedMemberDIDs
    )
    StarterPackOnboardingManager.shared.setPendingContext(pending)
    logger.info(
      "Saved pending starter pack context (\(entryIntent.rawValue)): \(pack.uri.uriString()) (flow: \(self.flowID.uuidString), members: \(confirmedMemberDIDs.count))"
    )
    presentAuthFlow(target)
  }

  private func presentAuthFlow(_ target: PendingAuthSheet) {
    if acceptedAgreementVersion >= CommunityStandards.agreementVersion {
      CommunityStandards.recordAcceptanceBeforeSignIn()
      activeSheet = .login(target)
    } else {
      activeSheet = .communityStandards(next: target)
    }
  }

  // MARK: - Data Fetching

  private var isCurrentPackRequest: Bool {
    !Task.isCancelled && StarterPackOnboardingManager.shared.activeFlowID == flowID
  }

  func fetchStarterPack() async {
    isLoading = true
    errorMessage = nil

    do {
      let unauthClient = await ATProtoClient(baseURL: URL(string: "https://public.api.bsky.app")!)
      let params = AppBskyGraphGetStarterPack.Parameters(starterPack: starterPackURI)
      let (code, output) = try await unauthClient.app.bsky.graph.getStarterPack(input: params)

      guard code == 200, let packData = output else {
        await MainActor.run {
          self.isLoading = false
          self.errorMessage = String(
            localized: "This starter pack is unavailable or may have been deleted.",
            comment: "Error shown when a starter pack link cannot be found."
          )
          if self.isCurrentPackRequest { StarterPackOnboardingManager.shared.dismissLanding(flowID: self.flowID) }
        }
        return
      }

      let resolvedCuration = await loadInitialMemberCuration(
        client: unauthClient,
        list: packData.starterPack.list
      )

      await MainActor.run {
        self.starterPack = packData.starterPack
        self.memberCuration = resolvedCuration
        self.excludedFeedURIs = []
        self.expandedMemberDIDs = []
        self.expandedFeedURIs = []
        self.isLoading = false
      }
    } catch {
      await MainActor.run {
        self.logger.error("Failed to fetch starter pack: \(error)")
        self.errorMessage = String(
          localized: "Couldn’t load this starter pack. Check your connection and try again.",
          comment: "Error shown when loading a starter pack fails due to a network error."
        )
        self.isLoading = false
        if self.isCurrentPackRequest { StarterPackOnboardingManager.shared.dismissLanding(flowID: self.flowID) }
      }
    }
  }

  func retryInitialMembersLoad() async {
    guard let list = starterPack?.list, !isLoadingMoreMembers else { return }
    await MainActor.run { isLoadingMoreMembers = true }
    let unauthClient = await ATProtoClient(baseURL: URL(string: "https://public.api.bsky.app")!)
    let reloaded = await loadInitialMemberCuration(client: unauthClient, list: list)
    await MainActor.run {
      memberCuration = reloaded
      isLoadingMoreMembers = false
    }
  }

  func loadNextMemberPage() async {
    guard let listUri = starterPack?.list?.uri,
      let cursor = memberCuration.nextCursor,
      !isLoadingMoreMembers
    else {
      return
    }
    await MainActor.run { isLoadingMoreMembers = true }
    let unauthClient = await ATProtoClient(baseURL: URL(string: "https://public.api.bsky.app")!)
    let pageResult = await fetchMemberPage(
      client: unauthClient,
      listUri: listUri,
      limit: Self.memberPageSize,
      cursor: cursor
    )
    await MainActor.run {
      isLoadingMoreMembers = false
      if let listData = pageResult {
        memberCuration.appendPage(
          items: listData.items,
          requestedCursor: cursor,
          nextCursor: listData.cursor
        )
      } else {
        memberCuration.markPageLoadFailed(
          message: String(
            localized: "Couldn’t load the remaining accounts. Try again.",
            comment: "Error shown when fetching another page of starter pack accounts fails."
          )
        )
      }
    }
  }

  private func fetchRemainingMemberPages(for pack: AppBskyGraphDefs.StarterPackView) async -> Bool {
    guard let listUri = pack.list?.uri else { return true }
    let unauthClient = await ATProtoClient(baseURL: URL(string: "https://public.api.bsky.app")!)

    while let cursor = memberCuration.nextCursor {
      guard isCurrentPackRequest else { return false }
      let page = await fetchMemberPage(client: unauthClient, listUri: listUri, limit: 100, cursor: cursor)
      guard isCurrentPackRequest else { return false }
      guard let listData = page else {
        memberCuration.markPageLoadFailed(
          message: String(
            localized: "Couldn’t load the remaining accounts to confirm your selection. Try again.",
            comment: "Error when confirming a starter pack fails to load remaining member pages."
          )
        )
        return false
      }
      memberCuration.appendPage(
        items: listData.items,
        requestedCursor: cursor,
        nextCursor: listData.cursor
      )
    }
    return true
  }

  private func loadInitialMemberCuration(
    client: ATProtoClient,
    list: AppBskyGraphDefs.ListViewBasic?
  ) async -> StarterPackMemberCuration {
    var curation = StarterPackMemberCuration()
    guard let list else {
      curation.applyInitialPage(items: [], nextCursor: nil, reportedTotalCount: 0)
      return curation
    }
    if let listData = await fetchMemberPage(
      client: client,
      listUri: list.uri,
      limit: Self.memberPageSize,
      cursor: nil
    ) {
      curation.applyInitialPage(
        items: listData.items,
        nextCursor: listData.cursor,
        reportedTotalCount: list.listItemCount
      )
    } else {
      curation.markMembersUnavailable(message: StarterPackMemberCuration.unavailableMembersDefaultMessage)
    }
    return curation
  }

  private func fetchMemberPage(
    client: ATProtoClient,
    listUri: ATProtocolURI,
    limit: Int,
    cursor: String?
  ) async -> AppBskyGraphGetList.Output? {
    do {
      let params = AppBskyGraphGetList.Parameters(list: listUri, limit: limit, cursor: cursor)
      let (code, output) = try await client.app.bsky.graph.getList(input: params)
      guard (200...299).contains(code), let output else { return nil }
      return output
    } catch {
      logger.error("Failed to fetch starter pack member page: \(error)")
      return nil
    }
  }
}

/// Each tap owns a separate task, even when the same landing sheet is used again.
@MainActor
@Observable
final class StarterPackConfirmation {
  private(set) var task: Task<Void, Never>?

  func start(
    flowID: UUID,
    manager: StarterPackOnboardingManager,
    load: @escaping @MainActor () async -> Bool,
    onConfirmed: @escaping @MainActor () -> Void
  ) {
    guard task == nil, manager.joinAccountDID == nil else { return }
    manager.activateLanding(flowID: flowID)
    task = Task { @MainActor in
      guard !Task.isCancelled else { return }
      let loaded = await load()
      // A cancelled request must leave a subsequent attempt's progress and selection alone.
      guard !Task.isCancelled else { return }
      self.task = nil
      guard loaded, manager.activeFlowID == flowID, manager.joinAccountDID == nil else { return }
      onConfirmed()
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
  }

  func abandon(flowID: UUID, manager: StarterPackOnboardingManager) {
    cancel()
    manager.dismissLanding(flowID: flowID)
  }

  /// Signup is shared by all windows, so no unbound selection may follow this choice into the new account.
  func continueWithoutPack(manager: StarterPackOnboardingManager) {
    cancel()
    guard manager.joinAccountDID == nil else { return }
    manager.clearPendingContext()
  }
}
