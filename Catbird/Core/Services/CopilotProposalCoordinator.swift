import Foundation
import Petrel

enum CopilotProposalError: UserFacingDescribableError, Equatable, Sendable {
    case unsupported
    case failed
    case accountChanged
    case staleTarget
    case requiresDedicatedFlow
    case muteEndPassed

    var errorDescription: String? {
        switch self {
        case .unsupported:
            String(localized: "That proposed action is not enabled in Catbird yet.", comment: "Error when Ask Catbird proposes an unsupported action.")
        case .failed:
            String(localized: "Catbird could not complete the confirmed action.", comment: "Error when a confirmed Ask Catbird action fails.")
        case .accountChanged:
            String(localized: "The active account changed since this action was proposed.", comment: "Error when active account changed before confirming an Ask Catbird action.")
        case .staleTarget:
            String(localized: "The target of this action is no longer available in the current context.", comment: "Error when proposed action target changed.")
        case .requiresDedicatedFlow:
            String(localized: "This action requires a dedicated confirmation flow.", comment: "Error when proposed action requires its own sheet.")
        case .muteEndPassed:
            String(localized: "The time this mute was meant to end has already passed, so nothing was muted.", comment: "Error when an Ask Catbird timed mute is confirmed after its end time.")
        }
    }
}

struct CopilotPostViewerSnapshot: Sendable {
    let likeURI: ATProtocolURI?
    let repostURI: ATProtocolURI?
    let bookmarked: Bool
}

struct CopilotListMetadataSnapshot: Sendable {
    let purpose: AppBskyGraphDefs.ListPurpose
    let creatorDID: String
}

struct CopilotExistingMutedWord: Equatable, Sendable {
    let value: String
    let targets: [String]
    let actorTarget: String?
}

@MainActor
struct CopilotProposalExecutionEnvironment {
    var currentAccountDID: @MainActor () -> String
    var requireGeneralContentAccess: @MainActor () throws -> Void
    var isAccountSwitchSuspended: @MainActor () -> Bool = { false }

    var freshRelationshipState: (String) async throws -> (following: Bool, muted: Bool)
    var followActor: (String) async throws -> Bool
    var unfollowActor: (String) async throws -> Bool
    var muteActor: (String) async throws -> Bool
    var unmuteActor: (String) async throws -> Bool
    var muteThread: (ATProtocolURI) async throws -> Bool
    var unmuteThread: (ATProtocolURI) async throws -> Bool
    /// Sets when a mute ends on its own, or makes it last until unmuted when the date is `nil`.
    var setMuteEnd: @MainActor (TimedMute.Kind, String, Date?) -> Void = { _, _, _ in }
    var now: @MainActor () -> Date = { Date() }

    var fetchPostViewer: (ATProtocolURI) async throws -> CopilotPostViewerSnapshot
    var createLikeRecord: (ATProtocolURI, CIDString) async throws -> ATProtocolURI
    var deleteLikeRecord: (RecordKey) async throws -> Void
    var updateLikeShadow: (String, ATProtocolURI?) async -> Void
    var createRepostRecord: (ATProtocolURI, CIDString) async throws -> ATProtocolURI
    var deleteRepostRecord: (RecordKey) async throws -> Void
    var updateRepostShadow: (String, ATProtocolURI?) async -> Void
    var createBookmark: (ATProtocolURI, CIDString) async throws -> Void
    var deleteBookmark: (ATProtocolURI) async throws -> Void
    var setBookmarkedShadow: (String, Bool) async -> Void
    var isPostHidden: @MainActor (String) -> Bool
    var hidePost: (String) async -> Bool
    var unhidePost: (String) async -> Bool
    var notifyPostVisibilityChanged: @MainActor () -> Void

    var saveFeed: (String) async throws -> Void
    var unsaveFeed: (String) async throws -> Void
    var pinFeed: (String) async throws -> Void
    var unpinFeed: (String) async throws -> Void
    var fetchMutedWords: () async throws -> [CopilotExistingMutedWord]
    var addMutedWord: (String, [String], String?, Date?, String) async throws -> Void
    var fetchListMetadata: (ATProtocolURI) async throws -> CopilotListMetadataSnapshot
    var existingListItemURI: (String, String) async throws -> ATProtocolURI?
    var addMemberToList: (String, String) async throws -> Void
    var saveSmartFilter: (FeedFilterRule) async throws -> Void
    var removeSmartFilter: (UUID, String) async throws -> Void = { _, _ in }
    var setSmartFilterEnabled: (UUID, Bool, String) async throws -> Bool

