import Foundation
import Petrel
import Testing

@testable import Catbird

// Subject builders: how labels on accounts and profile records reach a decision
// (port of subjects/account.ts and profile.ts).

@Suite("Moderation: subjects")
struct ModerationSubjectsTests {
  private let options = ModerationFixtures.options(adult: true, settings: ["porn": .hide, "nudity": .warn])

  // MARK: Account versus profile labels

  @Test("moderateAccount uses account labels only; moderateProfile merges account and profile-record labels")
  func accountAndProfileSplit() throws {
    let labels = [
      try ModerationFixtures.accountLabel("porn", name: "alice"),
      try ModerationFixtures.profileLabel("nudity", name: "alice"),
    ]
    let subject = try ModerationFixtures.profile("alice", labels: labels)

    let account = Moderation.moderateAccount(subject, options: options)
    #expect(account.causes.compactMap { $0.labelCause?.label.val } == ["porn"])
    #expect(account.causes.compactMap { $0.labelCause?.target } == [.account])

    let both = Moderation.moderateProfile(subject, options: options)
    #expect(both.causes.compactMap { $0.labelCause?.label.val } == ["porn", "nudity"])
    #expect(both.did?.didString() == "did:web:alice.test")
  }

  @Test("Every profile view type conforms and behaves the same")
  func profileConformances() throws {
    let label = try ModerationFixtures.accountLabel("porn", name: "alice")
    let did = try DID(didString: "did:web:alice.test")
    let handle = try Handle(handleString: "alice.test")

    let basic = try ModerationFixtures.profile("alice", labels: [label])
    let view = AppBskyActorDefs.ProfileView(did: did, handle: handle, labels: [label])
    let detailed = AppBskyActorDefs.ProfileViewDetailed(did: did, handle: handle, labels: [label])
    let chat = ChatBskyActorDefs.ProfileViewBasic(did: did, handle: handle, labels: [label])

    func hidden(_ subject: some ModerationSubjectProfile) -> Bool {
      #expect(subject.did.didString() == "did:web:alice.test")
      return Moderation.moderateAccount(subject, options: options).ui(.profileList).filter
    }
    #expect(hidden(basic))
    #expect(hidden(view))
    #expect(hidden(detailed))
    #expect(hidden(chat))
  }

  @Test("An account with no labels yields an empty decision that still carries its DID")
  func emptyAccount() throws {
    let decision = Moderation.moderateProfile(try ModerationFixtures.profile("self"), options: options)
    #expect(decision.isEmpty)
    #expect(decision.did?.didString() == ModerationFixtures.selfDID)
    #expect(decision.isMe)
  }
}
