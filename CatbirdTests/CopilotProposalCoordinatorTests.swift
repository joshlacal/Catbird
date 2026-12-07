import XCTest
import Petrel
@testable import Catbird

final class CopilotProposalCoordinatorTests: XCTestCase {
    private let accountDID = "did:plc:self"
    private let profileContext = CopilotContext.profile(did: "did:plc:alice", handle: "alice.test", displayName: "Alice")
    private let postContext = CopilotContext.post(
        uri: "at://did:plc:alice/app.bsky.feed.post/123",
        cid: "bafyreih7abc123",
        authorDID: "did:plc:alice",
        text: "Hello world"
    )
    private let ownPostContext = CopilotContext.post(
        uri: "at://did:plc:self/app.bsky.feed.post/789",
        cid: "bafyreih7own789",
        authorDID: "did:plc:self",
        text: "My own post"
    )
    private let threadContext = CopilotContext.thread(anchorURI: "at://did:plc:alice/app.bsky.feed.post/456")
    private let feedContext = CopilotContext.feed(uri: "at://did:plc:custom/app.bsky.feed.generator/popular", name: "Popular")
    private let searchContext = CopilotContext.search(query: "swift")

    // MARK: - Profile Context Action Tokens & Dispositions

    func testProfileActorActionTokensMapToExpectedProposalsAndDispositions() throws {
        let reversibleTokens: [String] = ["followActor", "unfollowActor", "muteActor", "unmuteActor"]
        for token in reversibleTokens {
            let proposal = try CopilotProposalCoordinator.proposal(
                action: token,
                payload: nil,
                context: profileContext,
                accountDID: accountDID
            )
            XCTAssertNotNil(proposal, "Expected valid proposal for token: \(token)")
            XCTAssertEqual(proposal?.disposition, .inlineConfirmation)
        }

        let dedicatedTokens: [String] = ["blockActor", "unblockActor", "reportActor", "addActorToList"]
        for token in dedicatedTokens {
            let proposal = try CopilotProposalCoordinator.proposal(
                action: token,
                payload: nil,
                context: profileContext,
                accountDID: accountDID
            )
            XCTAssertNotNil(proposal, "Expected valid proposal for token: \(token)")
            XCTAssertEqual(proposal?.disposition, .dedicatedFlow)
        }
    }

    // MARK: - Post Context Action Tokens & Dispositions

    func testPostActionTokensMapToExpectedProposalsAndDispositions() throws {
        let reversibleTokens: [String] = [
            "likePost",
            "unlikePost",
            "repostPost",
            "unrepostPost",
            "bookmarkPost",
            "unbookmarkPost",
            "hidePost",
            "unhidePost"
        ]
        for token in reversibleTokens {
            let proposal = try CopilotProposalCoordinator.proposal(
                action: token,
                payload: nil,
                context: postContext,
                accountDID: accountDID
            )
            XCTAssertNotNil(proposal, "Expected valid proposal for token: \(token)")
            XCTAssertEqual(proposal?.disposition, .inlineConfirmation)
        }

        let dedicatedTokensWithPayload: [(token: String, payload: String)] = [
            ("prepareReply", "Replying to post"),
            ("prepareQuote", "Quoting post")
        ]
        for (token, payload) in dedicatedTokensWithPayload {
            let proposal = try CopilotProposalCoordinator.proposal(
                action: token,
                payload: payload,
                context: postContext,
                accountDID: accountDID
            )
            XCTAssertNotNil(proposal, "Expected valid proposal for token: \(token)")
            XCTAssertEqual(proposal?.disposition, .dedicatedFlow)
        }

        let reportProposal = try CopilotProposalCoordinator.proposal(
            action: "reportPost",
            payload: nil,
            context: postContext,
            accountDID: accountDID
        )
        XCTAssertNotNil(reportProposal)
        XCTAssertEqual(reportProposal?.disposition, .dedicatedFlow)

        // deletePost returns nil when post authorDID != accountDID
        let deleteForeignPostProposal = try CopilotProposalCoordinator.proposal(
            action: "deletePost",
            payload: nil,
            context: postContext,
            accountDID: accountDID
        )
        XCTAssertNil(deleteForeignPostProposal, "deletePost must return nil when authorDID != accountDID")

        // delete own post maps
        let deleteOwnPostProposal = try CopilotProposalCoordinator.proposal(
            action: "deletePost",
            payload: nil,
            context: ownPostContext,
            accountDID: accountDID
        )
        XCTAssertEqual(
            deleteOwnPostProposal,
            .deletePost(uri: "at://did:plc:self/app.bsky.feed.post/789", cid: "bafyreih7own789")
        )
        XCTAssertEqual(deleteOwnPostProposal?.disposition, .dedicatedFlow)
    }

    // MARK: - Thread Context Action Tokens & Dispositions

    func testThreadActionTokensMapToExpectedProposalsAndDispositions() throws {
        let tokens: [String] = ["muteThread", "unmuteThread"]
        for token in tokens {
            let proposal = try CopilotProposalCoordinator.proposal(
                action: token,
                payload: nil,
                context: threadContext,
                accountDID: accountDID
            )
            XCTAssertNotNil(proposal, "Expected valid proposal for token: \(token)")
            XCTAssertEqual(proposal?.disposition, .inlineConfirmation)
        }
    }

    // MARK: - Feed Context Action Tokens & Dispositions

    func testFeedActionTokensMapToExpectedProposalsAndDispositions() throws {
        let tokens: [String] = ["saveFeed", "unsaveFeed", "pinFeed", "unpinFeed"]
        for token in tokens {
            let proposal = try CopilotProposalCoordinator.proposal(
                action: token,
                payload: nil,
                context: feedContext,
                accountDID: accountDID
            )
            XCTAssertNotNil(proposal, "Expected valid proposal for token: \(token)")
            XCTAssertEqual(proposal?.disposition, .inlineConfirmation)
        }
    }