    static func live(appState: AppState, expectedAccountDID: String) throws -> Self {
        guard !expectedAccountDID.isEmpty,
              !appState.isAccountSwitchSuspended,
              appState.userDID == expectedAccountDID else {
            throw CopilotProposalError.accountChanged
        }
        try appState.ageAccess.require(.generalContent)
        guard let client = appState.atProtoClient else {
            throw CopilotProposalError.failed
        }

        let currentDID: @MainActor () -> String = {
            guard appState.atProtoClient === client, !appState.isAccountSwitchSuspended else {
                return ""
            }
            return appState.userDID
        }

        return Self(
            currentAccountDID: currentDID,
            requireGeneralContentAccess: { try appState.ageAccess.require(.generalContent) },
            isAccountSwitchSuspended: { appState.isAccountSwitchSuspended },
            freshRelationshipState: { did in
                let state = try await appState.graphManager.freshRelationshipState(did: did)
                return (following: state.following, muted: state.muted)
            },
            followActor: { did in
                try await appState.follow(did: did)
            },
            unfollowActor: { did in
                try await appState.unfollow(did: did)
            },
            muteActor: { did in
                try await appState.graphManager.mute(did: did)
            },
            unmuteActor: { did in
                try await appState.graphManager.unmute(did: did)
            },
            muteThread: { uri in
                try await appState.graphManager.muteThread(threadRootUri: uri)
            },
            unmuteThread: { uri in
                try await appState.graphManager.unmuteThread(threadRootUri: uri)
            },
            setMuteEnd: { kind, subject, expiresAt in
                if let expiresAt {
                    appState.timedMuteManager.record(kind, subject: subject, expiresAt: expiresAt)
                } else {
                    appState.timedMuteManager.forget(kind, subject: subject)
                }
            },
            fetchPostViewer: { uri in
                let (code, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: [uri]))
                guard (200...299).contains(code), let post = output?.posts.first else {
                    throw CopilotProposalError.failed
                }
                return CopilotPostViewerSnapshot(
                    likeURI: post.viewer?.like,
                    repostURI: post.viewer?.repost,
                    bookmarked: post.viewer?.bookmarked == true
                )
            },
            createLikeRecord: { postURI, postCID in
                let record = AppBskyFeedLike(
                    subject: ComAtprotoRepoStrongRef(uri: postURI, cid: postCID),
                    createdAt: .init(date: Date()),
                    via: nil
                )
                let input = ComAtprotoRepoCreateRecord.Input(
                    repo: try ATIdentifier(string: expectedAccountDID),
                    collection: AppBskyFeedLike.typeNSID,
                    record: .record(record)
                )
                let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
                guard (200...299).contains(code), let created = data else {
                    throw CopilotProposalError.failed
                }
                return created.uri
            },
            deleteLikeRecord: { rkey in
                let input = ComAtprotoRepoDeleteRecord.Input(
                    repo: try ATIdentifier(string: expectedAccountDID),
                    collection: AppBskyFeedLike.typeNSID,
                    rkey: rkey
                )
                let code = try await client.com.atproto.repo.deleteRecord(input: input).responseCode
                guard (200...299).contains(code) else {
                    throw CopilotProposalError.failed
                }
            },
            updateLikeShadow: { uri, likeURI in
                await appState.postShadowManager.updateShadow(forUri: uri) { shadow in
                    shadow.decideLike(likeURI)
                }
            },
            createRepostRecord: { postURI, postCID in
                let record = AppBskyFeedRepost(
                    subject: ComAtprotoRepoStrongRef(uri: postURI, cid: postCID),
                    createdAt: .init(date: Date()),
                    via: nil
                )
                let input = ComAtprotoRepoCreateRecord.Input(
                    repo: try ATIdentifier(string: expectedAccountDID),
                    collection: AppBskyFeedRepost.typeNSID,
                    record: .record(record)
                )
                let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
                guard (200...299).contains(code), let created = data else {
                    throw CopilotProposalError.failed
                }
                return created.uri
            },
            deleteRepostRecord: { rkey in
                let input = ComAtprotoRepoDeleteRecord.Input(
                    repo: try ATIdentifier(string: expectedAccountDID),
                    collection: AppBskyFeedRepost.typeNSID,
                    rkey: rkey
                )
                let code = try await client.com.atproto.repo.deleteRecord(input: input).responseCode
                guard (200...299).contains(code) else {
                    throw CopilotProposalError.failed
                }
            },
            updateRepostShadow: { uri, repostURI in
                await appState.postShadowManager.updateShadow(forUri: uri) { shadow in
                    shadow.decideRepost(repostURI)
                }
            },
            createBookmark: { postURI, postCID in
                _ = try await appState.bookmarksManager.createBookmark(postUri: postURI, postCid: postCID, client: client)
            },
            deleteBookmark: { postURI in
                try await appState.bookmarksManager.deleteBookmark(postUri: postURI, client: client)
            },
            setBookmarkedShadow: { uri, isBookmarked in
                await appState.postShadowManager.setBookmarked(postUri: uri, isBookmarked: isBookmarked)
            },
            isPostHidden: { uri in
                appState.postHidingManager.isHidden(uri)
            },
            hidePost: { uri in
                await appState.postHidingManager.hidePost(uri)
            },
            unhidePost: { uri in
                await appState.postHidingManager.unhidePost(uri)
            },
            notifyPostVisibilityChanged: {
                NotificationCenter.default.post(name: .feedPostVisibilityChanged, object: nil)
            },
            saveFeed: { uri in
                let prefs = try await appState.preferencesManager.getPreferences()
                guard currentDID() == expectedAccountDID else { throw CopilotProposalError.accountChanged }
                prefs.addFeed(uri, pinned: false)
                try await appState.preferencesManager.saveAndSyncPreferences(prefs)
            },
            unsaveFeed: { uri in
                let prefs = try await appState.preferencesManager.getPreferences()
                guard currentDID() == expectedAccountDID else { throw CopilotProposalError.accountChanged }
                prefs.removeFeed(uri)
                try await appState.preferencesManager.saveAndSyncPreferences(prefs)
            },
            pinFeed: { uri in
                let prefs = try await appState.preferencesManager.getPreferences()
                guard currentDID() == expectedAccountDID else { throw CopilotProposalError.accountChanged }
                prefs.pinFeed(uri)
                try await appState.preferencesManager.saveAndSyncPreferences(prefs)
            },
            unpinFeed: { uri in
                let prefs = try await appState.preferencesManager.getPreferences()
                guard currentDID() == expectedAccountDID else { throw CopilotProposalError.accountChanged }
                prefs.unpinFeed(uri)
                try await appState.preferencesManager.saveAndSyncPreferences(prefs)
            },
            fetchMutedWords: {
                let prefs = try await appState.preferencesManager.getPreferences()
                return prefs.mutedWords.map {
                    CopilotExistingMutedWord(value: $0.value, targets: $0.targets, actorTarget: $0.actorTarget)
                }
            },
            addMutedWord: { word, targets, actorTarget, expiresAt, accountDID in
                try await appState.preferencesManager.addMutedWord(
                    word: word,
                    targets: targets,
                    actorTarget: actorTarget,
                    expiresAt: expiresAt,
                    expectedAccountDID: accountDID
                )
            },
            fetchListMetadata: { listURI in
                let (code, output) = try await client.app.bsky.graph.getList(
                    input: .init(list: listURI, limit: 1, cursor: nil)
                )
                guard (200...299).contains(code), let list = output?.list else {
                    throw CopilotProposalError.failed
                }
                return CopilotListMetadataSnapshot(
                    purpose: list.purpose,
                    creatorDID: list.creator.did.didString()
                )
            },
            existingListItemURI: { actorDID, listURI in
                try await appState.listManager.existingListItemURI(of: actorDID, in: listURI)
            },
            addMemberToList: { actorDID, listURI in
                _ = try await appState.listManager.addMember(userDID: actorDID, to: listURI)
            },
            saveSmartFilter: { rule in
                try await SmartFilterRuleStore.shared.save(rule)
            },
            removeSmartFilter: { id, accountDID in
                guard currentDID() == expectedAccountDID else { throw CopilotProposalError.accountChanged }
                try await SmartFilterRuleStore.shared.remove(id: id, accountDID: accountDID)
            },
            setSmartFilterEnabled: { id, enabled, accountDID in
                let rules = await SmartFilterRuleStore.shared.rules(for: accountDID)
                guard currentDID() == expectedAccountDID else { throw CopilotProposalError.accountChanged }
                guard var rule = rules.first(where: { $0.id == id }) else {
                    return false
                }
                rule.isEnabled = enabled
                try await SmartFilterRuleStore.shared.save(rule)
                return true
            }
        )
    }
}

enum CopilotProposalCoordinator {

