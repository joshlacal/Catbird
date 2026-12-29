import Foundation
import OSLog
import Petrel
import SwiftUI

extension StarterPackLandingView {
  // MARK: - Actions

  func handleDismiss() {
    if !appStateManager.lifecycle.isAuthenticated {
      StarterPackOnboardingManager.shared.clearPendingContext()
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
    StarterPackOnboardingManager.shared.clearPendingContext()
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

    isConfirmingSelection = true
    Task {
      let loadedAll = await fetchRemainingMemberPages(for: pack)
      await MainActor.run {
        isConfirmingSelection = false
        guard loadedAll, let confirmedMemberDIDs = memberCuration.confirmedMemberDIDs else {
          return
        }
        saveContextAndPresentAuth(
          for: pack,
          entryIntent: entryIntent,
          target: target,
          confirmedMemberDIDs: confirmedMemberDIDs
        )
      }
    }
  }

  private func saveContextAndPresentAuth(
    for pack: AppBskyGraphDefs.StarterPackView,
    entryIntent: StarterPackEntryIntent,
    target: PendingAuthSheet,
    confirmedMemberDIDs: [String]
  ) {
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
          StarterPackOnboardingManager.shared.clearPendingContext()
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
        StarterPackOnboardingManager.shared.clearPendingContext()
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

    while let cursor = await MainActor.run(body: { memberCuration.nextCursor }) {
      guard let listData = await fetchMemberPage(client: unauthClient, listUri: listUri, limit: 100, cursor: cursor)
      else {
        await MainActor.run {
          memberCuration.markPageLoadFailed(
            message: String(
              localized: "Couldn’t load the remaining accounts to confirm your selection. Try again.",
              comment: "Error when confirming a starter pack fails to load remaining member pages."
            )
          )
        }
        return false
      }
      await MainActor.run {
        memberCuration.appendPage(
          items: listData.items,
          requestedCursor: cursor,
          nextCursor: listData.cursor
        )
      }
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
