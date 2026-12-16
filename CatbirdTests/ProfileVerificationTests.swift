import Foundation
import Petrel
import Testing

@testable import Catbird

struct ProfileVerificationTests {
  private typealias Profile = AppBskyActorDefs.ProfileViewDetailed
  private typealias Entry = AppBskyActorDefs.VerificationView
  private let issuer = "did:web:issuer.test"
  private let other = "did:web:other.test"
  private let subject = "did:web:subject.test"

  private func profile(
    did: String,
    handle: String = "subject.test",
    name: String? = "Subject",
    trust: String = "none",
    verified: String = "none",
    entries: [Entry] = [],
    labels: [ComAtprotoLabelDefs.Label] = []
  ) throws -> Profile {
    Profile(
      did: try DID(didString: did), handle: try Handle(handleString: handle),
      displayName: name, labels: labels,
      verification: .init(verifications: entries, verifiedStatus: verified, trustedVerifierStatus: trust)
    )
  }

  private func entry(
    _ issuer: String,
    owner: String? = nil,
    collection: String = "app.bsky.graph.verification",
    key: String = "3jzfcijpj2z2a",
    valid: Bool = true
  ) throws -> Entry {
    Entry(
      issuer: try DID(didString: issuer),
      uri: try ATProtocolURI(uriString: "at://\(owner ?? issuer)/\(collection)/\(key)"),
      isValid: valid, createdAt: ATProtocolDate(date: Date())
    )
  }

  private func action(_ target: Profile, viewer: Profile? = nil) throws -> ProfileVerificationAction? {
    let viewer = try viewer ?? profile(did: issuer, handle: "issuer.test", trust: "valid")
    return ProfileVerificationAction(
      account: issuer, viewer: viewer.did, verification: viewer.verification, labels: viewer.labels, profile: target
    )
  }

  @Test func ordinaryBadgesAndUntrustedStatusesDoNotGrantAuthority() throws {
    let target = try profile(did: subject)
    for status in ["none", "invalid", "unknown"] {
      let viewer = try profile(did: issuer, trust: status, verified: "valid")
      #expect(try action(target, viewer: viewer) == nil)
    }
    let wrongAccount = try profile(did: other, trust: "valid")
    #expect(try action(target, viewer: wrongAccount) == nil)
    #expect(try action(profile(did: issuer)) == nil)
    #expect(try action(profile(did: subject, trust: "invalid")) == nil)
  }

  @Test func rejectsActiveImpersonationAndSuspensionOnEitherAccount() throws {
    for value in ["impersonation", "suspended", "!takedown"] {
      let label = try ModerationFixtures.label(value, uri: subject)
      let target = try profile(did: subject, labels: [label])
      #expect(try action(target) == nil)
      let verifier = try profile(did: issuer, trust: "valid", labels: [label])
      #expect(try action(profile(did: subject), viewer: verifier) == nil)
    }
    let expired = try ModerationFixtures.label("impersonation", uri: subject, exp: .distantPast)
    let negated = try ModerationFixtures.label("impersonation", uri: subject, neg: true)
    #expect(try action(profile(did: subject, labels: [expired, negated])) != nil)
  }

  @Test func grantRequiresAndPreservesExactCurrentIdentity() throws {
    let target = try profile(did: subject, name: "  Amélie  ", verified: "valid", entries: [entry(other)])
    let grant = try #require(try action(target))
    let date = Date(timeIntervalSince1970: 1_730_000_000)
    let record = try grant.grantRecord(at: date)
    #expect(record.subject == target.did)
    #expect(record.handle == target.handle)
    #expect(record.displayName == target.displayName)
    #expect(record.createdAt.date == date)
    for name: String? in [nil, "", "  "] {
      let missing = try #require(try action(profile(did: subject, name: name)))
      #expect(!missing.canSubmit)
      #expect(throws: ProfileVerificationAction.Failure.self) { try missing.grantRecord(at: date) }
    }
  }

  @Test func staleApprovalDoesNotTransferToNewIdentityOrNewAuthority() throws {
    let viewer = try profile(did: issuer, trust: "valid")
    let target = try profile(did: subject, name: "Amélie")
    let grant = try #require(try action(target, viewer: viewer))
    try grant.validateFreshProfiles([target, viewer])
    let changed: [[Profile]] = try [
      [viewer],
      [viewer, profile(did: subject, name: "Ame\u{0301}lie")],
      [viewer, profile(did: subject, handle: "changed.test", name: "Amélie")],
      [viewer, profile(did: subject, name: "Amélie", entries: [entry(issuer)])],
      [profile(did: issuer, trust: "none"), target],
      [profile(did: other, trust: "valid"), target]
    ]
    for fresh in changed {
      #expect(throws: ProfileVerificationAction.Failure.self) { try grant.validateFreshProfiles(fresh) }
    }
  }

  @Test func removeOnlyOwnRecordsIncludingStaleEntries() throws {
    let first = try entry(issuer, valid: false)
    let second = try entry(issuer, key: "3jzfcijpj2z2b")
    let target = try profile(did: subject, name: nil, entries: [second, entry(other), first, second])
    let removal = try #require(try action(target))
    #expect(removal.removals == [first.uri, second.uri])
    #expect(removal.canSubmit)
    #expect(throws: ProfileVerificationAction.Failure.self) { try removal.grantRecord(at: Date()) }
    let record = AppBskyGraphVerification(
      subject: target.did, handle: target.handle, displayName: "Old name", createdAt: first.createdAt
    )
    let cid = CIDString(CID.fromDAGCBOR(try record.encodedDAGCBOR()))
    let output = ComAtprotoRepoGetRecord.Output(uri: first.uri, cid: cid, value: .record(record))
    let deletion = try removal.deletion(for: first.uri, record: output)
    #expect(deletion.collection == AppBskyGraphVerification.typeNSID)
    #expect(deletion.rkey == first.uri.rkey)
    #expect(throws: ProfileVerificationAction.Failure.self) { try removal.deletion(for: second.uri, record: output) }

    let wrong = AppBskyGraphVerification(
      subject: try DID(didString: other), handle: target.handle, displayName: "Wrong", createdAt: first.createdAt
    )
    let replaced = ComAtprotoRepoGetRecord.Output(uri: first.uri, cid: cid, value: .record(wrong))
    #expect(throws: ProfileVerificationAction.Failure.self) { try removal.deletion(for: first.uri, record: replaced) }
  }

  @Test func neverDeletesFromAnUnrelatedCollectionOrRepository() throws {
    for bad in try [
      entry(issuer, owner: other),
      entry(issuer, collection: "app.bsky.actor.profile"),
      entry(issuer, key: "not-a-tid")
    ] {
      let target = try profile(did: subject, entries: [bad])
      #expect(try action(target) == nil)
    }
  }
}
