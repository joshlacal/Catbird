import Foundation
import Petrel
import Testing
@testable import Catbird

@MainActor
@Suite("StarterPackCuration")
struct StarterPackCurationTests {

  @Test("Multi-page pack paginates and preserves exclusions across pages")
  func multiPagePackPaginationAndExclusions() throws {
    let page1 = try (1...12).map { try makeListItem(index: $0) }
    let page2 = try (13...24).map { try makeListItem(index: $0) }
    let page3 = try (25...30).map { try makeListItem(index: $0) }

    var curation = StarterPackMemberCuration()
    curation.applyInitialPage(items: page1, nextCursor: "cursor-2", reportedTotalCount: 30)

    #expect(curation.loadedMembers.count == 12)
    #expect(curation.hasMorePages == true)
    #expect(curation.totalMemberCount == 30)
    #expect(curation.selectedMemberCount == 30)
    #expect(curation.remainingUnloadedCount == 18)
    #expect(curation.isAllSelected == true)
    #expect(curation.needsRemainingPagesToConfirm == true)
    #expect(curation.confirmedMemberDIDs == nil)

    let excludedPage1 = makeDIDString(3)
    curation.toggleMember(did: excludedPage1)
    #expect(curation.selectedMemberCount == 29)
    #expect(curation.isSelected(did: excludedPage1) == false)

    curation.appendPage(items: page2, requestedCursor: "cursor-2", nextCursor: "cursor-3")
    #expect(curation.loadedMembers.count == 24)
    #expect(curation.remainingUnloadedCount == 6)
    #expect(curation.selectedMemberCount == 29)
    #expect(curation.isSelected(did: excludedPage1) == false)
    #expect(curation.isSelected(did: makeDIDString(15)) == true)

    let excludedPage2 = makeDIDString(15)
    curation.toggleMember(did: excludedPage2)
    curation.appendPage(items: page3, requestedCursor: "cursor-3", nextCursor: nil)

    #expect(curation.loadedMembers.count == 30)
    #expect(curation.hasMorePages == false)
    #expect(curation.needsRemainingPagesToConfirm == false)

    let confirmed = try #require(curation.confirmedMemberDIDs)
    #expect(confirmed.count == 28)
    #expect(!confirmed.contains(excludedPage1))
    #expect(!confirmed.contains(excludedPage2))
    #expect(confirmed.contains(makeDIDString(30)))
  }

  @Test("Finalization honors confirmed selection even if the pack list changes later")
  func finalizationHonorsConfirmedSelectionAcrossListMutations() throws {
    let confirmed = (1...30)
      .filter { $0 != 3 && $0 != 15 }
      .map { makeDIDString($0) }
    let context = StarterPackPendingContext(
      uri: "at://did:plc:creator123/app.bsky.graph.starterpack/multipage",
      cid: "bafyreih3multipagecid",
      name: "Multi-Page Pack",
      listUri: "at://did:plc:creator123/app.bsky.graph.list/multipage",
      selectedMemberDIDs: confirmed,
      selectedMemberCount: confirmed.count
    )
    let roundTripped = try JSONDecoder().decode(
      StarterPackPendingContext.self,
      from: JSONEncoder().encode(context)
    )
    #expect(roundTripped.selectedMemberDIDs == confirmed)

    // Simulate server list mutation: member 30 removed, members 31-35 added
    let mutatedServerList = try (1...35).filter { $0 != 30 }.map { try makeListItem(index: $0) }
    let alreadyFollowedDID = makeDIDString(2)
    var profilesByDID: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
    for didString in confirmed {
      if didString == alreadyFollowedDID {
        profilesByDID[didString] = try makeDetailedProfile(
          didString: didString,
          followingURI: "at://did:plc:currentuser/app.bsky.graph.follow/already"
        )
      } else {
        profilesByDID[didString] = try makeDetailedProfile(didString: didString, includeViewer: false)
      }
    }

    let resolved = StarterPackOnboardingManager.resolveTargetDIDs(
      context: roundTripped,
      fetchedListMembers: mutatedServerList,
      profilesByDID: profilesByDID,
      currentAccountDID: makeDIDString(1)
    ).map { $0.didString() }

    #expect(resolved.count == 26)
    #expect(!resolved.contains(makeDIDString(1)))
    #expect(!resolved.contains(alreadyFollowedDID))
    #expect(!resolved.contains(makeDIDString(3)))
    #expect(!resolved.contains(makeDIDString(15)))
    #expect(resolved.contains(makeDIDString(30)))
    #expect(!resolved.contains(makeDIDString(31)))
    #expect(!resolved.contains(makeDIDString(35)))
  }

