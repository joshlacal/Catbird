import Foundation
import Petrel
import PetrelCatbird

/// Keep only the choices the viewer reviewed. A source that explicitly no
/// longer exists cannot supply even a previously displayed name or avatar.
@MainActor
struct CommunityReviewSources {
  typealias Target = CommunityReviewTarget
  enum Purpose {
    case review
    case profile
    case confirmation
  }

  struct Origin {
    let communityID: Int?
    let followSources: [String: Int]
    let feedSources: [String: Int]

    func sourceID(_ target: Target) -> Int? {
      if let communityID { return communityID }
      switch target {
      case .follow(let did): return followSources[did]
      case .pin(let uri): return feedSources[uri]
      }
    }
  }
  private(set) var permitted = Set<Target>()
  private(set) var unavailable = Set<Target>()

  static func resolve(
    _ targets: [Target], sourceID: (Target) -> Int?, purpose: Purpose = .review,
    checkCatalog: () async throws -> Void,
    fetch: (Int) async throws -> Set<Target>
  ) async throws -> Self {
    var result = Self()
    var grouped: [Int: Set<Target>] = [:]
    for target in targets {
      if let source = sourceID(target) {
        grouped[source, default: []].insert(target)
      } else if case .pin = target {
        result.permitted.insert(target)
      } else {
        result.unavailable.insert(target)
      }
    }
    if !result.permitted.isEmpty { try await checkCatalog() }
    for (source, requested) in grouped {
      guard source >= 0 else {
        result.unavailable.formUnion(requested)
        continue
      }
      do {
        let current = try await fetch(source)
        result.permitted.formUnion(requested.intersection(current))
        // A receipt can confirm a follow after its suggestion drops out of
        // the slice. That relationship cannot authorize a new profile link.
        for removed in requested.subtracting(current) {
          if purpose == .profile { result.unavailable.insert(removed) }
          if case .pin = removed { result.unavailable.insert(removed) }
        }
      } catch CommunityResolutionError.notFound {
        // A plain HTTP 404 can mean the gateway is unavailable. Only the
        // intelligence service's explicit missing-community response is final.
        result.unavailable.formUnion(requested)
      }
    }
    return result
  }
}

extension CommunityReviewEligibility {
  static func person(
    _ did: String, profiles: [HydratedRecommendedProfile], failed: Bool, permitted: Bool
  ) -> Self {
    guard !failed else { return .unknown }
    guard let person = profiles.first(where: { $0.did == did }), !person.isBlockedOrMuted else {
      return .unavailable
    }
    if person.alreadyFollowing { return .alreadySatisfied }
    return permitted ? .ready : .unavailable
  }

  static func pin(intent: FeedLibraryPendingStore.Intent?, serverPinned: Bool?) -> Self {
    if intent == .removed || intent == .unpinned { return .unavailable }
    if serverPinned == true { return .alreadySatisfied }
    if intent == .pinned { return .pendingSync }
    return serverPinned == nil ? .unknown : .ready
  }
}

extension CommunityReviewDependencies {
  static func isRateLimit(_ error: Error) -> Bool {
    if case CatbirdIntelligenceError.invalidResponse(429) = error { return true }
    return UserFacingError.kind(of: error) == .rateLimited
  }

  static func follow(_ did: String, using graph: GraphManager) async throws -> CommunityReviewStatus {
    do {
      return try await graph.follow(did: did) ? .confirmed : .checking
    } catch GraphError.clientNotInitialized {
      return .failed
    } catch let error as any HTTPStatusCarrying where [400, 401, 403, 422].contains(error.httpStatusCode) {
      // Petrel throws the service's error on non-2xx. The graph override
      // instead returns an HTTP status. Both indicate a definitive rejection.
      return .failed
    }
  }

