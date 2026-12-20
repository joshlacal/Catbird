import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@Suite("MLS conversation display title")
struct MLSConversationDisplayTitleTests {
  private static let me = "did:plc:selfaccount"
  private static let alice = "did:plc:alice"
  private static let bob = "did:plc:bob"
  private static let carol = "did:plc:carol"
  private static let dave = "did:plc:dave"

  private static func person(
    _ did: String,
    handle: String,
    displayName: String? = nil
  ) -> MLSParticipantViewModel {
    MLSParticipantViewModel(id: did, handle: handle, displayName: displayName, avatarURL: nil)
  }

  @Test("A one-on-one chat shows the other person's current name, not the stored title")
  func oneOnOneUsesCurrentProfileName() {
    let title = MLSConversationDisplayTitle.resolve(
      storedTitle: "Alice Old Name",
      participants: [
        Self.person(Self.me, handle: "me.bsky.social", displayName: "Me"),
        Self.person(Self.alice, handle: "alice.bsky.social", displayName: "Alice New Name"),
      ],
      currentUserDID: Self.me
    )
    #expect(title == "Alice New Name")
  }

  @Test("A one-on-one chat falls back to the handle when the person has no display name")
  func oneOnOneUsesHandleWithoutDisplayName() {
    let title = MLSConversationDisplayTitle.resolve(
      storedTitle: nil,
      participants: [Self.person(Self.alice, handle: "alice.bsky.social", displayName: "  ")],
      currentUserDID: Self.me
    )
    #expect(title == "alice.bsky.social")
  }

  @Test("A stored title stands in while the other person's profile is still loading")
  func oneOnOneKeepsStoredTitleUntilProfileLoads() {
    let title = MLSConversationDisplayTitle.resolve(
      storedTitle: "Alice",
      participants: [Self.person(Self.alice, handle: Self.alice)],
      currentUserDID: Self.me
    )
    #expect(title == "Alice")
  }

  @Test("Device-qualified identities of one account count as one person")
  func deviceIdentitiesCollapseToOneAccount() {
    let participants = [
      Self.person("\(Self.alice)#device-1", handle: "alice.bsky.social", displayName: "Alice"),
      Self.person("\(Self.alice)#device-2", handle: "alice.bsky.social", displayName: "Alice"),
      Self.person("\(Self.me)#device-9", handle: "me.bsky.social", displayName: "Me"),
    ]
    #expect(MLSConversationDisplayTitle.isOneOnOne(participants, currentUserDID: Self.me))
    let title = MLSConversationDisplayTitle.resolve(
      storedTitle: "Me",
      participants: participants,
      currentUserDID: Self.me
    )
    #expect(title == "Alice")
  }

  @Test("A group with a title keeps it")
  func titledGroupKeepsTitle() {
    let title = MLSConversationDisplayTitle.resolve(
      storedTitle: "Book club",
      participants: [
        Self.person(Self.alice, handle: "alice.bsky.social", displayName: "Alice"),
        Self.person(Self.bob, handle: "bob.bsky.social", displayName: "Bob"),
      ],
      currentUserDID: Self.me
    )
    #expect(title == "Book club")
  }

  @Test("An untitled group lists the first three names")
  func untitledGroupListsNames() {
    let title = MLSConversationDisplayTitle.resolve(
      storedTitle: "   ",
      participants: [
        Self.person(Self.alice, handle: "alice.bsky.social", displayName: "Alice"),
        Self.person(Self.bob, handle: "bob.bsky.social"),
        Self.person(Self.carol, handle: "carol.bsky.social", displayName: "Carol"),
        Self.person(Self.dave, handle: "dave.bsky.social", displayName: "Dave"),
      ],
      currentUserDID: Self.me
    )
    #expect(title == "Alice, bob.bsky.social, Carol")
  }

  @Test("Nothing to show returns nil so the caller can use its placeholder")
  func emptyConversationReturnsNil() {
    let title = MLSConversationDisplayTitle.resolve(
      storedTitle: nil,
      participants: [Self.person(Self.me, handle: "me.bsky.social", displayName: "Me")],
      currentUserDID: Self.me
    )
    #expect(title == nil)
  }

  @Test("A renamed profile replaces the copy a chat already shows")
  func renamedProfileReplacesExistingCopy() {
    let avatar = URL(string: "https://cdn.example/avatar.jpg")
    let old = MLSProfileEnricher.ProfileData(
      did: Self.alice, handle: "alice.bsky.social", displayName: "Alice Old", avatarURL: avatar
    )
    let renamed = MLSProfileEnricher.ProfileData(
      did: Self.alice, handle: "alice.bsky.social", displayName: "Alice New", avatarURL: avatar
    )
    let withoutAvatar = MLSProfileEnricher.ProfileData(
      did: Self.alice, handle: "alice.bsky.social", displayName: "Alice Old", avatarURL: nil
    )
    #expect(MLSProfileEnricher.ProfileData.shouldReplace(old, with: renamed))
    #expect(MLSProfileEnricher.ProfileData.shouldReplace(nil, with: old))
    #expect(!MLSProfileEnricher.ProfileData.shouldReplace(old, with: old))
    #expect(!MLSProfileEnricher.ProfileData.shouldReplace(old, with: withoutAvatar))
  }
}