  @Test("Clear applies across entire 30-member pack and follows zero accounts")
  func clearAppliesAcrossEntireMultiPagePack() throws {
    let page1 = try (1...12).map { try makeListItem(index: $0) }
    let allThirty = try (1...30).map { try makeListItem(index: $0) }

    var curation = StarterPackMemberCuration()
    curation.applyInitialPage(items: page1, nextCursor: "cursor-2", reportedTotalCount: 30)
    curation.clearAllMembers()

    #expect(curation.selectedMemberCount == 0)
    #expect(curation.isAllSelected == false)
    #expect(curation.needsRemainingPagesToConfirm == false)
    #expect(curation.confirmedMemberDIDs == [])

    let clearedContext = StarterPackPendingContext(
      uri: "at://did:plc:creator123/app.bsky.graph.starterpack/cleared",
      cid: "bafyreih3clearedcid",
      listUri: "at://did:plc:creator123/app.bsky.graph.list/cleared",
      selectedMemberDIDs: curation.confirmedMemberDIDs,
      selectedMemberCount: curation.selectedMemberCount
    )
    let resolved = StarterPackOnboardingManager.resolveTargetDIDs(
      context: clearedContext,
      fetchedListMembers: allThirty,
      currentAccountDID: "did:plc:signedinuser1234567890"
    )
    #expect(resolved.isEmpty)
  }

  @Test("Clear followed by one selection keeps remaining pages unselected and follows only that account")
  func clearFollowedByOneSelection() throws {
    let page1 = try (1...12).map { try makeListItem(index: $0) }
    let page2 = try (13...24).map { try makeListItem(index: $0) }
    let page3 = try (25...30).map { try makeListItem(index: $0) }

    var curation = StarterPackMemberCuration()
    curation.applyInitialPage(items: page1, nextCursor: "cursor-2", reportedTotalCount: 30)
    curation.clearAllMembers()

    let chosenDID = makeDIDString(5)
    curation.toggleMember(did: chosenDID)
    #expect(curation.selectedMemberCount == 1)
    #expect(curation.isSelected(did: chosenDID) == true)
    #expect(curation.needsRemainingPagesToConfirm == false)
    #expect(curation.confirmedMemberDIDs == [chosenDID])

    curation.appendPage(items: page2, requestedCursor: "cursor-2", nextCursor: "cursor-3")
    curation.appendPage(items: page3, requestedCursor: "cursor-3", nextCursor: nil)
    #expect(curation.loadedMembers.count == 30)
    #expect(curation.selectedMemberCount == 1)
    #expect(curation.isSelected(did: chosenDID) == true)
    #expect(curation.isSelected(did: makeDIDString(13)) == false)
    #expect(curation.isSelected(did: makeDIDString(30)) == false)
    #expect(curation.confirmedMemberDIDs == [chosenDID])

    let context = StarterPackPendingContext(
      uri: "at://did:plc:creator123/app.bsky.graph.starterpack/one",
      cid: "bafyreih3onecid",
      listUri: "at://did:plc:creator123/app.bsky.graph.list/one",
      selectedMemberDIDs: curation.confirmedMemberDIDs,
      selectedMemberCount: curation.selectedMemberCount
    )
    let resolved = StarterPackOnboardingManager.resolveTargetDIDs(
      context: context,
      fetchedListMembers: page1 + page2 + page3,
      profilesByDID: [
        chosenDID: try makeDetailedProfile(didString: chosenDID, includeViewer: false)
      ],
      currentAccountDID: "did:plc:signedinuser1234567890"
    ).map { $0.didString() }
    #expect(resolved == [chosenDID])
  }

  @Test("Partial getProfiles response skips omitted accounts and follows returned profiles without viewer metadata")
  func partialGetProfilesResponseSkipsMissingProfiles() throws {
    let returnedDID = makeDIDString(10)
    let omittedDID = makeDIDString(11)
    let context = StarterPackPendingContext(
      uri: "at://did:plc:creator123/app.bsky.graph.starterpack/partial",
      cid: "bafyreih3partialcid",
      listUri: "at://did:plc:creator123/app.bsky.graph.list/partial",
      selectedMemberDIDs: [returnedDID, omittedDID],
      selectedMemberCount: 2
    )
    let partialProfiles: [String: AppBskyActorDefs.ProfileViewDetailed] = [
      returnedDID: try makeDetailedProfile(didString: returnedDID, includeViewer: false)
    ]

    let resolved = StarterPackOnboardingManager.resolveTargetDIDs(
      context: context,
      fetchedListMembers: [],
      profilesByDID: partialProfiles,
      currentAccountDID: "did:plc:signedinuser1234567890"
    ).map { $0.didString() }

    #expect(resolved == [returnedDID])
    #expect(!resolved.contains(omittedDID))
  }