    static func proposal(
        action: String,
        payload: String? = nil,
        context: CopilotContext,
        accountDID: String
    ) throws -> CopilotProposal? {
        let trimmedAction = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAction.isEmpty else { return nil }

        let trimmedPayload = payload?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch trimmedAction {
        // MARK: Profile Context Actions
        case "followActor":
            guard case .profile(let did, _, _) = context else { return nil }
            return .followActor(actorDID: did)

        case "unfollowActor":
            guard case .profile(let did, _, _) = context else { return nil }
            return .unfollowActor(actorDID: did)

        case "muteActor":
            guard case .profile(let did, _, _) = context else { return nil }
            return .muteActor(actorDID: did)

        case "unmuteActor":
            guard case .profile(let did, _, _) = context else { return nil }
            return .unmuteActor(actorDID: did)

        case "blockActor":
            guard case .profile(let did, _, _) = context else { return nil }
            return .blockActor(actorDID: did)

        case "unblockActor":
            guard case .profile(let did, _, _) = context else { return nil }
            return .unblockActor(actorDID: did)

        case "reportActor":
            guard case .profile(let did, _, _) = context else { return nil }
            return .reportActor(actorDID: did)

        case "addActorToList":
            guard case .profile(let did, _, _) = context else { return nil }
            return .addActorToList(actorDID: did)

        // MARK: Post Context Actions
        case "likePost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .likePost(uri: uri, cid: cid)

        case "unlikePost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .unlikePost(uri: uri, cid: cid)

        case "repostPost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .repostPost(uri: uri, cid: cid)

        case "unrepostPost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .unrepostPost(uri: uri, cid: cid)

        case "bookmarkPost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .bookmarkPost(uri: uri, cid: cid)

        case "unbookmarkPost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .unbookmarkPost(uri: uri, cid: cid)

        case "hidePost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .hidePost(uri: uri, cid: cid)

        case "unhidePost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .unhidePost(uri: uri, cid: cid)

        case "prepareReply":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty,
                  let text = trimmedPayload, !text.isEmpty else { return nil }
            return .prepareReply(uri: uri, cid: cid, text: text)

        case "prepareQuote":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty,
                  let text = trimmedPayload, !text.isEmpty else { return nil }
            return .prepareQuote(uri: uri, cid: cid, text: text)

        case "reportPost":
            guard case .post(let uri, let cid?, _, _, _) = context, !cid.isEmpty else { return nil }
            return .reportPost(uri: uri, cid: cid)

        case "deletePost":
            guard case .post(let uri, let cid?, let authorDID, _, _) = context,
                  !cid.isEmpty,
                  authorDID == accountDID else { return nil }
            return .deletePost(uri: uri, cid: cid)

        // MARK: Thread Context Actions
        case "muteThread":
            guard case .thread(let anchorURI, _) = context else { return nil }
            return .muteThread(uri: anchorURI)

        case "unmuteThread":
            guard case .thread(let anchorURI, _) = context else { return nil }
            return .unmuteThread(uri: anchorURI)

        // MARK: Feed Context Actions
        case "saveFeed":
            guard case .feed(let uri?, _) = context else { return nil }
            return .saveFeed(uri: uri)

        case "unsaveFeed":
            guard case .feed(let uri?, _) = context else { return nil }
            return .unsaveFeed(uri: uri)

        case "pinFeed":
            guard case .feed(let uri?, _) = context else { return nil }
            return .pinFeed(uri: uri)

        case "unpinFeed":
            guard case .feed(let uri?, _) = context else { return nil }
            return .unpinFeed(uri: uri)

        // MARK: Smart Filter and Post Draft Actions
        case "createSmartFilter":
            guard let rawText = trimmedPayload, !rawText.isEmpty else { return nil }
            let targetActorDID: String
            if case .profile(let did, _, _) = context {
                targetActorDID = did
            } else {
                targetActorDID = accountDID
            }
            guard let rule = try? SmartFilterRuleCompiler.compileDeterministically(
                rawText,
                accountDID: accountDID,
                targetActorDID: targetActorDID
            ) else {
                return nil
            }
            return .createSmartFilter(rule)

        case "enableSmartFilter", "setSmartFilterEnabled":
            guard case .smartFilter(let id, _) = context else { return nil }
            return .setSmartFilterEnabled(id: id, enabled: true)

        case "disableSmartFilter":
            guard case .smartFilter(let id, _) = context else { return nil }
            return .setSmartFilterEnabled(id: id, enabled: false)

        case "preparePostDraft":
            guard let text = trimmedPayload, !text.isEmpty else { return nil }
            return .preparePostDraft(text: text)

        default:
            return nil
        }
    }

