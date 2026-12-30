import Foundation
import OSLog
import Petrel
import SwiftUI

/// Distinguishes new-account sign-up from existing-account sign-in when arriving from a starter pack link.
enum StarterPackEntryIntent: String, Codable, Sendable, Equatable {
    case signup
    case existingAccountLogin
}

/// Represents a pending starter pack join context captured before or during sign-up or sign-in.
struct StarterPackPendingContext: Codable, Sendable, Equatable {
    let flowID: UUID
    let uri: String
    let cid: String
    let name: String?
    let creatorDID: String?
    let listUri: String?
    let feedUris: [String]?
  let excludedMemberDIDs: Set<String>?
  let selectedMemberCount: Int?
    let entryIntent: StarterPackEntryIntent
    
    var displayTitle: String {
        if let name, !name.isEmpty {
            return name
        }
        return String(localized: "Starter Pack", comment: "Fallback title for a Bluesky Starter Pack.")
    }

  /// Human-readable summary of the user's curated starter-pack selection for sign-in banners.
  var curatedSelectionSummary: String? {
    guard let selectedMemberCount else { return nil }
    let selectedFeedCount = feedUris?.count ?? 0
    if selectedMemberCount > 0 && selectedFeedCount > 0 {
      let peopleSummary = Self.localizedPeopleCount(selectedMemberCount)
      let feedsSummary = Self.localizedFeedCount(selectedFeedCount)
      return String(
        localized: "\(peopleSummary) · \(feedsSummary)",
        comment: "Curated starter pack summary combining selected people and feeds counts."
      )
    } else if selectedMemberCount > 0 {
      return Self.localizedPeopleCount(selectedMemberCount)
    } else if selectedFeedCount > 0 {
      return Self.localizedFeedCount(selectedFeedCount)
    }
    return nil
  }

  private static func localizedPeopleCount(_ count: Int) -> String {
    if count == 1 {
      return String(
        localized: "1 person",
        comment: "Curated starter pack selection summary for one selected person."
      )
    }
    return String(
      localized: "\(count) people",
      comment: "Curated starter pack selection summary showing count of selected people."
    )
  }

  private static func localizedFeedCount(_ count: Int) -> String {
    if count == 1 {
      return String(
        localized: "1 feed",
        comment: "Curated starter pack selection summary for one selected feed."
      )
    }
    return String(
      localized: "\(count) feeds",
      comment: "Curated starter pack selection summary showing count of selected feeds."
    )
  }

  init(
    flowID: UUID = UUID(),
    uri: String,
    cid: String,
    name: String? = nil,
    creatorDID: String? = nil,
    listUri: String? = nil,
    feedUris: [String]? = nil,
    excludedMemberDIDs: Set<String>? = nil,
    selectedMemberCount: Int? = nil,
    entryIntent: StarterPackEntryIntent = .signup
  ) {
    self.flowID = flowID
    self.uri = uri
    self.cid = cid
    self.name = name
    self.creatorDID = creatorDID
    self.listUri = listUri
    self.feedUris = feedUris
    self.excludedMemberDIDs = excludedMemberDIDs
    self.selectedMemberCount = selectedMemberCount
    self.entryIntent = entryIntent
  }
    
    enum CodingKeys: String, CodingKey {
        case flowID
        case uri
        case cid
        case name
        case creatorDID
        case listUri
        case feedUris
    case excludedMemberDIDs
    case selectedMemberCount
        case entryIntent
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.flowID = try container.decodeIfPresent(UUID.self, forKey: .flowID) ?? UUID()
        self.uri = try container.decode(String.self, forKey: .uri)
        self.cid = try container.decode(String.self, forKey: .cid)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.creatorDID = try container.decodeIfPresent(String.self, forKey: .creatorDID)
        self.listUri = try container.decodeIfPresent(String.self, forKey: .listUri)
        self.feedUris = try container.decodeIfPresent([String].self, forKey: .feedUris)
    self.excludedMemberDIDs = try container.decodeIfPresent(Set<String>.self, forKey: .excludedMemberDIDs)
    self.selectedMemberCount = try container.decodeIfPresent(Int.self, forKey: .selectedMemberCount)
        self.entryIntent = try container.decodeIfPresent(StarterPackEntryIntent.self, forKey: .entryIntent) ?? .signup
    }
}

