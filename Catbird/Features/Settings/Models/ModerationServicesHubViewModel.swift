import CatbirdShared
import Foundation
import Observation
import Petrel

/// Observable state and network coordinator for `LabelerSettingsView`.
@MainActor
@Observable
final class ModerationServicesHubViewModel {
  var labelers: [AppBskyLabelerDefs.LabelerViewDetailed] = []
  var catbirdLabeler: AppBskyLabelerDefs.LabelerViewDetailed?
  var unavailable: [DID] = []
  var subscribedDIDs: [String] = []
  var suggestions: [AppBskyLabelerDefs.LabelerViewDetailed] = []
  var isLoadingSuggestions = false
  var suggestionsError: String?

  var searchText = ""
  var search = PickerSearch<AppBskyLabelerDefs.LabelerViewDetailed>()
  var isLookingUpDirect = false
  var directLookupResult: AppBskyLabelerDefs.LabelerViewDetailed?
  var directLookupError: String?

  var isLoading = true
  var isSaving = false
  var isUpdatingCatbirdAntiSpam = false
  var subscribingDIDs: Set<String> = []
  var hasConfirmedPreferences = false
  var hasLoadedOnce = false
  var errorMessage: String?
  var actionError: String?

  struct ConfirmedAddition {
    let version: UInt64
    let labeler: AppBskyLabelerDefs.LabelerViewDetailed
  }

  @ObservationIgnored var request = UUID()
  @ObservationIgnored var accountEpoch = UUID()
  @ObservationIgnored var activeCatbirdToggleToken: UUID?
  @ObservationIgnored var subscribingTokens: [String: UUID] = [:]
  @ObservationIgnored var activeRemovalToken: UUID?
  @ObservationIgnored var mutationVersion: UInt64 = 0
  @ObservationIgnored var confirmedAdditions: [String: ConfirmedAddition] = [:]
  @ObservationIgnored var confirmedRemovals: [String: UInt64] = [:]
  @ObservationIgnored private var suggestionsRequest = UUID()
  @ObservationIgnored private var directLookupRequest = UUID()
  @ObservationIgnored private var loadedAccountDID: String?

  var blueskyLabeler: AppBskyLabelerDefs.LabelerViewDetailed? {
    labelers.first { Self.isDefault($0) }
  }

  var thirdPartyLabelers: [AppBskyLabelerDefs.LabelerViewDetailed] {
    labelers.filter { !Self.isDefault($0) && !Self.isCatbirdAntiSpam($0) }
  }

  var visibleSuggestions: [AppBskyLabelerDefs.LabelerViewDetailed] {
    ModerationServicesHub.visibleSuggestions(from: suggestions, excluding: Set(subscribedDIDs))
  }

  var directLookupCandidate: ModerationServicesHub.DirectLookupKind? {
    ModerationServicesHub.directLookupKind(for: searchText)
  }

  var shouldShowDirectLookupRow: Bool {
    guard let candidate = directLookupCandidate else { return false }
    if let directLookupResult, matchesCandidate(directLookupResult, candidate: candidate) { return false }
    if case .found(let items) = search.phase,
      items.contains(where: { matchesCandidate($0, candidate: candidate) })
    {
      return false
    }
    return true
  }

  static func isDefault(_ labeler: AppBskyLabelerDefs.LabelerViewDetailed) -> Bool {
    labeler.creator.did.didString() == ModerationPrefs.blueskyModerationDID
  }

  static func isCatbirdAntiSpam(_ labeler: AppBskyLabelerDefs.LabelerViewDetailed) -> Bool {
    labeler.creator.did.didString() == AutomatedFunnelLabelPolicy.primaryLabelerDID
  }

