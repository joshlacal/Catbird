import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Post share chat list")
@MainActor
struct PostShareDirectoryTests {
  private let viewer = "did:plc:viewer"

  private func chat(
    _ route: PostShareTarget.Route, title: String = "Maya", at seconds: TimeInterval? = nil,
    terms: [String] = [], recipient: String? = nil, unavailable: String? = nil
  ) -> PostShareTarget {
    PostShareTarget(
      route: route, title: title, subtitle: nil, avatar: .group([], imageData: nil),
      lastActivity: seconds.map(Date.init(timeIntervalSince1970:)), searchTerms: terms,
      directRecipientDID: recipient, unavailableReason: unavailable)
  }

  @Test("Encrypted chats go in by newest message and Bluesky keeps its own order")
  func mergesByActivity() {
    let merged = PostShareTarget.merged(
      bluesky: [
        chat(.bluesky(conversationID: "b1"), at: 50), chat(.bluesky(conversationID: "b2"), at: 60),
        chat(.bluesky(conversationID: "b3"))
      ],
      encrypted: [
        chat(.encrypted(conversationID: "e1"), at: 10), chat(.encrypted(conversationID: "e2"), at: 100),
        chat(.encrypted(conversationID: "e3"))
      ])
    #expect(
      merged.map(\.route) == [
        .encrypted(conversationID: "e2"), .bluesky(conversationID: "b1"), .bluesky(conversationID: "b2"),
        .encrypted(conversationID: "e1"), .bluesky(conversationID: "b3"), .encrypted(conversationID: "e3")
      ])
  }

  @Test("The grid leaves out chats that can't receive a post, and search explains them")
  func unavailableChats() {
    let locked = chat(.bluesky(conversationID: "b"), title: "Locked", unavailable: "This chat is locked")
    let directory = PostShareDirectory(targets: [chat(.bluesky(conversationID: "a")), locked])
    #expect(directory.recents.map(\.title) == ["Maya"])
    #expect(directory.matches("lock") == [locked])
  }

  @Test("Search matches names and handles, with or without @")
  func matching() {
    let directory = PostShareDirectory(targets: [chat(.bluesky(conversationID: "a"), terms: ["maya.test"])])
    #expect(directory.matches(" @maya.te").count == 1)
    #expect(directory.matches("MAY").count == 1)
    #expect(directory.matches("theo").isEmpty)
  }

  @Test("People who already have a chat aren't listed twice")
  func newPeople() {
    let river = SocialActionsFixtureData.post.author
    #expect(PostShareDirectory(targets: []).newPeople(from: [river]).map(\.title) == ["River"])
    let existing = chat(.bluesky(conversationID: "a"), recipient: river.did.didString())
    #expect(PostShareDirectory(targets: [existing]).newPeople(from: [river]).isEmpty)
  }

  @Test("Someone whose request hasn't been answered is listed but can't be picked")
  func unansweredRequest() {
    let river = SocialActionsFixtureData.post.author
    let directory = PostShareDirectory(targets: [])
    directory.requestDIDs = [river.did.didString()]
    #expect(directory.newPeople(from: [river]).map(\.isAvailable) == [false])
  }

  @Test("The first list waits briefly for encrypted chats, then shows what it has")
  func placeholders() async {
    let directory = PostShareDirectory()
    directory.setBluesky([chat(.bluesky(conversationID: "a"))])
    #expect(directory.showsPlaceholders)
    await directory.holdFirstList()
    #expect(!directory.showsPlaceholders)
    #expect(directory.recents.count == 1)
  }

  @Test("An empty account shows placeholders only while something may arrive")
  func emptyAccount() {
    let directory = PostShareDirectory()
    directory.stopWaiting()
    #expect(!directory.showsPlaceholders)
    directory.isLoadingBluesky = true
    #expect(directory.showsPlaceholders)
    directory.isLoadingBluesky = false
    directory.setEncryptedState(.loading)
    #expect(directory.showsPlaceholders)
    directory.setEncryptedState(.failed)
    #expect(!directory.showsPlaceholders)
  }

  @Test("An encrypted chat is named by its people and says it is encrypted")
  func encryptedMapping() {
    func member(_ id: String, _ name: String?) -> MLSParticipantViewModel {
      MLSParticipantViewModel(id: id, handle: "\(id.suffix(4)).test", displayName: name, avatarURL: nil)
    }
    let conversation = MLSConversationModel(
      row: MLSConversationRow(
        conversationId: "11111111-1111-4111-8111-111111111111", groupId: Data(repeating: 1, count: 16),
        generation: 1, epoch: 1, lastSeq: 1, sequencerDid: viewer, spaceUri: nil, title: nil, unreadCount: 0,
        updatedAtMs: 1_000_000),
      currentUserDID: viewer)
    let viewerMember = member(viewer, "Me")
    let pair = PostShareTarget(
      encrypted: conversation, participants: [viewerMember, member("did:plc:maya", "Maya")], currentUserDID: viewer)
    #expect(pair.title == "Maya")
    #expect(pair.isEncrypted)
    #expect(pair.isAvailable)
    #expect(pair.accessibilityLabel == "Maya, encrypted chat")
    #expect(
      pair.avatar
        == .person(url: nil, displayName: "Maya", handle: "maya.test", did: "did:plc:maya", labels: nil))
    let group = PostShareTarget(
      encrypted: conversation,
      participants: [
        viewerMember, member("did:plc:maya", "Maya"), member("did:plc:theo", nil), member("did:plc:inez", "Inez")
      ],
      currentUserDID: viewer)
    #expect(group.title == "Maya, @theo.test +1")
    let alone = PostShareTarget(encrypted: conversation, participants: [viewerMember], currentUserDID: viewer)
    #expect(!alone.isAvailable)
    let removed = PostShareTarget(
      encrypted: conversation, participants: [member("did:plc:maya", "Maya"), member("did:plc:theo", nil)],
      currentUserDID: viewer)
    #expect(removed.unavailableReason == PostShareTarget.removedReason)
    let unknown = PostShareTarget(encrypted: conversation, participants: nil, currentUserDID: viewer)
    #expect(unknown.isAvailable, "Not knowing who is in a chat is no reason to refuse it")
  }

  @Test("Encrypted unlock is offered only while enabled and not yet ready")
  func encryptedUnlockAvailability() {
    let directory = PostShareDirectory(targets: [], encrypted: .off)
    #expect(!directory.offersEncryptedUnlock)
    directory.setEncryptedState(.closed)
    #expect(directory.offersEncryptedUnlock)
    directory.setEncryptedState(.loading)
    #expect(directory.offersEncryptedUnlock)
    directory.setEncryptedState(.failed)
    #expect(directory.offersEncryptedUnlock)
    directory.setEncryptedState(.ready)
    #expect(!directory.offersEncryptedUnlock)
  }

  @Test("Searching finds encrypted groups immediately once encrypted chats unlock")
  func searchMatchesAfterUnlock() {
    let directory = PostShareDirectory(
      targets: [chat(.bluesky(conversationID: "b1"), title: "Theo Lindqvist")],
      encrypted: .closed)
    #expect(directory.offersEncryptedUnlock)
    #expect(directory.matches("birders").isEmpty)

    directory.setEncryptedState(.loading)
    #expect(directory.offersEncryptedUnlock)

    directory.setEncrypted([chat(.encrypted(conversationID: "e1"), title: "Saturday Birders")])
    directory.setEncryptedState(.ready)
    #expect(!directory.offersEncryptedUnlock)
    #expect(directory.matches("birders").map(\.title) == ["Saturday Birders"])
  }
}