/// Result of finalising starter pack onboarding
struct StarterPackFinalizationResult: Sendable, Equatable {
    let followedCount: Int
    let pinnedFeedsCount: Int
    let updatedProfile: Bool
    
    init(followedCount: Int, pinnedFeedsCount: Int, updatedProfile: Bool) {
        self.followedCount = followedCount
        self.pinnedFeedsCount = pinnedFeedsCount
        self.updatedProfile = updatedProfile
    }
}

/// Observable lifecycle state for an active starter pack join flow scoped to a flow ID and account DID.
enum StarterPackJoinStatus: Sendable, Equatable {
    case idle
    case finalizing(flowID: UUID, accountDID: String, packTitle: String)
    case succeeded(flowID: UUID, accountDID: String, packTitle: String, result: StarterPackFinalizationResult)
    case failed(flowID: UUID, accountDID: String, packTitle: String, message: String, retryContext: StarterPackPendingContext)
    
    var flowID: UUID? {
        switch self {
        case .idle:
            return nil
        case .finalizing(let flowID, _, _),
             .succeeded(let flowID, _, _, _),
             .failed(let flowID, _, _, _, _):
            return flowID
        }
    }
    
    var accountDID: String? {
        switch self {
        case .idle:
            return nil
        case .finalizing(_, let accountDID, _),
             .succeeded(_, let accountDID, _, _),
             .failed(_, let accountDID, _, _, _):
            return accountDID
        }
    }
    
    func matches(flowID: UUID?, accountDID: String) -> Bool {
        guard let statusFlowID = self.flowID,
              let statusAccountDID = self.accountDID,
              let flowID else {
            return false
        }
        return statusFlowID == flowID && statusAccountDID == accountDID
    }
}

/// Manages pending starter pack onboarding context and post-auth finalization.
/// Main-actor isolated: finalization and the auth observer both change its state.
@MainActor
@Observable
final class StarterPackOnboardingManager {
    static let shared = StarterPackOnboardingManager()
    
    private let logger = Logger(subsystem: "blue.catbird", category: "StarterPackOnboarding")
    private let storageKey = "blue.catbird.pendingStarterPackContext"
    private let defaults: UserDefaults
    
    private(set) var activeFlowID: UUID?
    private(set) var isFinalizing: Bool = false
    private(set) var activeFinalizationTask: Task<StarterPackFinalizationResult, Error>?
    private(set) var storedResult: StarterPackFinalizationResult?
    private(set) var storedError: String?
    private(set) var status: StarterPackJoinStatus = .idle
    var pendingContext: StarterPackPendingContext? {
        didSet {
            saveToStorage()
        }
    }
    
    @ObservationIgnored private var activeFinalizationAccountDID: String?
    @ObservationIgnored private var authObserverTask: Task<Void, Never>?
    
    init(defaults: UserDefaults = .standard, observeAuthChanges: Bool = true) {
        self.defaults = defaults
        loadFromStorage()
        if observeAuthChanges {
            startAuthObservation()
        }
    }
    
    deinit {
        authObserverTask?.cancel()
    }
    