  /// Offline fixtures and public-only clients never open a real profile.
  static func isLive(
    service: any CatbirdIntelligenceServicing, appState: AppState, viewerDID: String
  ) -> Bool {
    guard let live = service as? LiveCatbirdIntelligenceService, live.matches(viewer: appState) else {
      return false
    }
    return AppStateManager.shared.lifecycle.appState === appState && appState.userDID == viewerDID
      && !appState.isAccountSwitchSuspended && !appState.isTransitioningAccounts
      && appState.ageAccess.allows(.generalContent)
  }

  static func live(
    appState: AppState,
    service: any CatbirdIntelligenceServicing,
    communityID: Int? = nil,
    followSources: [String: Int] = [:],
    feedSources: [String: Int] = [:],
    recoverySources: Set<Int> = [], identity: CommunityReviewIdentity,
    purpose: CommunityReviewSources.Purpose = .review
  ) -> Self {
    let origin = CommunityReviewSources.Origin(
      communityID: communityID, followSources: followSources, feedSources: feedSources)
    let account = CommunityReviewAccount(
      state: appState, service: service, origin: origin, identity: identity)
    return Self(
      accountDID: appState.userDID,
      isCurrent: { account.isCurrent },
      inspect: { try await account.inspect($0, catalogVersion: $1, purpose: purpose) },
      submit: { try await account.submit($0, stillCurrent: $1) },
      receipts: CommunityReviewReceiptStore(), identity: identity,
      sourceID: origin.sourceID,
      recoverySources: purpose == .review ? (communityID.map { Set([$0]) } ?? recoverySources) : [],
      confirmOmittedFollows: { try await account.confirmFollows($0, catalogVersion: $1) })
  }
}

/// Hold the same account-work barrier used for preference edits. A switch
/// cannot move the shared client's credentials while an effect is in flight.
@MainActor
private final class CommunityReviewAccount {
  typealias Target = CommunityReviewTarget
  typealias Eligibility = CommunityReviewEligibility

  private weak var state: AppState?
  private let accountDID: String
  private let client: ATProtoClient
  private let service: any CatbirdIntelligenceServicing
  private let origin: CommunityReviewSources.Origin
  private let identity: CommunityReviewIdentity?
  private var approval: (target: Target, revision: CommunityVisibility.Revision)?

  init(
    state: AppState, service: any CatbirdIntelligenceServicing,
    origin: CommunityReviewSources.Origin, identity: CommunityReviewIdentity? = nil
  ) {
    self.state = state
    self.client = state.client
    self.accountDID = state.userDID
    self.service = service
    self.origin = origin
    self.identity = identity
  }

  var isCurrent: Bool {
    guard let state, state.atProtoClient === client else { return false }
    return CommunityReviewDependencies.isLive(service: service, appState: state, viewerDID: accountDID)
  }

  private func check() throws {
    try Task.checkCancellation()
    guard isCurrent else { throw CommunityReviewContextError.accountChanged }
  }

  private func withAccount<Value>(
    _ body: @escaping @MainActor (AppState) async throws -> Value
  ) async throws -> Value {
    guard let state else { throw CommunityReviewContextError.accountChanged }
    return try await state.performSettingsAccountOperation {
      try self.check()
      guard try await self.client.getDid() == self.accountDID else {
        throw CommunityReviewContextError.accountChanged
      }
      try self.check()
      let value = try await body(state)
      try self.check()
      return value
    }
  }

  /// Read the receipt's original sources. Never acquire write approval for a
  /// person missing from the current chooser, even if they can be followed.
  func confirmFollows(_ sources: [String: Int], catalogVersion: String) async throws -> Set<String> {
    try check()
    guard let state else { throw CommunityReviewContextError.accountChanged }
    let reader = CommunityReviewAccount(
      state: state, service: service,
      origin: .init(communityID: nil, followSources: sources, feedSources: [:]))
    let checks = try await reader.inspect(
      sources.keys.sorted().map(Target.follow), catalogVersion: catalogVersion, purpose: .confirmation)
    try check()
    return Set(sources.keys.filter { checks[.follow($0)] == .alreadySatisfied })
  }