    // MARK: - Smart Filters and Post Drafts

    func testSmartFilterAndPostDraftActionTokens() throws {
        let filterProposal = try CopilotProposalCoordinator.proposal(
            action: "createSmartFilter",
            payload: "mute reposts from bots",
            context: searchContext,
            accountDID: accountDID
        )
        XCTAssertNotNil(filterProposal)
        XCTAssertEqual(filterProposal?.disposition, .inlineConfirmation)

        let filterID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let smartFilterContext = CopilotContext.smartFilter(id: filterID, name: "Spam Guard")

        // enable/disable Smart Filter returns nil from profile/search/feed contexts
        for nonFilterContext in [profileContext, searchContext, feedContext, postContext] {
            XCTAssertNil(
                try CopilotProposalCoordinator.proposal(
                    action: "enableSmartFilter",
                    payload: filterID.uuidString,
                    context: nonFilterContext,
                    accountDID: accountDID
                ),
                "enableSmartFilter must return nil for non-smartFilter context"
            )
            XCTAssertNil(
                try CopilotProposalCoordinator.proposal(
                    action: "disableSmartFilter",
                    payload: filterID.uuidString,
                    context: nonFilterContext,
                    accountDID: accountDID
                ),
                "disableSmartFilter must return nil for non-smartFilter context"
            )
            XCTAssertNil(
                try CopilotProposalCoordinator.proposal(
                    action: "setSmartFilterEnabled",
                    payload: filterID.uuidString,
                    context: nonFilterContext,
                    accountDID: accountDID
                ),
                "setSmartFilterEnabled must return nil for non-smartFilter context"
            )
        }

        // enable/disable maps only from .smartFilter context and derives ID from context, ignoring payload
        let enableProposal = try CopilotProposalCoordinator.proposal(
            action: "enableSmartFilter",
            payload: "different-or-ignored-payload",
            context: smartFilterContext,
            accountDID: accountDID
        )
        XCTAssertEqual(enableProposal, .setSmartFilterEnabled(id: filterID, enabled: true))
        XCTAssertEqual(enableProposal?.disposition, .inlineConfirmation)

        let disableProposal = try CopilotProposalCoordinator.proposal(
            action: "disableSmartFilter",
            payload: nil,
            context: smartFilterContext,
            accountDID: accountDID
        )
        XCTAssertEqual(disableProposal, .setSmartFilterEnabled(id: filterID, enabled: false))
        XCTAssertEqual(disableProposal?.disposition, .inlineConfirmation)

        let setEnabledProposal = try CopilotProposalCoordinator.proposal(
            action: "setSmartFilterEnabled",
            payload: "ignored-id",
            context: smartFilterContext,
            accountDID: accountDID
        )
        XCTAssertEqual(setEnabledProposal, .setSmartFilterEnabled(id: filterID, enabled: true))
        XCTAssertEqual(setEnabledProposal?.disposition, .inlineConfirmation)

        let draftProposal = try CopilotProposalCoordinator.proposal(
            action: "preparePostDraft",
            payload: "A brand new draft post",
            context: searchContext,
            accountDID: accountDID
        )
        XCTAssertNotNil(draftProposal)
        XCTAssertEqual(draftProposal?.disposition, .dedicatedFlow)
    }

    // MARK: - Target Derivation

    func testTargetsDeriveFromContextNeverPayload() throws {
        let proposal = try CopilotProposalCoordinator.proposal(
            action: "followActor",
            payload: "did:plc:maliciousBob",
            context: profileContext,
            accountDID: accountDID
        )
        guard case .followActor(let targetDID)? = proposal else {
            XCTFail("Expected .followActor proposal")
            return
        }
        XCTAssertEqual(targetDID, "did:plc:alice")

        let postProposal = try CopilotProposalCoordinator.proposal(
            action: "likePost",
            payload: "at://did:plc:bob/app.bsky.feed.post/999",
            context: postContext,
            accountDID: accountDID
        )
        guard case .likePost(let uri, let cid)? = postProposal else {
            XCTFail("Expected .likePost proposal")
            return
        }
        XCTAssertEqual(uri, "at://did:plc:alice/app.bsky.feed.post/123")
        XCTAssertEqual(cid, "bafyreih7abc123")
    }

    // MARK: - Context Incompatibility & Unknown Actions

