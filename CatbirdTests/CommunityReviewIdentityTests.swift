import Foundation
import Testing

@testable import Catbird

@MainActor
private final class IdentityReviewFixture {
  typealias Target = CommunityReviewTarget
  let account = ReviewAccount()
  let did = "did:plc:person"
  let uri = "at://did:plc:creator/app.bsky.feed.generator/art"
  var permitted = true
  var failed = false
  var following = false
  var handle = "art.example"
  var creator = "studio.example"

  var person: HydratedRecommendedProfile {
    .init(did: did, handle: handle, displayName: "Artist", bio: "Sketches", alreadyFollowing: following)
  }

  var feed: HydratedFeedOption {
    .init(uri: uri, displayName: "Art", creatorHandle: creator, description: "New work", communityTitle: "Drawing")
  }

  func session() -> CommunityReviewSession {
    let identity = CommunityReviewIdentity(people: [person], feeds: [feed])
    let dependencies = CommunityReviewDependencies(
      accountDID: account.did, isCurrent: { self.account.active },
      inspect: { targets, _ in
        var results: [Target: CommunityReviewEligibility] = [:]
        let latest = CommunityVisibility.Resolved(
          people: [self.person], feeds: [self.feed], peopleFailed: self.failed)
        for target in targets {
          let follow = target == .follow(self.did)
          let check =
            follow
            ? CommunityReviewEligibility.person(
              self.did, profiles: latest.people, failed: latest.peopleFailed, permitted: self.permitted)
            : self.account.checks[target] ?? .ready
          results[target] = identity.validate(
            check, target: target, permitted: !follow || self.permitted, resolved: latest, purpose: .review)
        }
        return results
      },
      submit: account.dependencies.submit,
      receipts: account.store, identity: identity, sourceID: { _ in 42 })
    return CommunityReviewSession(
      accountDID: account.did, catalogVersion: account.version, people: [person], feeds: [feed],
      dependencies: dependencies)
  }

  func reviewed() async throws -> CommunityReviewSession {
    let session = self.session()
    await session.load()
    session.toggle(.follow(did))
    session.toggle(.pin(uri))
    await session.preview()
    _ = try #require(session.review)
    return session
  }
}

@MainActor
struct CommunityReviewIdentityTests {
  @Test("A vanished suggestion can settle an uncertain follow without displaying or replaying it")
  func omittedButFollowed() async throws {
    let demo = IdentityReviewFixture()
    let follow = CommunityReviewTarget.follow(demo.did)
    let pin = CommunityReviewTarget.pin(demo.uri)
    let session = try await demo.reviewed()
    let review = try #require(session.review)
    demo.account.timeouts = [follow]
    demo.account.fail = [pin]
    await session.apply(review)
    #expect(demo.account.calls == [follow, pin])
    #expect(review.followStatus(demo.did) == .checking)
    demo.permitted = false
    demo.following = true
    await session.load()
    #expect(review.followStatus(demo.did) == .confirmed)
    #expect(!review.canDisplay(follow))
    let original = try #require(review.people.first)
    #expect(!CommunityProfileInspection.canInspect(original, in: session))
    #expect(review.pinStatus(demo.uri) == .failed)
    await session.retry(follow, in: review)
    #expect(demo.account.calls == [follow, pin])
    demo.account.fail.remove(pin)
    await session.retry(pin, in: review)
    #expect(demo.account.calls == [follow, pin, pin])
    #expect(review.pinStatus(demo.uri) == .confirmed)
    #expect(!review.hasUnresolved)
  }