    static func validate(
        _ proposal: CopilotProposal,
        context: CopilotContext,
        expectedAccountDID: String,
        currentAccountDID: String,
        verifiedTargets: Set<String> = [],
        smartFiltersEnabled: Bool = IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled
    ) throws {
        guard !expectedAccountDID.isEmpty, expectedAccountDID == currentAccountDID else {
            throw CopilotProposalError.accountChanged
        }

        switch proposal {
        case .followActor(let targetDID),
             .unfollowActor(let targetDID),
             .muteActor(let targetDID, _),
             .unmuteActor(let targetDID),
             .blockActor(let targetDID),
             .unblockActor(let targetDID),
             .reportActor(let targetDID),
             .addActorToList(let targetDID):
            if case .profile(let did, _, _) = context, did == targetDID {
                break
            }
            guard verifiedTargets.contains(targetDID), DID.isValidDID(targetDID) else {
                throw CopilotProposalError.staleTarget
            }

        case .addActorToSpecificList(let actorDID, let listURI):
            let actorMatchesAttached: Bool
            if case .profile(let did, _, _) = context, did == actorDID {
                actorMatchesAttached = true
            } else {
                actorMatchesAttached = false
            }
            let actorValid = actorMatchesAttached || (verifiedTargets.contains(actorDID) && DID.isValidDID(actorDID))
            guard actorValid,
                  verifiedTargets.contains(listURI),
                  Self.isOwnedListURI(listURI, expectedAuthority: expectedAccountDID) else {
                throw CopilotProposalError.staleTarget
            }

        case .likePost(let uri, let cid),
             .repostPost(let uri, let cid),
             .bookmarkPost(let uri, let cid),
             .prepareReply(let uri, let cid, _),
             .prepareQuote(let uri, let cid, _):
            if case .post(let postUri, let postCid, _, _, _) = context,
               uri == postUri, cid == postCid {
                break
            }
            guard verifiedTargets.contains(uri),
                  (try? AskCatbirdToolPolicy.postURI(uri)) != nil,
                  CIDString.isValid(cid) else {
                throw CopilotProposalError.staleTarget
            }

        case .unlikePost(let uri, let cid),
             .unrepostPost(let uri, let cid),
             .unbookmarkPost(let uri, let cid),
             .hidePost(let uri, let cid),
             .unhidePost(let uri, let cid),
             .reportPost(let uri, let cid),
             .deletePost(let uri, let cid):
            guard case .post(let postUri, let postCid, let authorDID, _, _) = context,
                  uri == postUri, cid == postCid else {
                throw CopilotProposalError.staleTarget
            }
            if case .deletePost = proposal {
                guard authorDID == expectedAccountDID else {
                    throw CopilotProposalError.staleTarget
                }
            }

        case .muteThread(let uri, _),
             .unmuteThread(let uri):
            guard case .thread(let anchorURI, _) = context, uri == anchorURI else {
                throw CopilotProposalError.staleTarget
            }

        case .saveFeed(let uri),
             .pinFeed(let uri):
            if case .feed(let feedUri?, _) = context, uri == feedUri {
                break
            }
            guard verifiedTargets.contains(uri), Self.isValidFeedGeneratorURI(uri) else {
                throw CopilotProposalError.staleTarget
            }

        case .unsaveFeed(let uri),
             .unpinFeed(let uri):
            guard case .feed(let feedUri?, _) = context, uri == feedUri else {
                throw CopilotProposalError.staleTarget
            }

        case .addMutedWord(let value, let targets, let actorTarget, _):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 100 else {
                throw CopilotProposalError.staleTarget
            }
            guard !targets.isEmpty, targets.allSatisfy({ $0 == "content" || $0 == "tag" }) else {
                throw CopilotProposalError.staleTarget
            }
            if let actorTarget {
                guard actorTarget == "all" || actorTarget == "exclude-following" else {
                    throw CopilotProposalError.staleTarget
                }
            }

        case .createSmartFilter(let rule):
            guard smartFiltersEnabled else {
                throw CopilotProposalError.unsupported
            }
            guard rule.accountDID == expectedAccountDID else {
                throw CopilotProposalError.staleTarget
            }
            if case .profile(let did, _, _) = context {
                guard rule.targetActorDID == did || (verifiedTargets.contains(rule.targetActorDID) && DID.isValidDID(rule.targetActorDID)) else {
                    throw CopilotProposalError.staleTarget
                }
            } else {
                guard rule.targetActorDID == expectedAccountDID || (verifiedTargets.contains(rule.targetActorDID) && DID.isValidDID(rule.targetActorDID)) else {
                    throw CopilotProposalError.staleTarget
                }
            }

        case .setSmartFilterEnabled(let id, _):
            guard smartFiltersEnabled else {
                throw CopilotProposalError.unsupported
            }
            guard case .smartFilter(let filterID, _) = context, id == filterID else {
                throw CopilotProposalError.staleTarget
            }

        case .preparePostDraft:
            break
        }
    }

    @MainActor
    static func executeConfirmed(
        _ proposal: CopilotProposal,
        context: CopilotContext,
        expectedAccountDID: String,
        appState: AppState,
        verifiedTargets: Set<String> = []
    ) async throws {
        try validate(
            proposal,
            context: context,
            expectedAccountDID: expectedAccountDID,
            currentAccountDID: appState.userDID,
            verifiedTargets: verifiedTargets
        )
        guard proposal.disposition != .dedicatedFlow else {
            throw CopilotProposalError.requiresDedicatedFlow
        }
        let environment = try CopilotProposalExecutionEnvironment.live(
            appState: appState,
            expectedAccountDID: expectedAccountDID
        )
        try await executeConfirmed(
            proposal,
            context: context,
            expectedAccountDID: expectedAccountDID,
            verifiedTargets: verifiedTargets,
            environment: environment
        )
    }