  @Test("Unavailable or incomplete member data shows zero confirmed people and follows zero accounts")
  func unavailableAndIncompleteMemberData() throws {
    let serverMembers = try (1...20).map { try makeListItem(index: $0) }

    var failedCuration = StarterPackMemberCuration()
    failedCuration.markMembersUnavailable(message: StarterPackMemberCuration.unavailableMembersDefaultMessage)
    #expect(failedCuration.totalMemberCount == 0)
    #expect(failedCuration.selectedMemberCount == 0)
    #expect(failedCuration.hasMorePages == false)
    #expect(failedCuration.confirmedMemberDIDs == [])

    let failedContext = StarterPackPendingContext(
      uri: "at://did:plc:creator123/app.bsky.graph.starterpack/failedlist",
      cid: "bafyreih3failedcid",
      listUri: "at://did:plc:creator123/app.bsky.graph.list/failedlist",
      feedUris: ["at://did:plc:creator123/app.bsky.feed.generator/feed1"],
      selectedMemberDIDs: failedCuration.confirmedMemberDIDs,
      selectedMemberCount: failedCuration.selectedMemberCount
    )
    let resolvedFailed = StarterPackOnboardingManager.resolveTargetDIDs(
      context: failedContext,
      fetchedListMembers: serverMembers,
      currentAccountDID: "did:plc:signedinuser1234567890"
    )
    #expect(resolvedFailed.isEmpty)
    #expect(failedContext.curatedSummaryText == "1 Feed")

    var incompleteCuration = StarterPackMemberCuration()
    incompleteCuration.applyInitialPage(items: [], nextCursor: nil, reportedTotalCount: 30)
    if case .unavailable = incompleteCuration.loadStatus {
      // Expected
    } else {
      Issue.record("Expected incomplete list response to transition to .unavailable")
    }
    #expect(incompleteCuration.selectedMemberCount == 0)
    #expect(incompleteCuration.confirmedMemberDIDs == [])

    var paginated = StarterPackMemberCuration()
    paginated.applyInitialPage(items: Array(serverMembers.prefix(12)), nextCursor: "cursor-2", reportedTotalCount: 20)
    paginated.markPageLoadFailed(message: "Network timeout")
    #expect(paginated.pageLoadError == "Network timeout")
    paginated.appendPage(items: Array(serverMembers.dropFirst(12)), requestedCursor: "cursor-2", nextCursor: nil)
    #expect(paginated.pageLoadError == nil)
    #expect(paginated.loadedMembers.count == 20)
  }

  @Test("Older saved StarterPackPendingContext without selectedMemberDIDs retains original follow-all behavior")
  func legacySavedContextRetainsOriginalFollowAllBehavior() throws {
    let legacyJSON = """
      {
        "uri": "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vlegacy",
        "cid": "bafyreih3legacycid",
        "name": "Legacy Pack",
        "listUri": "at://did:plc:creator123/app.bsky.graph.list/3k2vlegacy"
      }
      """
    let decodedLegacy = try JSONDecoder().decode(
      StarterPackPendingContext.self,
      from: Data(legacyJSON.utf8)
    )
    #expect(decodedLegacy.selectedMemberDIDs == nil)
    #expect(decodedLegacy.excludedMemberDIDs == nil)
    #expect(decodedLegacy.selectedMemberCount == nil)
    #expect(decodedLegacy.curatedSummaryText == nil)
    #expect(decodedLegacy.entryIntent == .signup)

    let members = try [
      makeListItem(index: 1),
      makeListItem(index: 2),
      makeListItem(index: 3, optedOut: true),
      makeListItem(index: 4)
    ]
    let resolved = StarterPackOnboardingManager.resolveTargetDIDs(
      context: decodedLegacy,
      fetchedListMembers: members,
      currentAccountDID: makeDIDString(1)
    ).map { $0.didString() }

    #expect(resolved == [makeDIDString(2), makeDIDString(4)])
  }
}

extension StarterPackCurationTests {
  private func makeDIDString(_ index: Int) -> String {
    let suffix = String(format: "%024d", index)
    return "did:plc:\(suffix)"
  }

  private func makeListItem(
    index: Int,
    optedOut: Bool? = nil
  ) throws -> AppBskyGraphDefs.ListItemView {
    let did = try DID(didString: makeDIDString(index))
    let handle = try Handle(handleString: "member\(index).bsky.social")
    let profile = AppBskyActorDefs.ProfileView(
      did: did,
      handle: handle,
      displayName: "Member \(index)",
      pronouns: nil,
      description: nil,
      avatar: nil,
      associated: nil,
      indexedAt: nil,
      createdAt: nil,
      viewer: nil,
      labels: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let itemURI = try ATProtocolURI(
      uriString: "at://did:plc:creator1234567890abcde1/app.bsky.graph.listitem/item\(index)"
    )
    return AppBskyGraphDefs.ListItemView(
      uri: itemURI,
      subject: profile,
      subjectOptedOut: optedOut
    )
  }

  private func makeDetailedProfile(
    didString: String,
    followingURI: String? = nil,
    muted: Bool? = nil,
    blockedBy: Bool? = nil,
    includeViewer: Bool = true
  ) throws -> AppBskyActorDefs.ProfileViewDetailed {
    let did = try DID(didString: didString)
    let handle = try Handle(handleString: "user.bsky.social")
    let viewer: AppBskyActorDefs.ViewerState?
    if includeViewer {
      let following = try followingURI.map { try ATProtocolURI(uriString: $0) }
      viewer = AppBskyActorDefs.ViewerState(
        muted: muted,
        blockedBy: blockedBy,
        following: following
      )
    } else {
      viewer = nil
    }
    return AppBskyActorDefs.ProfileViewDetailed(
      did: did,
      handle: handle,
      displayName: "User",
      viewer: viewer
    )
  }
}
