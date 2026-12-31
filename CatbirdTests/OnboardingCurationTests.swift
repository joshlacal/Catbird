import Foundation
import Petrel
import Testing
@testable import Catbird

@MainActor
@Suite("OnboardingCuration")
struct OnboardingCurationTests {

  @Test("StarterPackPendingContext round-trips curated exclusions, selectedMemberCount, and filtered feedUris")
  func starterPackPendingContextCuratedSelectionRoundTrip() throws {
    let excluded: Set<String> = [
      "did:plc:excluded1111111111111111",
      "did:plc:excluded2222222222222222"
    ]
    let curatedFeeds = [
      "at://did:plc:creator123/app.bsky.feed.generator/swiftui-weekly",
      "at://did:plc:creator123/app.bsky.feed.generator/ios-design"
    ]
    let context = StarterPackPendingContext(
      uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vcurated",
      cid: "bafyreih3curatedcid",
      name: "Indie iOS & Swift Craft",
      creatorDID: "did:plc:creator123",
      listUri: "at://did:plc:creator123/app.bsky.graph.list/3k2vlist",
      feedUris: curatedFeeds,
      entryIntent: .signup,
      excludedMemberDIDs: excluded,
      selectedMemberCount: 12
    )

    let encoded = try JSONEncoder().encode(context)
    let decoded = try JSONDecoder().decode(StarterPackPendingContext.self, from: encoded)
    #expect(decoded == context)
    #expect(decoded.excludedMemberDIDs == excluded)
    #expect(decoded.selectedMemberCount == 12)
    #expect(decoded.feedUris == curatedFeeds)
    #expect(decoded.curatedSummaryText == "12 People & 2 Feeds")

    let peopleOnly = StarterPackPendingContext(
      uri: context.uri,
      cid: context.cid,
      feedUris: [],
      selectedMemberCount: 1
    )
    #expect(peopleOnly.curatedSummaryText == "1 Person")

    let feedsOnly = StarterPackPendingContext(
      uri: context.uri,
      cid: context.cid,
      feedUris: ["at://did:plc:creator123/app.bsky.feed.generator/only"],
      selectedMemberCount: 0
    )
    #expect(feedsOnly.curatedSummaryText == "1 Feed")
  }

  @Test("StarterPackOnboardingManager.filterTargetMembers excludes deselected DIDs and preserves all when nil")
  func starterPackFilterTargetMembersExcludesDeselectedDIDs() throws {
    let did1 = "did:plc:member111111111111111111"
    let did2 = "did:plc:member222222222222222222"
    let did3 = "did:plc:member333333333333333333"
    let did4 = "did:plc:member444444444444444444"
    let items = try [
      makeListItem(didString: did1, index: 1),
      makeListItem(didString: did2, index: 2),
      makeListItem(didString: did3, index: 3),
      makeListItem(didString: did4, index: 4)
    ]

    // Legacy nil exclusions follow every eligible member
    let unfiltered = StarterPackOnboardingManager.filterTargetMembers(items, excludedMemberDIDs: nil)
    #expect(unfiltered.map { $0.subject.did.didString() } == [did1, did2, did3, did4])

    // Excluding 2 DIDs skips exactly those 2 during bulk follow
    let excluded: Set<String> = [did2, did4]
    let curated = StarterPackOnboardingManager.filterTargetMembers(items, excludedMemberDIDs: excluded)
    #expect(curated.map { $0.subject.did.didString() } == [did1, did3])
  }

  @Test("SignupQueuedView.queueProgress computes forward poll progress cleanly")
  func signupQueuedViewProgressCalculation() {
    #expect(SignupQueuedView.queueProgress(initial: nil, current: 42) == 0)
    #expect(SignupQueuedView.queueProgress(initial: 42, current: 42) == 0)
    #expect(SignupQueuedView.queueProgress(initial: 101, current: 51) == 0.5)
    #expect(SignupQueuedView.queueProgress(initial: 42, current: 1) == 1.0)
    #expect(SignupQueuedView.queueProgress(initial: 1, current: 1) == 1.0)
  }

  private func makeListItem(didString: String, index: Int) throws -> AppBskyGraphDefs.ListItemView {
    let did = try DID(didString: didString)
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
    return AppBskyGraphDefs.ListItemView(uri: itemURI, subject: profile)
  }
}