    @MainActor
    static func executeConfirmed(
        _ proposal: CopilotProposal,
        context: CopilotContext,
        expectedAccountDID: String,
        verifiedTargets: Set<String> = [],
        smartFiltersEnabled: Bool = IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled,
        environment: CopilotProposalExecutionEnvironment
    ) async throws {
        // Step 1: Upfront validation, account fence, and age-access enforcement.
        try validate(
            proposal,
            context: context,
            expectedAccountDID: expectedAccountDID,
            currentAccountDID: environment.currentAccountDID(),
            verifiedTargets: verifiedTargets,
            smartFiltersEnabled: smartFiltersEnabled
        )
        guard proposal.disposition != .dedicatedFlow else {
            throw CopilotProposalError.requiresDedicatedFlow
        }
        @MainActor func verifyAccountStillMatches() throws {
            guard !expectedAccountDID.isEmpty,
                  !environment.isAccountSwitchSuspended(),
                  environment.currentAccountDID() == expectedAccountDID else {
                throw CopilotProposalError.accountChanged
            }
        }
        try verifyAccountStillMatches()
        try environment.requireGeneralContentAccess()

        @MainActor func requireMuteEndAhead(_ expiresAt: Date?) throws {
            guard let expiresAt else { return }
            guard expiresAt > environment.now() else {
                throw CopilotProposalError.muteEndPassed
            }
        }

        // Step 2 & 3: Post-await TOCTOU re-verification + desired-state idempotence.
        let succeeded: Bool
        switch proposal {
        case .followActor(let did):
            let state = try await environment.freshRelationshipState(did)
            try verifyAccountStillMatches()
            succeeded = state.following ? true : try await environment.followActor(did)

        case .unfollowActor(let did):
            let state = try await environment.freshRelationshipState(did)
            try verifyAccountStillMatches()
            succeeded = !state.following ? true : try await environment.unfollowActor(did)

        case .muteActor(let did, let expiresAt):
            let state = try await environment.freshRelationshipState(did)
            try verifyAccountStillMatches()
            try requireMuteEndAhead(expiresAt)
            succeeded = state.muted ? true : try await environment.muteActor(did)
            if succeeded {
                environment.setMuteEnd(.account, did, expiresAt)
            }

        case .unmuteActor(let did):
            let state = try await environment.freshRelationshipState(did)
            try verifyAccountStillMatches()
            succeeded = !state.muted ? true : try await environment.unmuteActor(did)

        case .muteThread(let uri, let expiresAt):
            guard let parsedURI = try? ATProtocolURI(uriString: uri) else {
                throw CopilotProposalError.failed
            }
            try requireMuteEndAhead(expiresAt)
            succeeded = try await environment.muteThread(parsedURI)
            if succeeded {
                environment.setMuteEnd(.thread, parsedURI.uriString(), expiresAt)
            }

        case .unmuteThread(let uri):
            guard let parsedURI = try? ATProtocolURI(uriString: uri) else {
                throw CopilotProposalError.failed
            }
            succeeded = try await environment.unmuteThread(parsedURI)

        case .likePost(let uri, let cid):
            guard let postURI = try? ATProtocolURI(uriString: uri),
                  let postCID = try? CIDString(cidString: cid) else {
                throw CopilotProposalError.failed
            }
            let viewer = try await environment.fetchPostViewer(postURI)
            try verifyAccountStillMatches()
            if let existingLike = viewer.likeURI {
                await environment.updateLikeShadow(uri, existingLike)
            } else {
                let createdURI = try await environment.createLikeRecord(postURI, postCID)
                try verifyAccountStillMatches()
                await environment.updateLikeShadow(uri, createdURI)
            }
            succeeded = true

        case .unlikePost(let uri, _):
            guard let postURI = try? ATProtocolURI(uriString: uri) else {
                throw CopilotProposalError.failed
            }
            let viewer = try await environment.fetchPostViewer(postURI)
            try verifyAccountStillMatches()
            if let existingLike = viewer.likeURI {
                guard let keyString = existingLike.recordKey, !keyString.isEmpty,
                      let rkey = try? RecordKey(keyString: keyString) else {
                    throw CopilotProposalError.failed
                }
                try await environment.deleteLikeRecord(rkey)
                try verifyAccountStillMatches()
            }
            await environment.updateLikeShadow(uri, nil)
            succeeded = true

        case .repostPost(let uri, let cid):
            guard let postURI = try? ATProtocolURI(uriString: uri),
                  let postCID = try? CIDString(cidString: cid) else {
                throw CopilotProposalError.failed
            }
            let viewer = try await environment.fetchPostViewer(postURI)
            try verifyAccountStillMatches()
            if let existingRepost = viewer.repostURI {
                await environment.updateRepostShadow(uri, existingRepost)
            } else {
                let createdURI = try await environment.createRepostRecord(postURI, postCID)
                try verifyAccountStillMatches()
                await environment.updateRepostShadow(uri, createdURI)
            }
            succeeded = true

        case .unrepostPost(let uri, _):
            guard let postURI = try? ATProtocolURI(uriString: uri) else {
                throw CopilotProposalError.failed
            }
            let viewer = try await environment.fetchPostViewer(postURI)
            try verifyAccountStillMatches()
            if let existingRepost = viewer.repostURI {
                guard let keyString = existingRepost.recordKey, !keyString.isEmpty,
                      let rkey = try? RecordKey(keyString: keyString) else {
                    throw CopilotProposalError.failed
                }
                try await environment.deleteRepostRecord(rkey)
                try verifyAccountStillMatches()
            }
            await environment.updateRepostShadow(uri, nil)
            succeeded = true

        case .bookmarkPost(let uri, let cid):
            guard let postURI = try? ATProtocolURI(uriString: uri),
                  let postCID = try? CIDString(cidString: cid) else {
                throw CopilotProposalError.failed
            }
            let viewer = try await environment.fetchPostViewer(postURI)
            try verifyAccountStillMatches()
            if !viewer.bookmarked {
                try await environment.createBookmark(postURI, postCID)
                try verifyAccountStillMatches()
            }
            await environment.setBookmarkedShadow(uri, true)
            succeeded = true

        case .unbookmarkPost(let uri, _):
            guard let postURI = try? ATProtocolURI(uriString: uri) else {
                throw CopilotProposalError.failed
            }
            let viewer = try await environment.fetchPostViewer(postURI)
            try verifyAccountStillMatches()
            if viewer.bookmarked {
                try await environment.deleteBookmark(postURI)
                try verifyAccountStillMatches()
            }
            await environment.setBookmarkedShadow(uri, false)
            succeeded = true

        case .hidePost(let uri, _):
            if environment.isPostHidden(uri) {
                succeeded = true
            } else {
                let saved = await environment.hidePost(uri)
                try verifyAccountStillMatches()
                if saved {
                    environment.notifyPostVisibilityChanged()
                }
                succeeded = saved
            }

        case .unhidePost(let uri, _):
            if !environment.isPostHidden(uri) {
                succeeded = true
            } else {
                let saved = await environment.unhidePost(uri)
                try verifyAccountStillMatches()
                if saved {
                    environment.notifyPostVisibilityChanged()
                }
                succeeded = saved
            }

        case .saveFeed(let uri):
            try await environment.saveFeed(uri)
            succeeded = true

        case .unsaveFeed(let uri):
            try await environment.unsaveFeed(uri)
            succeeded = true

        case .pinFeed(let uri):
            try await environment.pinFeed(uri)
            succeeded = true

        case .unpinFeed(let uri):
            try await environment.unpinFeed(uri)
            succeeded = true

        case .addMutedWord(let value, let targets, let actorTarget, let expiresAt):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            try requireMuteEndAhead(expiresAt)
            let existing = try await environment.fetchMutedWords()
            try verifyAccountStillMatches()
            let desiredTargets = Set(targets)
            let desiredActor = actorTarget ?? "all"
            let alreadyMuted = existing.contains { word in
                word.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == trimmed.lowercased()
                    && Set(word.targets) == desiredTargets
                    && (word.actorTarget ?? "all") == desiredActor
            }
            if !alreadyMuted {
                try await environment.addMutedWord(trimmed, targets, actorTarget, expiresAt, expectedAccountDID)
            }
            succeeded = true

        case .addActorToSpecificList(let actorDID, let listURI):
            guard let parsedListURI = try? ATProtocolURI(uriString: listURI),
                  parsedListURI.authority == expectedAccountDID else {
                throw CopilotProposalError.staleTarget
            }
            let metadata = try await environment.fetchListMetadata(parsedListURI)
            try verifyAccountStillMatches()
            guard metadata.purpose == .appbskygraphdefscuratelist,
                  metadata.creatorDID == expectedAccountDID else {
                throw CopilotProposalError.staleTarget
            }
            let existingMembership = try await environment.existingListItemURI(actorDID, listURI)
            try verifyAccountStillMatches()
            if existingMembership == nil {
                try await environment.addMemberToList(actorDID, listURI)
            }
            succeeded = true

        case .createSmartFilter(let rule):
            try await environment.saveSmartFilter(rule)
            succeeded = true

        case .setSmartFilterEnabled(let id, let enabled):
            succeeded = try await environment.setSmartFilterEnabled(id, enabled, expectedAccountDID)

        case .blockActor, .unblockActor,
             .reportActor, .addActorToList,
             .prepareReply, .prepareQuote,
             .reportPost, .deletePost,
             .preparePostDraft:
            throw CopilotProposalError.requiresDedicatedFlow
        }
        guard succeeded else { throw CopilotProposalError.failed }
    }