    private func loadFromStorage() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        do {
            let decoder = JSONDecoder()
            let decoded = try decoder.decode(StarterPackPendingContext.self, from: data)
            self.pendingContext = decoded
            self.activeFlowID = decoded.flowID
            logger.debug("Loaded pending starter pack context: \(decoded.uri), flowID: \(decoded.flowID.uuidString)")
        } catch {
            logger.error("Failed to decode pending starter pack context: \(error)")
            defaults.removeObject(forKey: storageKey)
        }
    }
    
    private func saveToStorage() {
        if let pendingContext {
            do {
                let encoder = JSONEncoder()
                let data = try encoder.encode(pendingContext)
                defaults.set(data, forKey: storageKey)
                logger.debug("Saved pending starter pack context: \(pendingContext.uri)")
            } catch {
                logger.error("Failed to encode pending starter pack context: \(error)")
            }
        } else {
            defaults.removeObject(forKey: storageKey)
            logger.debug("Cleared pending starter pack context from storage")
        }
    }
    
    func setActiveFlowID(_ flowID: UUID?) {
        self.activeFlowID = flowID
    }
    
    func setPendingContext(_ context: StarterPackPendingContext) {
        self.activeFlowID = context.flowID
        self.pendingContext = context
        resetStoredState()
    }
    
    func clearPendingContext() {
        self.activeFlowID = nil
        self.pendingContext = nil
        resetStoredState()
    }
    
    func resetStoredState() {
        self.storedResult = nil
        self.storedError = nil
        self.status = .idle
        self.activeFinalizationAccountDID = nil
        self.activeFinalizationTask?.cancel()
        self.activeFinalizationTask = nil
    }
    
    /// Cancels any in-flight finalization and clears visible status when the signed-in account changes.
    func handleAccountSwitch(to newDID: String?) {
        let shouldResetTask = activeFinalizationTask != nil && activeFinalizationAccountDID != newDID
        let shouldResetStatus = status != .idle && status.accountDID != newDID
        if shouldResetTask || shouldResetStatus || newDID == nil {
            resetStoredState()
        }
    }
    
    /// Dismisses the current observable status banner. When dismissing a failure, also clears the matching pending context.
    func dismissStatus(for flowID: UUID? = nil) {
        guard flowID == nil || status.flowID == flowID else { return }
        if case .failed(_, _, _, _, let retryContext) = status,
           pendingContext?.flowID == retryContext.flowID {
            pendingContext = nil
            if activeFlowID == retryContext.flowID {
                activeFlowID = nil
            }
        }
        storedResult = nil
        storedError = nil
        status = .idle
    }
    
    /// Resets the stored result and cancels a running finalization whenever the signed-in
    /// account changes. `.shared` is often first used after launch has signed in, so the
    /// observer starts from the account signed in now, not from nil: otherwise the first
    /// sign-out (nil after nil) would keep the previous account's result and finalization.
    /// The current state is read and the stream subscribed together on the main actor, where
    /// AuthenticationManager.updateState runs, so no change falls between them.
    private func startAuthObservation() {
        let authentication = AppStateManager.shared.authentication
        let states = authentication.stateChanges
        let initialDID = authentication.state.userDID
        authObserverTask = Task { @MainActor [weak self] in
            var lastDID = initialDID
            for await state in states {
                guard !Task.isCancelled, let self else { return }
                let currentDID = state.userDID
                if currentDID != lastDID {
                    lastDID = currentDID
                    self.handleAccountSwitch(to: currentDID)
                }
            }
        }
    }
    
    static func completionToastMessage(for result: StarterPackFinalizationResult, packTitle: String) -> String {
        String(
            localized: "Joined \(packTitle) · Followed \(result.followedCount) accounts, pinned \(result.pinnedFeedsCount) feeds.",
            comment: "Toast message shown when starter pack join finishes in the background."
        )
    }
    
    static func userFacingFailureMessage(for error: Error) -> String {
        UserFacingError.message(
            for: error,
            action: String(
                localized: "follow everyone in this starter pack",
                comment: "Action phrase in error message when starter pack finalization fails."
            )
        ) ?? String(
            localized: "Couldn’t follow everyone in this starter pack. Try again.",
            comment: "Fallback error message when starter pack finalization fails."
        )
    }
    
    /// Pure policy guarding public `joinedViaStarterPack` profile attribution.
    /// Attribution is only stamped for new accounts that signed up via a starter pack link.
    static func shouldStampJoinedViaStarterPack(
        entryIntent: StarterPackEntryIntent,
        existingJoinedViaStarterPack: ComAtprotoRepoStrongRef?,
        profileCreatedAt: Date?,
        now: Date = Date()
    ) -> Bool {
        guard entryIntent == .signup, existingJoinedViaStarterPack == nil else {
            return false
        }
        return profileCreatedAt.map { now.timeIntervalSince($0) < 24 * 60 * 60 } ?? false
    }

  /// Filters starter pack members for post-auth bulk follow, excluding ineligible accounts and any DIDs
  /// deselected by the user during pre-auth starter pack curation.
  static func filterFinalizationMembers(
    _ members: [AppBskyGraphDefs.ListItemView],
    currentAccountDID: String,
    excludedMemberDIDs: Set<String>?
  ) -> [AppBskyGraphDefs.ListItemView] {
    let eligible = StarterPackService.shared.filterEligibleMembers(
      members,
      currentAccountDID: currentAccountDID
    )
    guard let excluded = excludedMemberDIDs, !excluded.isEmpty else {
      return eligible
    }
    return eligible.filter { !excluded.contains($0.subject.did.didString()) }
  }
    
    /// Starts background starter pack finalization and surfaces observable status, confirmation toasts, and retryable errors.
    func startCoordinatedFinalization(
        client: ATProtoClient,
        appState: AppState,
        context: StarterPackPendingContext
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.finalizeStarterPackOnboarding(
                client: client,
                appState: appState,
                context: context
            )
        }
    }
    
    /// Finalizes starter pack join post-authentication by bulk following members and pinning feeds.
    /// Idempotent and recoverable: pendingContext is cleared only after every required mutation succeeds.
    @MainActor
    func finalizeStarterPackOnboarding(
        client: ATProtoClient,
        appState: AppState,
        context: StarterPackPendingContext
    ) async throws -> StarterPackFinalizationResult {
        let accountDID = appState.userDID
        return try await finalize(
            context: context,
            accountDID: accountDID,
            operation: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.performFinalization(client: client, appState: appState, context: context)
            },
            onSuccess: { result, packTitle in
                guard appState.userDID == accountDID, !appState.onboardingManager.showWelcomeSheet else { return }
                appState.toastManager.show(
                    ToastItem(
                        message: Self.completionToastMessage(for: result, packTitle: packTitle),
                        icon: "checkmark.circle.fill",
                        duration: 4.0
                    )
                )
            }
        )
    }
    
    @MainActor
    func finalize(
        context: StarterPackPendingContext,
        accountDID: String,
        operation: @escaping @MainActor () async throws -> StarterPackFinalizationResult,
        onSuccess: (@MainActor (StarterPackFinalizationResult, String) -> Void)? = nil
    ) async throws -> StarterPackFinalizationResult {
        // Reuse in-flight finalization task if one is already running for this flow and account
        if let existingTask = activeFinalizationTask,
           activeFlowID == context.flowID,
           activeFinalizationAccountDID == accountDID {
            return try await existingTask.value
        }
        
        let packTitle = context.displayTitle
        self.activeFlowID = context.flowID
        self.activeFinalizationAccountDID = accountDID
        self.storedError = nil
        self.status = .finalizing(flowID: context.flowID, accountDID: accountDID, packTitle: packTitle)
        
        let task = Task<StarterPackFinalizationResult, Error> { @MainActor in
            do {
                let result = try await operation()
                guard !Task.isCancelled, self.activeFinalizationAccountDID == accountDID else {
                    throw CancellationError()
                }
                self.pendingContext = nil
                self.storedResult = result
                self.storedError = nil
                self.status = .succeeded(
                    flowID: context.flowID,
                    accountDID: accountDID,
                    packTitle: packTitle,
                    result: result
                )
                self.activeFinalizationTask = nil
                self.activeFinalizationAccountDID = nil
                onSuccess?(result, packTitle)
                return result
            } catch {
                if self.activeFinalizationAccountDID == accountDID {
                    self.activeFinalizationTask = nil
                    self.activeFinalizationAccountDID = nil
                }
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                let message = Self.userFacingFailureMessage(for: error)
                self.storedError = message
                self.status = .failed(
                    flowID: context.flowID,
                    accountDID: accountDID,
                    packTitle: packTitle,
                    message: message,
                    retryContext: context
                )
                self.logger.error("Failed starter pack finalization for \(context.uri): \(error)")
                throw error
            }
        }
        self.activeFinalizationTask = task
        return try await task.value
    }
    
    @MainActor
    private func performFinalization(
        client: ATProtoClient,
        appState: AppState,
        context: StarterPackPendingContext
    ) async throws -> StarterPackFinalizationResult {
        // 0. Validate that pending context and active flow token match to prevent stale/canceled context execution
        guard let currentPending = pendingContext, currentPending.flowID == context.flowID else {
            logger.warning("Stale or mismatched starter pack context flowID: \(context.flowID.uuidString), current: \(self.pendingContext?.flowID.uuidString ?? "none")")
            throw NSError(
                domain: "StarterPackOnboarding",
                code: 409,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Starter pack onboarding context is stale or invalid", comment: "Error when a pending starter pack join context is no longer valid.")]
            )
        }
        
        guard !isFinalizing else {
            logger.warning("Starter pack onboarding finalization already in progress for flow: \(context.flowID.uuidString)")
            throw NSError(
                domain: "StarterPackOnboarding",
                code: 429,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Starter pack onboarding is already in progress", comment: "Error when starter pack finalization is already running.")]
            )
        }
        
        isFinalizing = true
        defer {
            isFinalizing = false
        }
        
        logger.info("Finalizing starter pack onboarding for pack: \(context.uri) (flow: \(context.flowID.uuidString))")
        
        guard let starterPackURI = try? ATProtocolURI(uriString: context.uri),
              let starterPackCID = try? CIDString(cidString: context.cid) else {
            logger.error("Invalid starter pack URI or CID in pending context")
            throw NSError(
                domain: "StarterPackOnboarding",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid starter pack reference", comment: "Error when starter pack URI or CID is malformed.")]
            )
        }
        
        let strongRef = ComAtprotoRepoStrongRef(uri: starterPackURI, cid: starterPackCID)
        
        // 1 & 2: Fetch members and feed URIs (skip getStarterPack if listUri is already cached)
        var memberItems: [AppBskyGraphDefs.ListItemView] = []
        var feedURIs: [String] = []
        
        if let listUriStr = context.listUri, let listUri = try? ATProtocolURI(uriString: listUriStr) {
            memberItems = try await StarterPackService.shared.fetchAllMembers(
                client: client,
                listUri: listUri
            )
            feedURIs = context.feedUris ?? []
        } else {
            let getPackParams = AppBskyGraphGetStarterPack.Parameters(starterPack: starterPackURI)
            let (packCode, packData) = try await client.app.bsky.graph.getStarterPack(input: getPackParams)
            
            guard packCode == 200, let packView = packData?.starterPack else {
                logger.error("Failed to fetch starter pack details: HTTP \(packCode)")
                throw NSError(
                    domain: "StarterPackOnboarding",
                    code: packCode,
                    userInfo: [NSLocalizedDescriptionKey: "Starter pack unavailable (HTTP \(packCode))"]
                )
            }
            
            if let listUri = packView.list?.uri {
                memberItems = try await StarterPackService.shared.fetchAllMembers(
                    client: client,
                    listUri: listUri
                )
            }
      feedURIs = context.feedUris ?? packView.feeds?.map { $0.uri.uriString() } ?? []
        }
        
        // 3. Overlap preference pin sync (not a repo write) with bulk follow repo operations
        async let pinFeedsTask: Int = {
            guard !feedURIs.isEmpty else { return 0 }
            let prefs = try await appState.preferencesManager.getPreferences()
            var currentPinned = prefs.pinnedFeeds
            var addedCount = 0
            for feedURI in feedURIs {
                if !currentPinned.contains(feedURI) {
                    currentPinned.append(feedURI)
                    addedCount += 1
                }
            }
            if addedCount > 0 {
                try await appState.preferencesManager.setPinnedFeeds(currentPinned)
            }
            return addedCount
        }()
        
        // 4. Bulk follow members with via strong reference using StarterPackService (idempotent)
        var followedCount = 0
        if !memberItems.isEmpty {
      let eligible = Self.filterFinalizationMembers(
                memberItems,
        currentAccountDID: appState.userDID,
        excludedMemberDIDs: context.excludedMemberDIDs
            )
            let dids = eligible.map { $0.subject.did }
            if !dids.isEmpty {
                followedCount = try await StarterPackService.shared.bulkFollow(
                    client: client,
                    dids: dids,
                    via: strongRef,
                    accountDID: appState.userDID
                )
            }
        }
        // 5. Update profile with joinedViaStarterPack (new sign-ups only; never stamp existing accounts)
        var updatedProfile = false
        if context.entryIntent == .signup {
            let getRecordParams = ComAtprotoRepoGetRecord.Parameters(
                repo: try ATIdentifier(string: appState.userDID),
                collection: AppBskyActorProfile.typeNSID,
                rkey: RecordKey.selfKey
            )
            let (getRecordCode, getRecordOutput) = try await client.com.atproto.repo.getRecord(input: getRecordParams)
            
            if getRecordCode == 200, let existingRecord = getRecordOutput,
               let profile = existingRecord.value.decoded(AppBskyActorProfile.self) {
                // Attribution is public, so only stamp profiles created in this sign-up, never
                // an existing account that signed in from a starter pack link.
                if Self.shouldStampJoinedViaStarterPack(
                    entryIntent: context.entryIntent,
                    existingJoinedViaStarterPack: profile.joinedViaStarterPack,
                    profileCreatedAt: profile.createdAt?.date
                ) {
                    let updated = AppBskyActorProfile(
                        displayName: profile.displayName,
                        description: profile.description,
                        pronouns: profile.pronouns,
                        website: profile.website,
                        avatar: profile.avatar,
                        banner: profile.banner,
                        labels: profile.labels,
                        joinedViaStarterPack: strongRef,
                        pinnedPost: profile.pinnedPost,
            links: profile.links,
            createdAt: profile.createdAt,
            extraFields: profile.extraFields
                    )
                    let putRecordInput = ComAtprotoRepoPutRecord.Input(
                        repo: try ATIdentifier(string: appState.userDID),
                        collection: AppBskyActorProfile.typeNSID,
                        rkey: RecordKey.selfKey,
                        record: ATProtocolUnknown.record(updated),
                        swapRecord: existingRecord.cid.map { .value($0) }
                    )
                    let (putCode, _) = try await client.com.atproto.repo.putRecord(input: putRecordInput)
                    guard putCode >= 200 && putCode < 300 else {
                        logger.error("Failed to update profile joinedViaStarterPack: HTTP \(putCode)")
                        throw NSError(
                            domain: "StarterPackOnboarding",
                            code: putCode,
                            userInfo: [NSLocalizedDescriptionKey: "Failed to update profile with starter pack attribution (HTTP \(putCode))"]
                        )
                    }
                    updatedProfile = true
                }
            } else if getRecordCode == 404 || getRecordOutput == nil {
                // Profile record does not exist yet (e.g. brand new account). Create it.
                let newProfile = AppBskyActorProfile(
                    displayName: nil,
                    description: nil,
                    pronouns: nil,
                    website: nil,
                    avatar: nil,
                    banner: nil,
                    labels: nil,
                    joinedViaStarterPack: strongRef,
                    pinnedPost: nil,
                    createdAt: ATProtocolDate(date: Date())
                )
                let putRecordInput = ComAtprotoRepoPutRecord.Input(
                    repo: try ATIdentifier(string: appState.userDID),
                    collection: AppBskyActorProfile.typeNSID,
                    rkey: RecordKey.selfKey,
                    record: ATProtocolUnknown.record(newProfile)
                )
                let (putCode, _) = try await client.com.atproto.repo.putRecord(input: putRecordInput)
                guard putCode >= 200 && putCode < 300 else {
                    logger.error("Failed to create profile with joinedViaStarterPack: HTTP \(putCode)")
                    throw NSError(
                        domain: "StarterPackOnboarding",
                        code: putCode,
                        userInfo: [NSLocalizedDescriptionKey: "Failed to create profile with starter pack attribution (HTTP \(putCode))"]
                    )
                }
                updatedProfile = true
            } else {
                logger.error("Failed to fetch profile for starter pack update: HTTP \(getRecordCode)")
                throw NSError(
                    domain: "StarterPackOnboarding",
                    code: getRecordCode,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to fetch profile record (HTTP \(getRecordCode))"]
                )
            }
        }
        
        // 6. Wait for feed pinning before completing
        let pinnedFeedsCount = try await pinFeedsTask
        
        logger.info("Starter pack onboarding finalization completed: followed \(followedCount) members, pinned \(pinnedFeedsCount) feeds")
        return StarterPackFinalizationResult(
            followedCount: followedCount,
            pinnedFeedsCount: pinnedFeedsCount,
            updatedProfile: updatedProfile
        )
    }
}