  @Test("A changed handle cannot inherit the old approval, while an unrelated feed still applies")
  func changedHandleBeforeApply() async throws {
    let demo = IdentityReviewFixture()
    let session = try await demo.reviewed()
    let review = try #require(session.review)
    demo.handle = "changed.example"
    await session.apply(review)
    #expect(review.followStatus(demo.did) == .unavailable)
    #expect(!review.canDisplay(.follow(demo.did)))
    #expect(demo.account.calls == [.pin(demo.uri)])
    #expect(CommunityReviewView.canManagePin(demo.uri, in: session))
    demo.creator = "renamed.example"
    await session.load()
    #expect(review.pinStatus(demo.uri) == .confirmed)
    #expect(!CommunityReviewView.canManagePin(demo.uri, in: session))
    #expect(!review.canDisplay(.pin(demo.uri)))
    session.end()
    let fresh = demo.session()
    await fresh.load()
    #expect(fresh.current.canDisplay(.follow(demo.did)))
    #expect(fresh.current.followStatus(demo.did) == .pending)
    #expect(fresh.selection.isEmpty)
    #expect(demo.account.calls == [.pin(demo.uri)])
  }

  @Test("A read failure hides the row only until the next successful check")
  func transientFailureAndSwitch() async {
    let demo = IdentityReviewFixture()
    let session = demo.session()
    demo.failed = true
    await session.load()
    #expect(session.current.followStatus(demo.did) == .checking)
    #expect(!CommunityProfileInspection.canInspect(demo.person, in: session))
    demo.failed = false
    await session.load()
    #expect(session.current.followStatus(demo.did) == .pending)
    #expect(CommunityProfileInspection.canInspect(demo.person, in: session))
    demo.account.active = false
    #expect(!session.current.canDisplay(.follow(demo.did)))
    #expect(!CommunityProfileInspection.canInspect(demo.person, in: session))
    #expect(demo.account.calls.isEmpty)
  }

  @Test("Identity covers visible profile details and exact records, not engagement counts")
  func displayedFields() {
    let demo = IdentityReviewFixture()
    let actor = demo.person
    let target = CommunityReviewTarget.follow(actor.did)
    func validate(_ latest: HydratedRecommendedProfile) -> CommunityReviewEligibility {
      CommunityReviewIdentity(people: [actor], feeds: []).validate(
        .ready, target: target, permitted: true, resolved: .init(people: [latest]), purpose: .profile)
    }
    func changed(did: String? = nil, name: String? = nil, bio: String? = nil, avatar: URL? = nil)
      -> HydratedRecommendedProfile
    {
      .init(
        did: did ?? actor.did, handle: actor.handle, displayName: name ?? actor.displayName, bio: bio ?? actor.bio,
        avatarURL: avatar, followersCount: 123)
    }
    #expect(validate(changed()) == .ready)
    #expect(validate(changed(did: "did:plc:other")) == .unavailable)
    #expect(validate(changed(name: "Changed")) == .unavailable)
    #expect(validate(changed(bio: "Other")) == .unavailable)
    #expect(validate(changed(avatar: URL(string: "https://images.example/avatar"))) == .unavailable)
    let reassigned = CommunityReviewIdentity(people: [actor], feeds: [])
    let refused = reassigned.validate(
      .alreadySatisfied, target: target, permitted: false, resolved: .init(people: [actor]), purpose: .profile)
    #expect(refused == .unavailable)
  }

  @Test("Feed rechecks carry no local community title and may return different counts")
  func feedDisplayValues() {
    let demo = IdentityReviewFixture()
    let item = demo.feed
    let target = CommunityReviewTarget.pin(item.uri)
    let identity = CommunityReviewIdentity(people: [], feeds: [item])
    func validate(_ text: String) -> CommunityReviewEligibility {
      let latest = HydratedFeedOption(
        uri: item.uri, displayName: item.displayName, creatorHandle: item.creatorHandle, description: text,
        likeCount: 123, communityTitle: "")
      return identity.validate(
        .ready, target: target, permitted: true, resolved: .init(feeds: [latest]), purpose: .review)
    }
    #expect(validate(item.description) == .ready)
    #expect(validate("Edited") == .unavailable)
    #expect(!identity.canDisplay(target))
    #expect(validate(item.description) == .unavailable)
  }
}