  func catbirdAntiSpamEnabled(in appState: AppState) -> Bool {
    let notifMatches = appState.notificationManager.notificationAccountDID == appState.userDID
    let filterSpam = notifMatches && appState.notificationManager.preferences.filterSuspectedSpam
    let prefsMatches = appState.preferencesManager.accountDID == appState.userDID
    let includeInHeader = prefsMatches && appState.preferencesManager.includeCatbirdSpamLabelerInHeader
    let isSubscribed =
      (loadedAccountDID == nil || loadedAccountDID == appState.userDID)
      && subscribedDIDs.contains(AutomatedFunnelLabelPolicy.primaryLabelerDID)
    return filterSpam || includeInHeader || isSubscribed
  }

  func canToggleCatbirdAntiSpam(in appState: AppState) -> Bool {
    appState.notificationManager.notificationAccountDID == appState.userDID
      && appState.notificationManager.canEditNotificationPreferences
      && !isUpdatingCatbirdAntiSpam
  }

  func activeServiceCount(in appState: AppState) -> Int {
    ModerationServicesHub.activeServiceCount(
      subscribedDIDs: subscribedDIDs,
      catbirdAntiSpamEnabled: catbirdAntiSpamEnabled(in: appState)
    )
  }

  func isAtServiceLimit(in appState: AppState) -> Bool {
    activeServiceCount(in: appState) >= ModerationServicesHub.maxActiveServices
  }

  func searchMatchesContain(_ didString: String) -> Bool {
    if case .found(let items) = search.phase {
      return items.contains { $0.creator.did.didString() == didString }
    }
    return false
  }

  func resetForAccountChange() {
    accountEpoch = UUID()
    loadedAccountDID = nil
    request = UUID()
    suggestionsRequest = UUID()
    directLookupRequest = UUID()

    labelers = []
    catbirdLabeler = nil
    unavailable = []
    subscribedDIDs = []
    suggestions = []
    isLoadingSuggestions = false
    suggestionsError = nil

    search.reset()
    searchText = ""
    directLookupResult = nil
    directLookupError = nil
    isLookingUpDirect = false

    isLoading = false
    isSaving = false
    isUpdatingCatbirdAntiSpam = false
    subscribingDIDs.removeAll()
    activeCatbirdToggleToken = nil
    subscribingTokens.removeAll()
    activeRemovalToken = nil
    mutationVersion = 0
    confirmedAdditions.removeAll()
    confirmedRemovals.removeAll()

    hasConfirmedPreferences = false
    hasLoadedOnce = false
    errorMessage = nil
    actionError = nil
  }

  private func matchesCandidate(
    _ labeler: AppBskyLabelerDefs.LabelerViewDetailed,
    candidate: ModerationServicesHub.DirectLookupKind
  ) -> Bool {
    switch candidate {
    case .did(let did):
      return labeler.creator.did.didString().lowercased() == did.lowercased()
    case .handle(let handle):
      return labeler.creator.handle.description.lowercased() == handle
    }
  }
}

// MARK: - Loading & Search

extension ModerationServicesHubViewModel {
  func load(in appState: AppState) async {
    let account = appState.userDID
    if let loadedAccountDID, loadedAccountDID != account { resetForAccountChange() }
    let token = UUID()
    let epoch = accountEpoch
    let startMutationVersion = mutationVersion
    request = token
    loadedAccountDID = account
    let manager = appState.preferencesManager
    let client = appState.atProtoClient
    isLoading = true
    errorMessage = nil
    hasConfirmedPreferences = false
    defer { if request == token, accountEpoch == epoch { isLoading = false } }
    do {
      guard let client else { throw PreferencesManagerError.clientNotInitialized }
      async let notifRefresh: Void = appState.notificationManager.refreshNotificationPreferences(
        expectedAccountDID: account
      )
      let preferences = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
      _ = await notifRefresh
      var dids = [try DID(didString: ModerationPrefs.blueskyModerationDID)]
      for item in preferences.labelers where !dids.contains(item.did) { dids.append(item.did) }
      let bounded = Array(dids.prefix(ModerationServicesHub.maxActiveServices))
      let finishAccountIO = try manager.beginSettingsAccountIO()
      defer { finishAccountIO?() }
      let detailed = try await fetchDetailedLabelers(dids: bounded, client: client)
      guard request == token, accountEpoch == epoch, manager.accountDID == account,
        appState.userDID == account, appState.atProtoClient === client
      else { return }
      applyLoadedLabelers(
        bounded: bounded, detailed: detailed, preferencesLabelers: preferences.labelers.map(\.did),
        sinceMutationVersion: startMutationVersion
      )
      let resolvedCatbird = await resolveCatbirdLabeler(from: detailed, client: client)
      guard request == token, accountEpoch == epoch, appState.userDID == account else { return }
      catbirdLabeler = resolvedCatbird
      hasConfirmedPreferences = true
      hasLoadedOnce = true
    } catch {
      guard request == token, accountEpoch == epoch, manager.accountDID == account,
        appState.userDID == account
      else { return }
      errorMessage = UserFacingError.message(for: error, action: "load moderation services")
    }
  }

