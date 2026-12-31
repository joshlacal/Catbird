import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

/// The heads members publish, as the owner's device reads them.
private actor PublishedHeads {
  private var heads: [String: Data] = [:]
  private var unreachable: Set<String> = []

  func publish(_ byte: UInt8, for did: DID) { heads[did.didString()] = Data(repeating: byte, count: 32) }
  func setUnreachable(_ did: DID, _ value: Bool) {
    if value { unreachable.insert(did.didString()) } else { unreachable.remove(did.didString()) }
  }

  func head(_ did: DID) throws -> Data? {
    if unreachable.contains(did.didString()) { throw CircleError.upstreamUnavailable }
    return heads[did.didString()]
  }
}

@Suite("A member who published new keys gets access again")
struct CircleMemberAccessRefreshTests {
  private let published = PublishedHeads()

  /// bob and carol are members of a Circle with versions 1 and 2, wrapped just
  /// now, and the heads they publish are on record.
  private func settledHarness() async throws -> CircleKeyHarness {
    let published = self.published
    let harness = CircleKeyHarness(memberHead: { try await published.head($0) })
    try await harness.seed(versions: 1...2)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    await published.publish(0x01, for: KeyFixtures.bob)
    await published.publish(0x02, for: KeyFixtures.carol)
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    return harness
  }

  private func putCount(_ harness: CircleKeyHarness) async -> Int { await harness.transport.puts.count }

  @Test("Members whose keys were never on record are covered once, and unchanged keys write nothing")
  func firstRunCoversEveryoneOnce() async throws {
    let harness = try await settledHarness()
    // Versions are wrapped in parallel, so their upload order is not fixed.
    #expect(await harness.transport.puts.map(\.rkey).sorted() == ["000001", "000002"])

    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    #expect(await putCount(harness) == 2)
  }

  @Test("New keys bring every version back at once, without waiting a week")
  func changedKeys() async throws {
    let harness = try await settledHarness()
    await published.publish(0x11, for: KeyFixtures.bob)

    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)

    #expect(await harness.transport.puts.map(\.rkey).suffix(2).sorted() == ["000001", "000002"])
    #expect(await putCount(harness) == 4)
    let wraps = await harness.crypto.wraps.suffix(2)
    #expect(wraps.allSatisfy { Set($0.memberDIDs) == [KeyFixtures.bob.didString(), KeyFixtures.carol.didString()] })
    #expect(try await harness.store.latestVersion(spaceURI: KeyFixtures.space) == 2)

    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    #expect(await putCount(harness) == 4)
  }

  @Test("A member whose keys can't be read is noticed on the first run that can")
  func unreachableMember() async throws {
    let harness = try await settledHarness()
    await published.publish(0x11, for: KeyFixtures.bob)
    await published.setUnreachable(KeyFixtures.bob, true)

    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    #expect(await putCount(harness) == 2)

    await published.setUnreachable(KeyFixtures.bob, false)
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    #expect(await putCount(harness) == 4)
  }

  @Test("A wrap that could not reach the member is tried again")
  func failedWrapIsRepeated() async throws {
    let harness = try await settledHarness()
    await published.publish(0x11, for: KeyFixtures.bob)
    await harness.crypto.setExclusions([KeyFixtures.bob.didString(): "directory unreachable"])

    _ = try? await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    let known = try await harness.store.memberHeads(spaceURI: KeyFixtures.space)
    #expect(known[KeyFixtures.bob.didString()] == Data(repeating: 0x01, count: 32))

    await harness.crypto.setExclusions([:])
    let before = await putCount(harness)
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    #expect(await putCount(harness) > before)
    #expect(
      try await harness.store.memberHeads(spaceURI: KeyFixtures.space)[KeyFixtures.bob.didString()]
        == Data(repeating: 0x11, count: 32))
  }

  @Test("A former member's keys are forgotten and never wrapped again")
  func formerMember() async throws {
    let harness = try await settledHarness()
    try await harness.manager.removeMember(circle: KeyFixtures.circle, did: KeyFixtures.bob)
    await published.publish(0x11, for: KeyFixtures.bob)
    let wrapsBefore = await harness.crypto.wraps.count

    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)

    let remembered = try await harness.store.memberHeads(spaceURI: KeyFixtures.space)
    #expect(remembered.keys.sorted() == [KeyFixtures.carol.didString()])
    let bob = KeyFixtures.bob.didString()
    #expect(
      await harness.crypto.wraps.dropFirst(wrapsBefore).allSatisfy { !$0.memberDIDs.contains(bob) })
  }

  @Test("The published keys are read fresh each time, and an account without any has none")
  func currentHeadIsUncached() async throws {
    let head = Data(repeating: 0x5A, count: 32)
    let json = #"{"epochNumber":3,"epochHead":{"$bytes":"\#(head.base64EncodedString())"}}"#
    let calls = HeadFetches()
    let resolver = RepoAuthorEpochResolver(fetch: { _, rkey in
      #expect(rkey == "self")
      return await calls.next() > 2 ? nil : json
    })
    #expect(try await resolver.currentHead(did: KeyFixtures.bob) == head)
    #expect(try await resolver.currentHead(did: KeyFixtures.bob) == head)
    #expect(try await resolver.currentHead(did: KeyFixtures.bob) == nil)
  }

  @Test("Upkeep while the app stays open is spaced out per account")
  func throttle() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var throttle = CircleRefreshThrottle()
    #expect(throttle.isDue(account: "a", now: start))
    throttle.recordRun(account: "a", at: start)
    #expect(!throttle.isDue(account: "a", now: start.addingTimeInterval(CircleRefreshThrottle.interval - 1)))
    #expect(throttle.isDue(account: "a", now: start.addingTimeInterval(CircleRefreshThrottle.interval)))
    #expect(throttle.isDue(account: "b", now: start))
    // A clock set back does not stop it.
    #expect(throttle.isDue(account: "a", now: start.addingTimeInterval(-60)))
  }

  @Test("A logged failure names its kind without accounts, addresses or a server's text")
  func errorLabel() {
    let crypto = CircleErrorLabel.text(
      for: CircleCryptoError.unavailable("lookup of did:plc:abc123 at https://pds.example.com/x failed: NotFound"))
    #expect(crypto.contains("unavailable"))
    #expect(crypto.contains("NotFound"))
    #expect(!crypto.contains("abc123"))
    #expect(!crypto.contains("example.com"))
    #expect(CircleErrorLabel.text(for: URLError(.timedOut)).contains("-1001"))
    #expect(CircleErrorLabel.text(for: CircleError.upstreamUnavailable) == "CircleError upstreamUnavailable")
    let refused = CircleErrorLabel.text(
      for: ATProtoXRPCError(error: "AccessRemoved", message: "did:plc:abc123 left", statusCode: 403))
    #expect(refused.contains("AccessRemoved"))
    #expect(refused.contains("403"))
    #expect(!refused.contains("abc123"))
  }
}

private actor HeadFetches {
  private var count = 0
  func next() -> Int {
    count += 1
    return count
  }
}