  func inspect(
    _ targets: [Target], catalogVersion: String, purpose: CommunityReviewSources.Purpose
  ) async throws -> [Target: Eligibility] {
    approval = nil
    return try await withAccount { state in
      let revision = CommunityVisibility.revision(for: state)
      let sources = try await self.currentRecommendations(targets, catalogVersion: catalogVersion, purpose: purpose)
      try self.check()
      let candidates = targets.filter { !sources.unavailable.contains($0) }
      guard !candidates.isEmpty else {
        return Dictionary(uniqueKeysWithValues: sources.unavailable.map { ($0, Eligibility.unavailable) })
      }
      let dids = candidates.compactMap { target -> DID? in
        guard case .follow(let raw) = target, raw != self.accountDID,
          let did = try? DID(didString: raw), did.didString() == raw
        else { return nil }
        return did
      }
      let feeds = candidates.compactMap { target -> ATProtocolURI? in
        guard case .pin(let raw) = target else { return nil }
        return Self.feed(raw)
      }
      let resolved = try await CommunityVisibility.recheck(
        dids: dids, feedURIs: feeds, service: self.service)
      try self.check()
      let pinned: Set<String>?
      do {
        pinned = feeds.isEmpty ? nil : try await self.serverPins()
      } catch let error where !CommunityReviewDependencies.isRateLimit(error) {
        pinned = nil
      }
      try self.check()
      guard revision == CommunityVisibility.revision(for: state) else { return [:] }
      let checks = targets.reduce(into: [Target: Eligibility]()) { result, target in
        guard !sources.unavailable.contains(target) else {
          result[target] = .unavailable
          return
        }
        result[target] = self.eligibility(
          target, permitted: sources.permitted.contains(target), resolved: resolved, pinned: pinned, purpose: purpose)
      }
      if purpose == .review, targets.count == 1, let first = targets.first, checks[first] == .ready {
        self.approval = (first, revision)
      }
      return checks
    }
  }

  /// Detail choices must still be offered by that community. Setup can combine
  /// suggestions from several communities with independent topic and Discover feeds.
  private func currentRecommendations(
    _ targets: [Target], catalogVersion: String, purpose: CommunityReviewSources.Purpose
  ) async throws -> CommunityReviewSources {
    try await CommunityReviewSources.resolve(
      targets, sourceID: origin.sourceID, purpose: purpose,
      checkCatalog: {
        let catalog = try await self.service.listCommunities(
          query: nil, macroCategory: nil, sceneSlug: nil, limit: 1, cursor: nil)
        guard catalog.catalogVersion == catalogVersion else { throw CommunityReviewContextError.catalogChanged }
      },
      fetch: { source in
        try self.check()
        let output = try await self.service.getCommunity(communityId: source)
        guard output.catalogVersion == catalogVersion, output.community.communityId == source else {
          throw CommunityReviewContextError.catalogChanged
        }
        let members = output.members.map { Target.follow($0.did.didString()) }
        let feeds = output.community.feedGeneratorUris.map { Target.pin($0.uriString()) }
        return Set(members + feeds)
      }
    )
  }

  private func eligibility(
    _ target: Target, permitted: Bool, resolved: CommunityVisibility.Resolved, pinned: Set<String>?,
    purpose: CommunityReviewSources.Purpose = .review
  ) -> Eligibility {
    let status: Eligibility
    switch target {
    case .follow(let did):
      status = .person(did, profiles: resolved.people, failed: resolved.peopleFailed, permitted: permitted)
    case .pin(let uri):
      guard !resolved.feedsFailed else { return .unknown }
      guard permitted, resolved.feeds.contains(where: { $0.uri == uri }) else { return .unavailable }
      status = .pin(intent: pendingIntent(uri), serverPinned: pinned?.contains(uri))
    }
    if purpose == .confirmation { return status }
    return identity?.validate(status, target: target, permitted: permitted, resolved: resolved, purpose: purpose)
      ?? .unavailable
  }