  private func applyLoadedLabelers(
    bounded: [DID],
    detailed: [AppBskyLabelerDefs.LabelerViewDetailed],
    preferencesLabelers: [DID],
    sinceMutationVersion: UInt64
  ) {
    var nextLabelers = bounded.compactMap { did in detailed.first { $0.creator.did == did } }
    var nextSubscribedDIDs = preferencesLabelers.map { $0.didString() }
    let returned = Set(nextLabelers.map { $0.creator.did })
    var nextUnavailable = preferencesLabelers.filter {
      !returned.contains($0) && $0.didString() != ModerationPrefs.blueskyModerationDID
    }
    for (didString, entry) in confirmedAdditions where entry.version > sinceMutationVersion {
      if !nextSubscribedDIDs.contains(didString) { nextSubscribedDIDs.append(didString) }
      if !nextLabelers.contains(where: { $0.creator.did.didString() == didString }) {
        nextLabelers.append(entry.labeler)
      }
      nextUnavailable.removeAll { $0.didString() == didString }
    }
    for (didString, version) in confirmedRemovals where version > sinceMutationVersion {
      nextSubscribedDIDs.removeAll { $0 == didString }
      nextLabelers.removeAll { $0.creator.did.didString() == didString }
      nextUnavailable.removeAll { $0.didString() == didString }
    }
    confirmedAdditions = confirmedAdditions.filter { $0.value.version > sinceMutationVersion }
    confirmedRemovals = confirmedRemovals.filter { $0.value > sinceMutationVersion }
    labelers = nextLabelers
    subscribedDIDs = nextSubscribedDIDs
    unavailable = nextUnavailable
  }

  func loadSuggestions(in appState: AppState) async {
    let token = UUID()
    suggestionsRequest = token
    let account = appState.userDID
    guard let client = appState.atProtoClient else { return }
    let starterDIDs = ModerationServicesHub.starterLabelerDIDs.compactMap { try? DID(didString: $0) }
    guard !starterDIDs.isEmpty else { return }
    isLoadingSuggestions = true
    suggestionsError = nil
    defer { if suggestionsRequest == token { isLoadingSuggestions = false } }
    do {
      let detailed = try await fetchDetailedLabelers(dids: starterDIDs, client: client)
      guard suggestionsRequest == token, appState.userDID == account,
        appState.atProtoClient === client
      else { return }
      suggestions = detailed
    } catch {
      guard suggestionsRequest == token, appState.userDID == account else { return }
      suggestionsError = UserFacingError.message(for: error, action: "load suggested services")
    }
  }

  func updateSearch(_ text: String, in appState: AppState) {
    directLookupResult = nil
    directLookupError = nil
    directLookupRequest = UUID()
    isLookingUpDirect = false
    let account = appState.userDID
    search.update(text) { [weak self] query in
      guard let self else { return [] }
      guard let client = appState.atProtoClient else { throw Petrel.NetworkError.authenticationRequired }
      let (code, response) = try await client.app.bsky.actor.searchActorsTypeahead(
        input: .init(q: query, limit: 25)
      )
      guard (200..<300).contains(code), let response else {
        throw Petrel.NetworkError.responseError(statusCode: code)
      }
      let candidates = ModerationServicesHub.filterLabelerActors(response.actors)
      let dids = Array(candidates.map(\.did).prefix(20))
      guard !dids.isEmpty else { return [] }
      let detailed = try await self.fetchDetailedLabelers(dids: dids, client: client)
      guard appState.userDID == account, appState.atProtoClient === client else {
        throw CancellationError()
      }
      return dids.compactMap { did in detailed.first { $0.creator.did == did } }
    }
  }