    static func draftPreviewText(for proposal: CopilotProposal) -> String? {
        switch proposal {
        case .prepareReply(_, _, let text),
             .prepareQuote(_, _, let text),
             .preparePostDraft(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        default:
            return nil
        }
    }

    static func canUndo(_ proposal: CopilotProposal) -> Bool {
        switch proposal {
        case .followActor, .unfollowActor,
             .muteActor, .unmuteActor,
             .muteThread, .unmuteThread,
             .saveFeed, .unsaveFeed,
             .pinFeed, .unpinFeed,
             .createSmartFilter,
             .setSmartFilterEnabled:
            return true
        default:
            return false
        }
    }

    @MainActor
    static func undoConfirmed(
        _ proposal: CopilotProposal,
        context: CopilotContext,
        expectedAccountDID: String,
        appState: AppState,
        verifiedTargets: Set<String> = []
    ) async throws {
        try validate(
            proposal,
            context: context,
            expectedAccountDID: expectedAccountDID,
            currentAccountDID: appState.userDID,
            verifiedTargets: verifiedTargets
        )
        let environment = try CopilotProposalExecutionEnvironment.live(
            appState: appState,
            expectedAccountDID: expectedAccountDID
        )
        try await undoConfirmed(
            proposal,
            context: context,
            expectedAccountDID: expectedAccountDID,
            verifiedTargets: verifiedTargets,
            environment: environment
        )
    }

    @MainActor
    static func undoConfirmed(
        _ proposal: CopilotProposal,
        context: CopilotContext,
        expectedAccountDID: String,
        verifiedTargets: Set<String> = [],
        smartFiltersEnabled: Bool = IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled,
        environment: CopilotProposalExecutionEnvironment
    ) async throws {
        @MainActor
        func verifyAccountStillMatches() throws {
            guard !expectedAccountDID.isEmpty,
                  !environment.isAccountSwitchSuspended(),
                  environment.currentAccountDID() == expectedAccountDID else {
                throw CopilotProposalError.accountChanged
            }
        }

        try verifyAccountStillMatches()
        try validate(
            proposal,
            context: context,
            expectedAccountDID: expectedAccountDID,
            currentAccountDID: environment.currentAccountDID(),
            verifiedTargets: verifiedTargets,
            smartFiltersEnabled: smartFiltersEnabled
        )
        try environment.requireGeneralContentAccess()

        switch proposal {
        case .followActor(let did):
            try await executeConfirmed(
                .unfollowActor(actorDID: did),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .unfollowActor(let did):
            try await executeConfirmed(
                .followActor(actorDID: did),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .muteActor(let did, _):
            try await executeConfirmed(
                .unmuteActor(actorDID: did),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .unmuteActor(let did):
            try await executeConfirmed(
                .muteActor(actorDID: did),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .muteThread(let uri, _):
            try await executeConfirmed(
                .unmuteThread(uri: uri),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .unmuteThread(let uri):
            try await executeConfirmed(
                .muteThread(uri: uri),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .saveFeed(let uri):
            try await environment.unsaveFeed(uri)
            try verifyAccountStillMatches()
        case .unsaveFeed(let uri):
            try await executeConfirmed(
                .saveFeed(uri: uri),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .pinFeed(let uri):
            try await environment.unpinFeed(uri)
            try verifyAccountStillMatches()
        case .unpinFeed(let uri):
            try await executeConfirmed(
                .pinFeed(uri: uri),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        case .createSmartFilter(let rule):
            try await environment.removeSmartFilter(rule.id, expectedAccountDID)
            try verifyAccountStillMatches()
        case .setSmartFilterEnabled(let id, let enabled):
            try await executeConfirmed(
                .setSmartFilterEnabled(id: id, enabled: !enabled),
                context: context,
                expectedAccountDID: expectedAccountDID,
                verifiedTargets: verifiedTargets,
                smartFiltersEnabled: smartFiltersEnabled,
                environment: environment
            )
        default:
            throw CopilotProposalError.unsupported
        }
    }

    static func completedText(
        for proposal: CopilotProposal,
        context: CopilotContext? = nil,
        targetInfo: CopilotProposalTargetInfo? = nil
    ) -> String {
        if let expiresAt = proposal.muteExpiry {
            let base = completedText(for: proposal.withMuteExpiry(nil), context: context, targetInfo: targetInfo)
            return "\(base)\n\(TimedMuteFormatting.endDescription(expiresAt))"
        }
        let discovered = targetInfo?.origin == .discoveredInTurn ? targetInfo : nil
        let targetName = discovered?.displayName
        switch proposal {
        case .followActor:
            if let targetName {
                return String(localized: "Followed \(targetName).", comment: "Ask Catbird past-tense banner naming a discovered account.")
            }
            return String(localized: "Followed this account.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unfollowActor:
            if let targetName {
                return String(localized: "Unfollowed \(targetName).", comment: "Ask Catbird past-tense banner naming a discovered account.")
            }
            return String(localized: "Unfollowed this account.", comment: "Ask Catbird past-tense confirmation banner.")
        case .muteActor:
            if let targetName {
                return String(localized: "Muted \(targetName).", comment: "Ask Catbird past-tense banner naming a discovered account.")
            }
            return String(localized: "Muted this account.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unmuteActor:
            if let targetName {
                return String(localized: "Unmuted \(targetName).", comment: "Ask Catbird past-tense banner naming a discovered account.")
            }
            return String(localized: "Unmuted this account.", comment: "Ask Catbird past-tense confirmation banner.")
        case .blockActor:
            return String(localized: "Blocked this account.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unblockActor:
            return String(localized: "Unblocked this account.", comment: "Ask Catbird past-tense confirmation banner.")
        case .reportActor:
            return String(localized: "Reported this account.", comment: "Ask Catbird past-tense confirmation banner.")
        case .addActorToList:
            return String(localized: "Added this account to a list.", comment: "Ask Catbird past-tense confirmation banner.")
        case .addActorToSpecificList:
            if let targetName {
                return String(localized: "Added \(targetName) to your list.", comment: "Ask Catbird past-tense banner after adding an account to a specific curated list.")
            }
            return String(localized: "Added this account to your list.", comment: "Ask Catbird past-tense confirmation banner.")
        case .likePost:
            return String(localized: "Liked this post.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unlikePost:
            return String(localized: "Removed like.", comment: "Ask Catbird past-tense confirmation banner.")
        case .repostPost:
            return String(localized: "Reposted this post.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unrepostPost:
            return String(localized: "Removed repost.", comment: "Ask Catbird past-tense confirmation banner.")
        case .bookmarkPost:
            return String(localized: "Bookmarked this post.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unbookmarkPost:
            return String(localized: "Removed bookmark.", comment: "Ask Catbird past-tense confirmation banner.")
        case .hidePost:
            return String(localized: "Hid this post.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unhidePost:
            return String(localized: "Unhid this post.", comment: "Ask Catbird past-tense confirmation banner.")
        case .prepareReply:
            return String(localized: "Opened reply draft.", comment: "Ask Catbird past-tense confirmation banner.")
        case .prepareQuote:
            return String(localized: "Opened quote post draft.", comment: "Ask Catbird past-tense confirmation banner.")
        case .reportPost:
            return String(localized: "Reported this post.", comment: "Ask Catbird past-tense confirmation banner.")
        case .deletePost:
            return String(localized: "Deleted this post.", comment: "Ask Catbird past-tense confirmation banner.")
        case .muteThread:
            return String(localized: "Muted this thread.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unmuteThread:
            return String(localized: "Unmuted this thread.", comment: "Ask Catbird past-tense confirmation banner.")
        case .saveFeed:
            if let targetName {
                return String(localized: "Saved feed “\(targetName)”.", comment: "Ask Catbird past-tense banner naming a discovered feed.")
            }
            return String(localized: "Saved this feed.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unsaveFeed:
            return String(localized: "Removed this saved feed.", comment: "Ask Catbird past-tense confirmation banner.")
        case .pinFeed:
            if let targetName {
                return String(localized: "Pinned feed “\(targetName)”.", comment: "Ask Catbird past-tense banner naming a discovered feed.")
            }
            return String(localized: "Pinned this feed.", comment: "Ask Catbird past-tense confirmation banner.")
        case .unpinFeed:
            return String(localized: "Unpinned this feed.", comment: "Ask Catbird past-tense confirmation banner.")
        case .addMutedWord(let value, _, _, _):
            return String(localized: "Added muted word “\(value)”.", comment: "Ask Catbird past-tense banner after adding a muted word.")
        case .createSmartFilter(let rule):
            return String(localized: "Saved Smart Filter: \(rule.rawText)", comment: "Ask Catbird past-tense banner after saving a Smart Filter — variable is filter rule text.")
        case .setSmartFilterEnabled(let id, let enabled):
            if case .smartFilter(let filterID, let name) = context, filterID == id {
                return enabled
                    ? String(localized: "Enabled Smart Filter '\(name)'.", comment: "Ask Catbird past-tense banner after enabling a named Smart Filter.")
                    : String(localized: "Disabled Smart Filter '\(name)'.", comment: "Ask Catbird past-tense banner after disabling a named Smart Filter.")
            }
            return enabled
                ? String(localized: "Enabled this Smart Filter.", comment: "Ask Catbird past-tense banner after enabling a Smart Filter.")
                : String(localized: "Disabled this Smart Filter.", comment: "Ask Catbird past-tense banner after disabling a Smart Filter.")
        case .preparePostDraft:
            return String(localized: "Opened post draft.", comment: "Ask Catbird past-tense confirmation banner.")
        }
    }

    static func undoCompletedText(
        for proposal: CopilotProposal,
        context: CopilotContext? = nil,
        targetInfo: CopilotProposalTargetInfo? = nil
    ) -> String {
        let discovered = targetInfo?.origin == .discoveredInTurn ? targetInfo : nil
        let targetName = discovered?.displayName
        switch proposal {
        case .followActor:
            if let targetName {
                return String(localized: "Unfollowed \(targetName).", comment: "Ask Catbird confirmation after undoing a follow of a discovered account.")
            }
            return String(localized: "Undid follow.", comment: "Ask Catbird confirmation after undoing a follow action.")
        case .unfollowActor:
            return String(localized: "Followed this account again.", comment: "Ask Catbird confirmation after undoing an unfollow action.")
        case .muteActor:
            if let targetName {
                return String(localized: "Unmuted \(targetName).", comment: "Ask Catbird confirmation after undoing a mute of a discovered account.")
            }
            return String(localized: "Unmuted this account.", comment: "Ask Catbird confirmation after undoing a mute action.")
        case .unmuteActor:
            return String(localized: "Muted this account again.", comment: "Ask Catbird confirmation after undoing an unmute action.")
        case .muteThread:
            return String(localized: "Unmuted this thread.", comment: "Ask Catbird confirmation after undoing a thread mute.")
        case .unmuteThread:
            return String(localized: "Muted this thread again.", comment: "Ask Catbird confirmation after undoing a thread unmute.")
        case .saveFeed:
            if let targetName {
                return String(localized: "Removed saved feed “\(targetName)”.", comment: "Ask Catbird confirmation after undoing saving a discovered feed.")
            }
            return String(localized: "Removed saved feed.", comment: "Ask Catbird confirmation after undoing saving a feed.")
        case .unsaveFeed:
            return String(localized: "Restored saved feed.", comment: "Ask Catbird confirmation after undoing removing a feed.")
        case .pinFeed:
            if let targetName {
                return String(localized: "Unpinned feed “\(targetName)”.", comment: "Ask Catbird confirmation after undoing pinning a discovered feed.")
            }
            return String(localized: "Unpinned this feed.", comment: "Ask Catbird confirmation after undoing pinning a feed.")
        case .unpinFeed:
            return String(localized: "Pinned this feed again.", comment: "Ask Catbird confirmation after undoing unpinning a feed.")
        case .createSmartFilter:
            return String(localized: "Removed Smart Filter.", comment: "Ask Catbird confirmation after undoing Smart Filter creation.")
        case .setSmartFilterEnabled(let id, let enabled):
            return completedText(for: .setSmartFilterEnabled(id: id, enabled: !enabled), context: context, targetInfo: targetInfo)
        default:
            return String(localized: "Action undone.", comment: "Fallback Ask Catbird confirmation after undoing an action.")
        }
    }

    static func confirmationText(
        for proposal: CopilotProposal,
        context: CopilotContext? = nil,
        targetInfo: CopilotProposalTargetInfo? = nil
    ) -> String {
        if let expiresAt = proposal.muteExpiry {
            let base = confirmationText(for: proposal.withMuteExpiry(nil), context: context, targetInfo: targetInfo)
            return "\(base)\n\(TimedMuteFormatting.endDescription(expiresAt))"
        }
        let discovered = targetInfo?.origin == .discoveredInTurn ? targetInfo : nil
        let actorLabel: String? = discovered.map { info in
            if let subtitle = info.subtitle, !subtitle.isEmpty, subtitle != info.displayName {
                return "\(subtitle) (\(info.displayName))"
            }
            return info.displayName
        }
        switch proposal {
        case .followActor:
            if let actorLabel {
                return String(localized: "Follow \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Follow this account?", comment: "Ask Catbird action confirmation prompt.")
        case .unfollowActor:
            if let actorLabel {
                return String(localized: "Unfollow \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Unfollow this account?", comment: "Ask Catbird action confirmation prompt.")
        case .muteActor:
            if let actorLabel {
                return String(localized: "Mute \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Mute this account?", comment: "Ask Catbird action confirmation prompt.")
        case .unmuteActor:
            if let actorLabel {
                return String(localized: "Unmute \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Unmute this account?", comment: "Ask Catbird action confirmation prompt.")
        case .blockActor:
            if let actorLabel {
                return String(localized: "Block \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Block this account?", comment: "Ask Catbird action confirmation prompt.")
        case .unblockActor:
            if let actorLabel {
                return String(localized: "Unblock \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Unblock this account?", comment: "Ask Catbird action confirmation prompt.")
        case .reportActor:
            if let actorLabel {
                return String(localized: "Report \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Report this account?", comment: "Ask Catbird action confirmation prompt.")
        case .addActorToList:
            if let actorLabel {
                return String(localized: "Add \(actorLabel) to a list?", comment: "Ask Catbird confirmation prompt naming a discovered account.")
            }
            return String(localized: "Add this account to a list?", comment: "Ask Catbird action confirmation prompt.")
        case .addActorToSpecificList:
            if let info = targetInfo {
                let listTitle = info.subtitle.flatMap { $0.isEmpty ? nil : $0 } ?? "this list"
                return String(localized: "Add \(info.displayName) to '\(listTitle)'?", comment: "Ask Catbird confirmation prompt naming an account and curated list.")
            }
            return String(localized: "Add this account to the list?", comment: "Ask Catbird action confirmation prompt.")
        case .likePost:
            if let actorLabel {
                return String(localized: "Like post by \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered post author.")
            }
            return String(localized: "Like this post?", comment: "Ask Catbird action confirmation prompt.")
        case .unlikePost:
            return String(localized: "Unlike this post?", comment: "Ask Catbird action confirmation prompt.")
        case .repostPost:
            if let actorLabel {
                return String(localized: "Repost post by \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered post author.")
            }
            return String(localized: "Repost this post?", comment: "Ask Catbird action confirmation prompt.")
        case .unrepostPost:
            return String(localized: "Remove repost?", comment: "Ask Catbird action confirmation prompt.")
        case .bookmarkPost:
            if let actorLabel {
                return String(localized: "Bookmark post by \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered post author.")
            }
            return String(localized: "Bookmark this post?", comment: "Ask Catbird action confirmation prompt.")
        case .unbookmarkPost:
            return String(localized: "Remove bookmark?", comment: "Ask Catbird action confirmation prompt.")
        case .hidePost:
            return String(localized: "Hide this post?", comment: "Ask Catbird action confirmation prompt.")
        case .unhidePost:
            return String(localized: "Unhide this post?", comment: "Ask Catbird action confirmation prompt.")
        case .prepareReply:
            if let actorLabel {
                return String(localized: "Prepare reply to \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered post author.")
            }
            return String(localized: "Prepare reply?", comment: "Ask Catbird action confirmation prompt.")
        case .prepareQuote:
            if let actorLabel {
                return String(localized: "Prepare quote post of \(actorLabel)?", comment: "Ask Catbird confirmation prompt naming a discovered post author.")
            }
            return String(localized: "Prepare quote post?", comment: "Ask Catbird action confirmation prompt.")
        case .reportPost:
            return String(localized: "Report this post?", comment: "Ask Catbird action confirmation prompt.")
        case .deletePost:
            return String(localized: "Delete this post?", comment: "Ask Catbird action confirmation prompt.")
        case .muteThread:
            return String(localized: "Mute this thread?", comment: "Ask Catbird action confirmation prompt.")
        case .unmuteThread:
            return String(localized: "Unmute this thread?", comment: "Ask Catbird action confirmation prompt.")
        case .saveFeed:
            if let discovered {
                if let sub = discovered.subtitle, !sub.isEmpty {
                    return String(localized: "Save feed '\(discovered.displayName)' \(sub)?", comment: "Ask Catbird confirmation prompt naming a discovered feed.")
                }
                return String(localized: "Save feed '\(discovered.displayName)'?", comment: "Ask Catbird confirmation prompt naming a discovered feed.")
            }
            return String(localized: "Save this feed?", comment: "Ask Catbird action confirmation prompt.")
        case .unsaveFeed:
            return String(localized: "Remove this saved feed?", comment: "Ask Catbird action confirmation prompt.")
        case .pinFeed:
            if let discovered {
                if let sub = discovered.subtitle, !sub.isEmpty {
                    return String(localized: "Pin feed '\(discovered.displayName)' \(sub)?", comment: "Ask Catbird confirmation prompt naming a discovered feed.")
                }
                return String(localized: "Pin feed '\(discovered.displayName)'?", comment: "Ask Catbird confirmation prompt naming a discovered feed.")
            }
            return String(localized: "Pin this feed?", comment: "Ask Catbird action confirmation prompt.")
        case .unpinFeed:
            return String(localized: "Unpin this feed?", comment: "Ask Catbird action confirmation prompt.")
        case .addMutedWord(let value, _, _, _):
            return String(localized: "Add muted word '\(value)'?", comment: "Ask Catbird action confirmation prompt.")
        case .createSmartFilter(let rule):
            return String(localized: "Save this Smart Filter?\n\(rule.rawText)", comment: "Ask Catbird confirmation prompt to save a Smart Filter — variable is filter rule text.")
        case .setSmartFilterEnabled(let id, let enabled):
            return smartFilterConfirmationText(id: id, enabled: enabled, context: context)
        case .preparePostDraft:
            return String(localized: "Prepare this text as a draft?", comment: "Ask Catbird action confirmation prompt.")
        }
    }

    // MARK: - Helpers

    private static func isValidFeedGeneratorURI(_ input: String) -> Bool {
        guard input.range(of: #"^at://[^/\s?#]+/app\.bsky\.feed\.generator/[^/\s?#]+$"#, options: .regularExpression) != nil,
              (try? ATProtocolURI(uriString: input)) != nil else {
            return false
        }
        return true
    }

    private static func isOwnedListURI(_ input: String, expectedAuthority: String) -> Bool {
        guard input.range(of: #"^at://[^/\s?#]+/app\.bsky\.graph\.list/[^/\s?#]+$"#, options: .regularExpression) != nil,
              let parsed = try? ATProtocolURI(uriString: input),
              parsed.authority == expectedAuthority else {
            return false
        }
        return true
    }

    private static func smartFilterConfirmationText(
        id: UUID,
        enabled: Bool,
        context: CopilotContext?
    ) -> String {
        if case .smartFilter(let filterID, let name) = context, filterID == id {
            return enabled
                ? String(localized: "Enable Smart Filter '\(name)'?", comment: "Ask Catbird confirmation prompt to enable a named Smart Filter.")
                : String(localized: "Disable Smart Filter '\(name)'?", comment: "Ask Catbird confirmation prompt to disable a named Smart Filter.")
        }
        return enabled
            ? String(localized: "Enable this Smart Filter?", comment: "Ask Catbird confirmation prompt to enable a Smart Filter.")
            : String(localized: "Disable this Smart Filter?", comment: "Ask Catbird confirmation prompt to disable a Smart Filter.")
    }
}