  private static func feed(_ raw: String) -> ATProtocolURI? {
    guard let uri = try? ATProtocolURI(uriString: raw), uri.uriString() == raw,
      CommunityVisibility.record(uri, collection: "app.bsky.feed.generator"),
      (try? DID(didString: uri.authority)) != nil
    else { return nil }
    return uri
  }

  private func pendingIntent(_ uri: String) -> FeedLibraryPendingStore.Intent? {
    FeedLibraryPendingStore().entries(accountDID: accountDID).first { $0.uri == uri }?.intent
  }

  /// The library's local snapshot includes pending sync. Only a server read
  /// confirms an actual pin. Match the preferences manager's V2 precedence.
  private func serverPins() async throws -> Set<String> {
    let response = try await client.getPreferencesCancellably()
    guard (200..<300).contains(response.responseCode), let output = response.data else {
      throw CatbirdIntelligenceError.invalidResponse(response.responseCode)
    }
    var legacy = Set<String>()
    var current: Set<String>?
    for item in output.preferences.items {
      switch item {
      case .savedFeedsPref(let value):
        legacy = Set(value.pinned.map { $0.uriString() })
      case .savedFeedsPrefV2(let value):
        current = Set(value.items.filter(\.pinned).map(\.value))
      default:
        break
      }
    }
    return current ?? legacy
  }

  func submit(
    _ target: Target, stillCurrent: @escaping @MainActor () -> Bool
  ) async throws -> CommunityReviewStatus {
    guard let approval, approval.target == target else { return .pending }
    self.approval = nil
    return try await withAccount { state in
      let mayDispatch = { @MainActor in
        approval.revision == CommunityVisibility.revision(for: state) && stillCurrent()
      }
      switch target {
      case .follow(let did):
        return try await self.submitFollow(did, state: state, mayDispatch: mayDispatch)
      case .pin(let raw):
        return try await self.submitPin(raw, state: state, mayDispatch: mayDispatch)
      }
    }
  }

  private func submitFollow(
    _ did: String, state: AppState, mayDispatch: @MainActor () -> Bool
  ) async throws -> CommunityReviewStatus {
    guard let actor = try? DID(didString: did), actor.didString() == did else { return .unavailable }
    let resolved = try await CommunityVisibility.recheck(dids: [actor], feedURIs: [], service: service)
    try check()
    guard mayDispatch() else { return .pending }
    switch eligibility(.follow(did), permitted: true, resolved: resolved, pinned: nil) {
    case .unknown, .pendingSync: return .pending
    case .unavailable: return .unavailable
    case .alreadySatisfied: return .alreadySatisfied
    case .ready: break
    }
    return try await CommunityReviewDependencies.follow(did, using: state.graphManager)
  }

  private func submitPin(
    _ raw: String, state: AppState, mayDispatch: @MainActor () -> Bool
  ) async throws -> CommunityReviewStatus {
    guard let uri = Self.feed(raw), state.feedLibraryActions.accountDID == accountDID else { return .unavailable }
    // A stale local pin would make add() a no-op indefinitely. Refresh only
    // this conflict, preserving pending library intents and every other feed.
    let localPin = try state.preferencesManager.getLocalPreferences()?.pinnedFeeds.contains(raw) == true
    if localPin, pendingIntent(raw) == nil {
      _ = try await state.preferencesManager.refreshSettingsPreferences(expectedAccountDID: accountDID)
      try check()
    }
    guard mayDispatch() else { return .pending }
    let intent = pendingIntent(raw)
    if intent == .removed || intent == .unpinned { return .unavailable }
    if intent == .pinned { return .pendingSync }
    do {
      _ = try await state.feedLibraryActions.add(uri, to: .pinned)
    } catch FeedLibraryActionError.pendingSync {
      return .pendingSync
    }
    return .checking
  }
}