  func triggerDirectLookupIfEligible(in appState: AppState) {
    guard let candidate = directLookupCandidate, !isLookingUpDirect else { return }
    let token = UUID()
    directLookupRequest = token
    let account = appState.userDID
    let client = appState.atProtoClient
    isLookingUpDirect = true
    directLookupError = nil
    directLookupResult = nil
    Task { @MainActor in
      defer { if directLookupRequest == token { isLookingUpDirect = false } }
      await executeDirectLookup(candidate: candidate, token: token, account: account, client: client, in: appState)
    }
  }

  private func executeDirectLookup(
    candidate: ModerationServicesHub.DirectLookupKind,
    token: UUID,
    account: String,
    client: ATProtoClient?,
    in appState: AppState
  ) async {
    guard let client else {
      directLookupError = String(
        localized: "You’re signed out. Sign in and try again.",
        comment: "Error when user is signed out while looking up a moderation service."
      )
      return
    }
    do {
      let did = try await resolveDirectCandidate(candidate, client: client)
      let detailed = try await fetchDetailedLabelers(dids: [did], client: client)
      guard directLookupRequest == token, appState.userDID == account,
        appState.atProtoClient === client
      else { return }
      guard let found = detailed.first else {
        directLookupError = String(
          localized: "This account isn’t a moderation service.",
          comment: "Error when resolved account does not publish a moderation labeler service."
        )
        return
      }
      directLookupResult = found
    } catch {
      guard directLookupRequest == token, appState.userDID == account else { return }
      if UserFacingError.kind(of: error) == .other || UserFacingError.kind(of: error) == .notFound {
        directLookupError = String(
          localized: "Couldn’t find a moderation service with that handle.",
          comment: "Error when moderation service handle or DID cannot be resolved."
        )
      } else {
        directLookupError = UserFacingError.message(for: error, action: "look up this moderation service")
      }
    }
  }

  private func resolveDirectCandidate(
    _ candidate: ModerationServicesHub.DirectLookupKind,
    client: ATProtoClient
  ) async throws -> DID {
    switch candidate {
    case .did(let didString):
      return try DID(didString: didString)
    case .handle(let handleString):
      let handle = try Handle(handleString: handleString)
      let (code, output) = try await client.com.atproto.identity.resolveHandle(input: .init(handle: handle))
      guard code == 200, let output else { throw Petrel.NetworkError.responseError(statusCode: code) }
      return output.did
    }
  }

  private func resolveCatbirdLabeler(
    from detailed: [AppBskyLabelerDefs.LabelerViewDetailed],
    client: ATProtoClient
  ) async -> AppBskyLabelerDefs.LabelerViewDetailed? {
    if let existing = detailed.first(where: { Self.isCatbirdAntiSpam($0) }) { return existing }
    guard let catbirdDID = try? DID(didString: AutomatedFunnelLabelPolicy.primaryLabelerDID) else {
      return nil
    }
    return try? await fetchDetailedLabelers(dids: [catbirdDID], client: client).first
  }

  private func fetchDetailedLabelers(
    dids: [DID],
    client: ATProtoClient
  ) async throws -> [AppBskyLabelerDefs.LabelerViewDetailed] {
    guard !dids.isEmpty else { return [] }
    let (code, data) = try await client.app.bsky.labeler.getServices(input: .init(dids: dids, detailed: true))
    guard (200..<300).contains(code), let data else { throw PreferencesManagerError.invalidData }
    return data.views.compactMap { value -> AppBskyLabelerDefs.LabelerViewDetailed? in
      if case .appBskyLabelerDefsLabelerViewDetailed(let view) = value { return view }
      return nil
    }
  }
}