    func testIncompatibleContextReturnsNil() throws {
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "followActor", payload: nil, context: feedContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "likePost", payload: nil, context: profileContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "muteThread", payload: nil, context: searchContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "saveFeed", payload: nil, context: postContext, accountDID: accountDID))
    }

    func testUnknownActionTokenReturnsNil() throws {
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "destroyUniverse", payload: nil, context: profileContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "", payload: nil, context: postContext, accountDID: accountDID))
    }

    func testEmptyRequiredPayloadReturnsNil() throws {
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "preparePostDraft", payload: nil, context: searchContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "preparePostDraft", payload: "   ", context: searchContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "createSmartFilter", payload: "", context: searchContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "prepareReply", payload: "", context: postContext, accountDID: accountDID))
        XCTAssertNil(try CopilotProposalCoordinator.proposal(action: "prepareQuote", payload: " \n\t ", context: postContext, accountDID: accountDID))
    }

    // MARK: - Validation

    func testValidationPassesForMatchingContextAndAccount() throws {
        let proposal = try XCTUnwrap(
            CopilotProposalCoordinator.proposal(
                action: "likePost",
                payload: nil,
                context: postContext,
                accountDID: accountDID
            )
        )
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                proposal,
                context: postContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )
    }

    func testValidationThrowsAccountChangedWhenActiveAccountDiffers() throws {
        let proposal = try XCTUnwrap(
            CopilotProposalCoordinator.proposal(
                action: "likePost",
                payload: nil,
                context: postContext,
                accountDID: accountDID
            )
        )
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                proposal,
                context: postContext,
                expectedAccountDID: accountDID,
                currentAccountDID: "did:plc:anotherAccount"
            )
        ) { error in
            guard case CopilotProposalError.accountChanged = error else {
                XCTFail("Expected .accountChanged, got \(error)")
                return
            }
        }
    }

    func testValidationThrowsStaleTargetWhenTargetDiffersFromContext() throws {
        let mismatchedDIDProposal = CopilotProposal.followActor(actorDID: "did:plc:other")
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                mismatchedDIDProposal,
                context: profileContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        ) { error in
            guard case CopilotProposalError.staleTarget = error else {
                XCTFail("Expected .staleTarget for mismatched actor DID, got \(error)")
                return
            }
        }

        let mismatchedURIProposal = CopilotProposal.likePost(
            uri: "at://did:plc:other/app.bsky.feed.post/999",
            cid: "bafyreih7abc123"
        )
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                mismatchedURIProposal,
                context: postContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        ) { error in
            guard case CopilotProposalError.staleTarget = error else {
                XCTFail("Expected .staleTarget for mismatched post URI, got \(error)")
                return
            }
        }
    }

    func testPostDeleteProposalWithMatchingContextPassesValidation() throws {
        let deleteProposal = try XCTUnwrap(
            CopilotProposalCoordinator.proposal(
                action: "deletePost",
                payload: nil,
                context: ownPostContext,
                accountDID: accountDID
            )
        )
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                deleteProposal,
                context: ownPostContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )
    }

    func testDedicatedFlowDispositionRemainsDedicated() throws {
        let deleteProposal = try XCTUnwrap(
            CopilotProposalCoordinator.proposal(
                action: "deletePost",
                payload: nil,
                context: ownPostContext,
                accountDID: accountDID
            )
        )
        XCTAssertEqual(deleteProposal.disposition, .dedicatedFlow)
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                deleteProposal,
                context: ownPostContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )
    }

    // MARK: - Comprehensive Context Validation

    func testThreadValidation() throws {
        let threadProposal = CopilotProposal.muteThread(uri: "at://did:plc:alice/app.bsky.feed.post/456")
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                threadProposal,
                context: threadContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )

        let mismatchedThreadProposal = CopilotProposal.muteThread(uri: "at://did:plc:other/app.bsky.feed.post/999")
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                mismatchedThreadProposal,
                context: threadContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }
    }

    func testFeedValidation() throws {
        let feedProposal = CopilotProposal.saveFeed(uri: "at://did:plc:custom/app.bsky.feed.generator/popular")
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                feedProposal,
                context: feedContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )

        let mismatchedFeedProposal = CopilotProposal.saveFeed(uri: "at://did:plc:other/app.bsky.feed.generator/other")
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                mismatchedFeedProposal,
                context: feedContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }
    }

    func testContextIndependentProposalsPassValidation() throws {
        let draftProposal = CopilotProposal.preparePostDraft(text: "Draft content")
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                draftProposal,
                context: profileContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )
    }

    func testSmartFilterValidation() throws {
        let filterID = UUID()
        let matchingContext = CopilotContext.smartFilter(id: filterID, name: "Spam Guard")
        let filterToggleProposal = CopilotProposal.setSmartFilterEnabled(id: filterID, enabled: true)
        guard IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled else {
            let gatedTargets: [(CopilotProposal, CopilotContext)] = [
                (filterToggleProposal, matchingContext),
                (.setSmartFilterEnabled(id: UUID(), enabled: true), matchingContext),
                (filterToggleProposal, feedContext)
            ]
            for (proposal, context) in gatedTargets {
                XCTAssertThrowsError(
                    try CopilotProposalCoordinator.validate(
                        proposal, context: context,
                        expectedAccountDID: accountDID, currentAccountDID: accountDID
                    )
                ) { error in
                    XCTAssertEqual(error as? CopilotProposalError, .unsupported)
                }
            }
            XCTAssertThrowsError(
                try CopilotProposalCoordinator.validate(
                    filterToggleProposal, context: matchingContext,
                    expectedAccountDID: accountDID, currentAccountDID: "did:plc:other"
                )
            ) { error in
                XCTAssertEqual(error as? CopilotProposalError, .accountChanged)
            }
            return
        }
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                filterToggleProposal,
                context: matchingContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )

        let mismatchedFilterProposal = CopilotProposal.setSmartFilterEnabled(id: UUID(), enabled: true)
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                mismatchedFilterProposal,
                context: matchingContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }

        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                filterToggleProposal,
                context: feedContext,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }
    }
    // MARK: - Deterministic IDs

    func testDeterministicProposalIDs() {
        let draft1 = CopilotProposal.preparePostDraft(text: "Same content")
        let draft2 = CopilotProposal.preparePostDraft(text: "Same content")
        XCTAssertEqual(draft1.id, draft2.id)
        XCTAssertEqual(draft1.id, "draft:Same content")

        let reply = CopilotProposal.prepareReply(uri: "at://post/1", cid: "cid1", text: "Replying")
        XCTAssertEqual(reply.id, "reply:at://post/1:cid1:Replying")

        let follow = CopilotProposal.followActor(actorDID: "did:plc:alice")
        XCTAssertEqual(follow.id, "follow:did:plc:alice")
    }

    // MARK: - Error Descriptions

    func testErrorDescriptions() {
        XCTAssertFalse(CopilotProposalError.accountChanged.errorDescription?.isEmpty ?? true)
        XCTAssertFalse(CopilotProposalError.staleTarget.errorDescription?.isEmpty ?? true)
        XCTAssertFalse(CopilotProposalError.requiresDedicatedFlow.errorDescription?.isEmpty ?? true)
        XCTAssertFalse(CopilotProposalError.unsupported.errorDescription?.isEmpty ?? true)
        XCTAssertFalse(CopilotProposalError.failed.errorDescription?.isEmpty ?? true)
    }

    // MARK: - Wave 3 Task 3.3: Discovered Target Provenance, Validation, Confirmation & 3-Step TOCTOU Fence

    private let validCID = "bafyreie5cvw4ly5exbmswkevvohgmc4uh5u5axhmxj3apcgu5wmlmj7x7i"

    func testValidateAcceptsDiscoveredTargetsInVerifiedTargetsAndRejectsAbsent() throws {
        // Item #4 discovered feed validated via proposalTargetInfo.provenanceIDs
        let feedURI = "at://did:plc:creator/app.bsky.feed.generator/swift4"
        let targetInfo = CopilotProposalTargetInfo(
            targetID: feedURI,
            displayName: "Swift 4",
            subtitle: "by @creator.bsky.social",
            origin: .discoveredInTurn
        )
        let pinProposal = CopilotProposal.pinFeed(uri: feedURI)

        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                pinProposal,
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID,
                verifiedTargets: Set(targetInfo.provenanceIDs)
            )
        )
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                pinProposal,
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID,
                verifiedTargets: []
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }

        // addActorToSpecificList requires BOTH actorDID and viewer-owned listURI in verifiedTargets
        let actorDID = "did:plc:alice"
        let ownListURI = "at://\(accountDID)/app.bsky.graph.list/iosdevs"
        let foreignListURI = "at://did:plc:other/app.bsky.graph.list/otherlist"
        let listInfo = CopilotProposalTargetInfo(
            targetID: actorDID,
            secondaryTargetID: ownListURI,
            displayName: "Alice",
            subtitle: "iOS Devs",
            origin: .discoveredInTurn
        )
        let addListProposal = CopilotProposal.addActorToSpecificList(actorDID: actorDID, listURI: ownListURI)
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                addListProposal,
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID,
                verifiedTargets: Set(listInfo.provenanceIDs)
            )
        )
        // Missing listURI from verifiedTargets fails
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                addListProposal,
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID,
                verifiedTargets: [actorDID]
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }
        // Foreign authority listURI fails even if in verifiedTargets
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                .addActorToSpecificList(actorDID: actorDID, listURI: foreignListURI),
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID,
                verifiedTargets: [actorDID, foreignListURI]
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }

        // deletePost remains strictly attached self-authored .post context only
        let discoveredOwnPostURI = "at://\(accountDID)/app.bsky.feed.post/discovered"
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                .deletePost(uri: discoveredOwnPostURI, cid: validCID),
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID,
                verifiedTargets: [discoveredOwnPostURI]
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .staleTarget)
        }
    }

    func testValidateMutedWordBoundsAndSmartFilterFeatureFlag() throws {
        XCTAssertNoThrow(
            try CopilotProposalCoordinator.validate(
                .addMutedWord(value: "spoilers", targets: ["content", "tag"], actorTarget: "exclude-following", expiresAt: nil),
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID
            )
        )

        let invalidMutedWords: [CopilotProposal] = [
            .addMutedWord(value: "a", targets: ["content"], actorTarget: nil, expiresAt: nil),
            .addMutedWord(value: "   ", targets: ["content"], actorTarget: nil, expiresAt: nil),
            .addMutedWord(value: String(repeating: "x", count: 101), targets: ["content"], actorTarget: nil, expiresAt: nil),
            .addMutedWord(value: "spoilers", targets: [], actorTarget: nil, expiresAt: nil),
            .addMutedWord(value: "spoilers", targets: ["bio"], actorTarget: nil, expiresAt: nil),
            .addMutedWord(value: "spoilers", targets: ["content"], actorTarget: "strangers", expiresAt: nil)
        ]
        for bad in invalidMutedWords {
            XCTAssertThrowsError(
                try CopilotProposalCoordinator.validate(
                    bad,
                    context: .general,
                    expectedAccountDID: accountDID,
                    currentAccountDID: accountDID
                )
            )
        }

        let rule = try SmartFilterRuleCompiler.compileDeterministically(
            "mute reposts from bots",
            accountDID: accountDID,
            targetActorDID: accountDID
        )
        XCTAssertThrowsError(
            try CopilotProposalCoordinator.validate(
                .createSmartFilter(rule),
                context: .general,
                expectedAccountDID: accountDID,
                currentAccountDID: accountDID,
                smartFiltersEnabled: false
            )
        ) { error in
            XCTAssertEqual(error as? CopilotProposalError, .unsupported)
        }
    }

    func testConfirmationTextNamesConcreteDiscoveredTargets() {
        let actorInfo = CopilotProposalTargetInfo(
            targetID: "did:plc:alice",
            displayName: "Alice",
            subtitle: "@alice.bsky.social",
            origin: .discoveredInTurn
        )
        let followText = CopilotProposalCoordinator.confirmationText(
            for: .followActor(actorDID: "did:plc:alice"),
            context: .general,
            targetInfo: actorInfo
        )
        XCTAssertTrue(followText.contains("Alice") || followText.contains("@alice.bsky.social"))

        let feedInfo = CopilotProposalTargetInfo(
            targetID: "at://did:plc:c/app.bsky.feed.generator/swift",
            displayName: "ATProto Dev",
            subtitle: "by @pfrazee.com",
            origin: .discoveredInTurn
        )
        let pinText = CopilotProposalCoordinator.confirmationText(
            for: .pinFeed(uri: feedInfo.targetID),
            context: .general,
            targetInfo: feedInfo
        )
        XCTAssertTrue(pinText.contains("ATProto Dev"))

        let listInfo = CopilotProposalTargetInfo(
            targetID: "did:plc:alice",
            secondaryTargetID: "at://\(accountDID)/app.bsky.graph.list/ios",
            displayName: "Alice",
            subtitle: "iOS Devs",
            origin: .discoveredInTurn
        )
        let listText = CopilotProposalCoordinator.confirmationText(
            for: .addActorToSpecificList(actorDID: "did:plc:alice", listURI: listInfo.secondaryTargetID!),
            context: .general,
            targetInfo: listInfo
        )
        XCTAssertTrue(listText.contains("Alice"))
        XCTAssertTrue(listText.contains("iOS Devs"))

        let mutedText = CopilotProposalCoordinator.confirmationText(
            for: .addMutedWord(value: "spoilers", targets: ["content", "tag"], actorTarget: nil, expiresAt: nil),
            context: .general,
            targetInfo: nil
        )
        XCTAssertTrue(mutedText.contains("spoilers"))
    }

    @MainActor
    func testExecuteConfirmedTOCTOUAccountSwitchAbortsBeforeAnyWrite() async throws {
        let postURI = "at://did:plc:alice/app.bsky.feed.post/toctou1"
        let ownListURI = "at://\(accountDID)/app.bsky.graph.list/toctoulist"

        // Case 1: Account switches during getPosts await for .likePost -> zero createLike / shadow calls
        var activeDID = accountDID
        var writeCount = 0
        var shadowCount = 0
        var env = makeTestEnvironment(
            currentAccountDID: { activeDID },
            fetchPostViewer: { _ in
                activeDID = "did:plc:otherAccount"
                return CopilotPostViewerSnapshot(likeURI: nil, repostURI: nil, bookmarked: false)
            },
            createLikeRecord: { _, _ in
                writeCount += 1
                return try ATProtocolURI(uriString: "at://\(self.accountDID)/app.bsky.feed.like/new1")
            },
            updateLikeShadow: { _, _ in shadowCount += 1 }
        )

        do {
            try await CopilotProposalCoordinator.executeConfirmed(
                .likePost(uri: postURI, cid: validCID),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: [postURI],
                environment: env
            )
            XCTFail("Expected accountChanged error after TOCTOU switch during getPosts")
        } catch let error as CopilotProposalError {
            XCTAssertEqual(error, .accountChanged)
        }
        XCTAssertEqual(writeCount, 0)
        XCTAssertEqual(shadowCount, 0)

        // Case 2: Account switches during getList await for .addActorToSpecificList -> zero addMember calls
        activeDID = accountDID
        var listWriteCount = 0
        env = makeTestEnvironment(
            currentAccountDID: { activeDID },
            fetchListMetadata: { _ in
                activeDID = "did:plc:otherAccount"
                return CopilotListMetadataSnapshot(purpose: .appbskygraphdefscuratelist, creatorDID: self.accountDID)
            },
            addMemberToList: { _, _ in listWriteCount += 1 }
        )

        do {
            try await CopilotProposalCoordinator.executeConfirmed(
                .addActorToSpecificList(actorDID: "did:plc:alice", listURI: ownListURI),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: ["did:plc:alice", ownListURI],
                environment: env
            )
            XCTFail("Expected accountChanged error after TOCTOU switch during getList")
        } catch let error as CopilotProposalError {
            XCTAssertEqual(error, .accountChanged)
        }
        XCTAssertEqual(listWriteCount, 0)
    }

    @MainActor
    func testExecuteConfirmedAgeAccessDeniedThrowsBeforeNetworkOrManagerCalls() async {
        struct AgeDeniedError: Error {}
        let postURI = "at://did:plc:alice/app.bsky.feed.post/age1"
        var networkCalls = 0
        let env = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            requireGeneralContentAccess: { throw AgeDeniedError() },
            fetchPostViewer: { _ in
                networkCalls += 1
                return CopilotPostViewerSnapshot(likeURI: nil, repostURI: nil, bookmarked: false)
            }
        )

        do {
            try await CopilotProposalCoordinator.executeConfirmed(
                .bookmarkPost(uri: postURI, cid: validCID),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: [postURI],
                environment: env
            )
            XCTFail("Expected age access denial")
        } catch is AgeDeniedError {
            XCTAssertEqual(networkCalls, 0)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testExecuteConfirmedAddActorToSpecificListRejectsLiveModlistAndWrongAuthority() async throws {
        let ownListURI = "at://\(accountDID)/app.bsky.graph.list/list1"
        var addCalls = 0

        for rejectedPurpose in [AppBskyGraphDefs.ListPurpose.appbskygraphdefsmodlist, .appbskygraphdefsreferencelist] {
            let env = makeTestEnvironment(
                currentAccountDID: { self.accountDID },
                fetchListMetadata: { _ in
                    CopilotListMetadataSnapshot(purpose: rejectedPurpose, creatorDID: self.accountDID)
                },
                addMemberToList: { _, _ in addCalls += 1 }
            )
            do {
                try await CopilotProposalCoordinator.executeConfirmed(
                    .addActorToSpecificList(actorDID: "did:plc:alice", listURI: ownListURI),
                    context: .general,
                    expectedAccountDID: accountDID,
                    verifiedTargets: ["did:plc:alice", ownListURI],
                    environment: env
                )
                XCTFail("Expected staleTarget for non-curated live list purpose")
            } catch let error as CopilotProposalError {
                XCTAssertEqual(error, .staleTarget)
            }
        }
        XCTAssertEqual(addCalls, 0)

        // Wrong creatorDID on live metadata also rejected
        let wrongOwnerEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchListMetadata: { _ in
                CopilotListMetadataSnapshot(purpose: .appbskygraphdefscuratelist, creatorDID: "did:plc:someoneelse")
            },
            addMemberToList: { _, _ in addCalls += 1 }
        )
        do {
            try await CopilotProposalCoordinator.executeConfirmed(
                .addActorToSpecificList(actorDID: "did:plc:alice", listURI: ownListURI),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: ["did:plc:alice", ownListURI],
                environment: wrongOwnerEnv
            )
            XCTFail("Expected staleTarget for wrong live owner")
        } catch let error as CopilotProposalError {
            XCTAssertEqual(error, .staleTarget)
        }
        XCTAssertEqual(addCalls, 0)

        // Live curated list owned by viewer succeeds
        let okEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchListMetadata: { _ in
                CopilotListMetadataSnapshot(purpose: .appbskygraphdefscuratelist, creatorDID: self.accountDID)
            },
            existingListItemURI: { _, _ in nil },
            addMemberToList: { _, _ in addCalls += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .addActorToSpecificList(actorDID: "did:plc:alice", listURI: ownListURI),
            context: .general,
            expectedAccountDID: accountDID,
            verifiedTargets: ["did:plc:alice", ownListURI],
            environment: okEnv
        )
        XCTAssertEqual(addCalls, 1)

        // Already a member -> idempotent success with zero addMemberToList write
        let existingURI = try ATProtocolURI(uriString: "at://\(accountDID)/app.bsky.graph.listitem/existing1")
        let alreadyMemberEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchListMetadata: { _ in
                CopilotListMetadataSnapshot(purpose: .appbskygraphdefscuratelist, creatorDID: self.accountDID)
            },
            existingListItemURI: { _, _ in existingURI },
            addMemberToList: { _, _ in addCalls += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .addActorToSpecificList(actorDID: "did:plc:alice", listURI: ownListURI),
            context: .general,
            expectedAccountDID: accountDID,
            verifiedTargets: ["did:plc:alice", ownListURI],
            environment: alreadyMemberEnv
        )
        XCTAssertEqual(addCalls, 1)

        // TOCTOU account switch during existingListItemURI await aborts before addMemberToList
        var activeDID = accountDID
        let toctouMemberEnv = makeTestEnvironment(
            currentAccountDID: { activeDID },
            fetchListMetadata: { _ in
                CopilotListMetadataSnapshot(purpose: .appbskygraphdefscuratelist, creatorDID: self.accountDID)
            },
            existingListItemURI: { _, _ in
                activeDID = "did:plc:otherAccount"
                return nil
            },
            addMemberToList: { _, _ in addCalls += 1 }
        )
        do {
            try await CopilotProposalCoordinator.executeConfirmed(
                .addActorToSpecificList(actorDID: "did:plc:alice", listURI: ownListURI),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: ["did:plc:alice", ownListURI],
                environment: toctouMemberEnv
            )
            XCTFail("Expected accountChanged after TOCTOU switch during existingListItemURI")
        } catch let error as CopilotProposalError {
            XCTAssertEqual(error, .accountChanged)
        }
        XCTAssertEqual(addCalls, 1)
    }

    @MainActor
    func testExecuteConfirmedDesiredStateIdempotenceForPostsAndMutedWords() async throws {
        let postURI = "at://did:plc:alice/app.bsky.feed.post/idem1"
        let validPostContext = CopilotContext.post(
            uri: postURI,
            cid: validCID,
            authorDID: "did:plc:alice",
            text: "Hello"
        )
        let existingLike = try ATProtocolURI(uriString: "at://\(accountDID)/app.bsky.feed.like/l1")
        let existingRepost = try ATProtocolURI(uriString: "at://\(accountDID)/app.bsky.feed.repost/r1")

        // 1. Like when already liked -> zero createLike calls; Unlike when already unliked -> zero deleteLike calls
        var likeCreates = 0
        var likeDeletes = 0
        let alreadyLikedEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchPostViewer: { _ in CopilotPostViewerSnapshot(likeURI: existingLike, repostURI: existingRepost, bookmarked: true) },
            createLikeRecord: { _, _ in likeCreates += 1; return existingLike },
            deleteLikeRecord: { _ in likeDeletes += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .likePost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: alreadyLikedEnv
        )
        XCTAssertEqual(likeCreates, 0)

        var repostCreates = 0
        var bookmarkCreates = 0
        let alreadyBookmarkedEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchPostViewer: { _ in CopilotPostViewerSnapshot(likeURI: existingLike, repostURI: existingRepost, bookmarked: true) },
            createRepostRecord: { _, _ in repostCreates += 1; return existingRepost },
            createBookmark: { _, _ in bookmarkCreates += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .repostPost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: alreadyBookmarkedEnv
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .bookmarkPost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: alreadyBookmarkedEnv
        )
        XCTAssertEqual(repostCreates, 0)
        XCTAssertEqual(bookmarkCreates, 0)

        // 2. Unlike / Unrepost / Unbookmark when already absent -> zero deletes
        var repostDeletes = 0
        var bookmarkDeletes = 0
        let emptyViewerEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchPostViewer: { _ in CopilotPostViewerSnapshot(likeURI: nil, repostURI: nil, bookmarked: false) },
            deleteLikeRecord: { _ in likeDeletes += 1 },
            deleteRepostRecord: { _ in repostDeletes += 1 },
            deleteBookmark: { _ in bookmarkDeletes += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .unlikePost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: emptyViewerEnv
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .unrepostPost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: emptyViewerEnv
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .unbookmarkPost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: emptyViewerEnv
        )
        XCTAssertEqual(likeDeletes, 0)
        XCTAssertEqual(repostDeletes, 0)
        XCTAssertEqual(bookmarkDeletes, 0)

        // 3. Hide / Unhide idempotence
        var hiddenSet: Set<String> = [postURI]
        var hideCalls = 0
        var unhideCalls = 0
        var notifyCalls = 0
        let hideEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            isPostHidden: { hiddenSet.contains($0) },
            hidePost: { uri in hideCalls += 1; hiddenSet.insert(uri); return true },
            unhidePost: { uri in unhideCalls += 1; hiddenSet.remove(uri); return true },
            notifyPostVisibilityChanged: { notifyCalls += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .hidePost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: hideEnv
        )
        XCTAssertEqual(hideCalls, 0)
        XCTAssertEqual(notifyCalls, 0)

        try await CopilotProposalCoordinator.executeConfirmed(
            .unhidePost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: hideEnv
        )
        XCTAssertEqual(unhideCalls, 1)
        XCTAssertEqual(notifyCalls, 1)

        // Repeating unhide is idempotent
        try await CopilotProposalCoordinator.executeConfirmed(
            .unhidePost(uri: postURI, cid: validCID),
            context: validPostContext,
            expectedAccountDID: accountDID,
            environment: hideEnv
        )
        XCTAssertEqual(unhideCalls, 1)

        // 4. addMutedWord idempotence
        var mutedWordAdds = 0
        let existingMutedEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchMutedWords: {
                [CopilotExistingMutedWord(value: "Spoilers", targets: ["content", "tag"], actorTarget: nil)]
            },
            addMutedWord: { _, _, _, _, _ in mutedWordAdds += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .addMutedWord(value: "spoilers", targets: ["content", "tag"], actorTarget: nil, expiresAt: nil),
            context: .general,
            expectedAccountDID: accountDID,
            environment: existingMutedEnv
        )
        XCTAssertEqual(mutedWordAdds, 0)

        let freshMutedEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            fetchMutedWords: { [] },
            addMutedWord: { _, _, _, _, _ in mutedWordAdds += 1 }
        )
        try await CopilotProposalCoordinator.executeConfirmed(
            .addMutedWord(value: "spoilers", targets: ["content", "tag"], actorTarget: nil, expiresAt: nil),
            context: .general,
            expectedAccountDID: accountDID,
            environment: freshMutedEnv
        )
        XCTAssertEqual(mutedWordAdds, 1)
    }

    @MainActor
    func testUndoConfirmedEnforcesAgeAccessAccountFenceAndDiscoveredTargets() async throws {
        enum AgeGateError: Error { case restricted }

        let discoveredActor = "did:plc:discovered1234567890"
        let discoveredFeed = "at://did:plc:creator1234567890/app.bsky.feed.generator/swift"
        let rule = FeedFilterRule(
            accountDID: accountDID,
            rawText: "Hide reposts",
            targetActorDID: discoveredActor,
            actorRoles: [.repostActor],
            postKinds: [.repost],
            action: .hide
        )

        // (a) ageAccess refusal blocks .createSmartFilter undo before removeSmartFilter runs.
        var removedFilterIDs: [UUID] = []
        let ageBlockedEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            requireGeneralContentAccess: { throw AgeGateError.restricted },
            removeSmartFilter: { id, _ in removedFilterIDs.append(id) }
        )
        do {
            try await CopilotProposalCoordinator.undoConfirmed(
                .createSmartFilter(rule),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: [discoveredActor],
                smartFiltersEnabled: true,
                environment: ageBlockedEnv
            )
            XCTFail("Expected age gate error on createSmartFilter undo")
        } catch is AgeGateError {
            XCTAssertTrue(removedFilterIDs.isEmpty)
        }

        // (b) isAccountSwitchSuspended / account mismatch throws .accountChanged.
        var unfollowed: [String] = []
        let suspendedEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            isAccountSwitchSuspended: { true },
            unfollowActor: { did in
                unfollowed.append(did)
                return true
            }
        )
        do {
            try await CopilotProposalCoordinator.undoConfirmed(
                .followActor(actorDID: discoveredActor),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: [discoveredActor],
                environment: suspendedEnv
            )
            XCTFail("Expected accountChanged when account switch is suspended")
        } catch let error as CopilotProposalError {
            XCTAssertEqual(error, .accountChanged)
            XCTAssertTrue(unfollowed.isEmpty)
        }

        // (c) Discovered-target undo succeeds with verifiedTargets and throws .staleTarget without it.
        var unsavedFeeds: [String] = []
        var unpinnedFeeds: [String] = []
        let discoveredEnv = makeTestEnvironment(
            currentAccountDID: { self.accountDID },
            freshRelationshipState: { _ in (following: true, muted: false) },
            unfollowActor: { did in
                unfollowed.append(did)
                return true
            },
            unsaveFeed: { uri in unsavedFeeds.append(uri) },
            unpinFeed: { uri in unpinnedFeeds.append(uri) },
            removeSmartFilter: { id, _ in removedFilterIDs.append(id) }
        )

        try await CopilotProposalCoordinator.undoConfirmed(
            .followActor(actorDID: discoveredActor),
            context: .general,
            expectedAccountDID: accountDID,
            verifiedTargets: [discoveredActor],
            environment: discoveredEnv
        )
        try await CopilotProposalCoordinator.undoConfirmed(
            .saveFeed(uri: discoveredFeed),
            context: .general,
            expectedAccountDID: accountDID,
            verifiedTargets: [discoveredFeed],
            environment: discoveredEnv
        )
        try await CopilotProposalCoordinator.undoConfirmed(
            .pinFeed(uri: discoveredFeed),
            context: .general,
            expectedAccountDID: accountDID,
            verifiedTargets: [discoveredFeed],
            environment: discoveredEnv
        )
        try await CopilotProposalCoordinator.undoConfirmed(
            .createSmartFilter(rule),
            context: .general,
            expectedAccountDID: accountDID,
            verifiedTargets: [discoveredActor],
            smartFiltersEnabled: true,
            environment: discoveredEnv
        )

        XCTAssertEqual(unfollowed, [discoveredActor])
        XCTAssertEqual(unsavedFeeds, [discoveredFeed])
        XCTAssertEqual(unpinnedFeeds, [discoveredFeed])
        XCTAssertEqual(removedFilterIDs, [rule.id])

        do {
            try await CopilotProposalCoordinator.undoConfirmed(
                .saveFeed(uri: discoveredFeed),
                context: .general,
                expectedAccountDID: accountDID,
                verifiedTargets: [],
                environment: discoveredEnv
            )
            XCTFail("Expected staleTarget when discovered feed is not in verifiedTargets")
        } catch let error as CopilotProposalError {
            XCTAssertEqual(error, .staleTarget)
        }

        // (d) completedText covers .addMutedWord & .addActorToSpecificList; canUndo excludes them.
        let mutedProposal = CopilotProposal.addMutedWord(value: "spoilers", targets: ["content"], actorTarget: nil, expiresAt: nil)
        let listProposal = CopilotProposal.addActorToSpecificList(
            actorDID: discoveredActor,
            listURI: "at://\(accountDID)/app.bsky.graph.list/3abc"
        )
        XCTAssertFalse(CopilotProposalCoordinator.canUndo(mutedProposal))
        XCTAssertFalse(CopilotProposalCoordinator.canUndo(listProposal))
        XCTAssertTrue(CopilotProposalCoordinator.completedText(for: mutedProposal).contains("spoilers"))
        XCTAssertTrue(
            CopilotProposalCoordinator.completedText(
                for: listProposal,
                targetInfo: CopilotProposalTargetInfo(
                    targetID: discoveredActor,
                    displayName: "Alice",
                    origin: .discoveredInTurn
                )
            ).contains("Alice")
        )
    }

    @MainActor
    private func makeTestEnvironment(
        currentAccountDID: @escaping @MainActor () -> String,
        requireGeneralContentAccess: @escaping @MainActor () throws -> Void = {},
        isAccountSwitchSuspended: @escaping @MainActor () -> Bool = { false },
        freshRelationshipState: @escaping (String) async throws -> (following: Bool, muted: Bool) = { _ in (following: false, muted: false) },
        unfollowActor: @escaping (String) async throws -> Bool = { _ in true },
        fetchPostViewer: @escaping (ATProtocolURI) async throws -> CopilotPostViewerSnapshot = { _ in
            CopilotPostViewerSnapshot(likeURI: nil, repostURI: nil, bookmarked: false)
        },
        createLikeRecord: @escaping (ATProtocolURI, CIDString) async throws -> ATProtocolURI = { _, _ in
            try ATProtocolURI(uriString: "at://did:plc:self/app.bsky.feed.like/1")
        },
        deleteLikeRecord: @escaping (RecordKey) async throws -> Void = { _ in },
        updateLikeShadow: @escaping (String, ATProtocolURI?) async -> Void = { _, _ in },
        createRepostRecord: @escaping (ATProtocolURI, CIDString) async throws -> ATProtocolURI = { _, _ in
            try ATProtocolURI(uriString: "at://did:plc:self/app.bsky.feed.repost/1")
        },
        deleteRepostRecord: @escaping (RecordKey) async throws -> Void = { _ in },
        updateRepostShadow: @escaping (String, ATProtocolURI?) async -> Void = { _, _ in },
        createBookmark: @escaping (ATProtocolURI, CIDString) async throws -> Void = { _, _ in },
        deleteBookmark: @escaping (ATProtocolURI) async throws -> Void = { _ in },
        setBookmarkedShadow: @escaping (String, Bool) async -> Void = { _, _ in },
        isPostHidden: @escaping @MainActor (String) -> Bool = { _ in false },
        hidePost: @escaping (String) async -> Bool = { _ in true },
        unhidePost: @escaping (String) async -> Bool = { _ in true },
        notifyPostVisibilityChanged: @escaping @MainActor () -> Void = {},
        unsaveFeed: @escaping (String) async throws -> Void = { _ in },
        unpinFeed: @escaping (String) async throws -> Void = { _ in },
        fetchMutedWords: @escaping () async throws -> [CopilotExistingMutedWord] = { [] },
        addMutedWord: @escaping (String, [String], String?, Date?, String) async throws -> Void = { _, _, _, _, _ in },
        fetchListMetadata: @escaping (ATProtocolURI) async throws -> CopilotListMetadataSnapshot = { _ in
            CopilotListMetadataSnapshot(purpose: .appbskygraphdefscuratelist, creatorDID: "did:plc:self")
        },
        existingListItemURI: @escaping (String, String) async throws -> ATProtocolURI? = { _, _ in nil },
        addMemberToList: @escaping (String, String) async throws -> Void = { _, _ in },
        removeSmartFilter: @escaping (UUID, String) async throws -> Void = { _, _ in }
    ) -> CopilotProposalExecutionEnvironment {
        CopilotProposalExecutionEnvironment(
            currentAccountDID: currentAccountDID,
            requireGeneralContentAccess: requireGeneralContentAccess,
            isAccountSwitchSuspended: isAccountSwitchSuspended,
            freshRelationshipState: freshRelationshipState,
            followActor: { _ in true },
            unfollowActor: unfollowActor,
            muteActor: { _ in true },
            unmuteActor: { _ in true },
            muteThread: { _ in true },
            unmuteThread: { _ in true },
            fetchPostViewer: fetchPostViewer,
            createLikeRecord: createLikeRecord,
            deleteLikeRecord: deleteLikeRecord,
            updateLikeShadow: updateLikeShadow,
            createRepostRecord: createRepostRecord,
            deleteRepostRecord: deleteRepostRecord,
            updateRepostShadow: updateRepostShadow,
            createBookmark: createBookmark,
            deleteBookmark: deleteBookmark,
            setBookmarkedShadow: setBookmarkedShadow,
            isPostHidden: isPostHidden,
            hidePost: hidePost,
            unhidePost: unhidePost,
            notifyPostVisibilityChanged: notifyPostVisibilityChanged,
            saveFeed: { _ in },
            unsaveFeed: unsaveFeed,
            pinFeed: { _ in },
            unpinFeed: unpinFeed,
            fetchMutedWords: fetchMutedWords,
            addMutedWord: addMutedWord,
            fetchListMetadata: fetchListMetadata,
            existingListItemURI: existingListItemURI,
            addMemberToList: addMemberToList,
            saveSmartFilter: { _ in },
            removeSmartFilter: removeSmartFilter,
            setSmartFilterEnabled: { _, _, _ in true }
        )
    }
}
