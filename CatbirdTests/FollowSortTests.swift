import Testing
@testable import Catbird

@MainActor
struct FollowSortTests {
  @Test func defaultIsProfileSpecificAndDoesNotOverrideSelection() {
    let own = FollowViewModel(client: nil, userDID: "did:web:alice.test")
    own.setDefaultOrder(viewer: "did:web:alice.test")
    #expect(own.order == .latest)
    own.selectOrder(.top)
    own.setDefaultOrder(viewer: "did:web:alice.test")
    #expect(own.order == .top)

    let other = FollowViewModel(client: nil, userDID: "did:web:bob.test")
    other.setDefaultOrder(viewer: "did:web:alice.test")
    #expect(other.order == .top)
    other.selectOrder(.latest)
    #expect(other.order == .latest)
    #expect(!other.hasMoreFollowers && !other.hasMoreFollows)
  }
}
