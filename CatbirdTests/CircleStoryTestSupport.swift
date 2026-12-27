// Fixed fixture values: a bad one should stop the test run.
// swiftlint:disable force_try
import CatbirdMLSCore
import CoreGraphics
import Foundation
import ImageIO
import Petrel
import PetrelCatbird
import Synchronization
import UniformTypeIdentifiers

@testable import Catbird

enum StoryFixtures {
  static let alice = "did:plc:alice"
  static let bob = "did:plc:bob"
  static let space = try! SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3enc")
  static let otherSpace = try! SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3oth")
  static let circle = summary(space, name: "Close")
  static let other = summary(otherSpace, name: "Work")
  static let serverStart = Date(timeIntervalSince1970: 1_800_000_000)
  /// Members and order as the library writes them, plus one no model knows.
  static let sealedJSON =
    #"{ "sig":{"$bytes":"c2ln"}, "authorEpoch":{"seq":1}, "recipients":[], "ciphertext":{"$bytes":"Yw"}, "zz":  "a\/b" }"#

  static func summary(_ space: SpaceRef, name: String, muted: Bool = false) -> CircleSummary {
    CircleSummary(
      uri: space, circleId: try! TID(tidString: "3l7familycirc"), name: name,
      owner: try! DID(didString: alice), memberCount: 1, muted: muted)
  }

  static func story(
    _ rkey: String, circle: CircleSummary = circle, endsIn: TimeInterval = 3600
  ) -> CircleStory {
    let end = serverStart.addingTimeInterval(endsIn)
    return CircleStory(
      uri: try! CircleStoryRecord.storyURI(authorDID: alice, rkey: rkey), circle: circle,
      author: AppBskyActorDefs.ProfileViewBasic(
        did: try! DID(didString: alice), handle: try! Handle(handleString: "alice.test")),
      createdAt: "2027-01-01T00:00:00.000Z", expiresAt: "2027-01-02T00:00:00.000Z",
      sealedJSON: sealedJSON, endsAt: end)
  }

  static let jpeg: Data = {
    let context = CGContext(
      data: nil, width: 4, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
  }()

  static let encrypted = try! BlobCrypto.encrypt(plaintext: jpeg)
  static let cid = "bafkreiem4twkqzsq2aj4shbycd4yvoj2cx72vezicletlhi7dijjciqpui"
}

/// Records every story call and fails where the script says.
actor StoryTransport: CircleTransport {
  enum Call: String { case list, listCircles, put, get, end, upload, publish, exists, records, delete, media }

  private(set) var calls: [String] = []
  /// Errors thrown by the next calls of one kind, in order.
  private var failures: [Call: [(any Error)?]] = [:]
  private(set) var puts: [CircleStoryHalfUpload] = []
  private(set) var records: [String: String] = [:]
  private(set) var uploads: [Data] = []
  private(set) var deleteBatches: [[ATProtocolURI]] = []
  var listed: [CircleStory] = []
  var serverTime = StoryFixtures.serverStart
  var circles: [CircleSummary] = [StoryFixtures.circle]
  var stored: [CircleStoryStoredRecord] = []
  var storedBySpace: [String: [CircleStoryStoredRecord]] = [:]
  private var recordsDelay: Duration?
  private var inFlightRecords = 0
  private(set) var maxInFlightRecords = 0
  /// Runs before a call returns, to switch accounts mid-flight.
  private var hooks: [Call: @Sendable () -> Void] = [:]
  /// A publish that fails has still landed.
  var publishLandsAnyway = false

  /// Listings that still answer without the stories, as before the service has
  /// learned of a new record.
  private var emptyListings = 0
  func listNothing(times: Int) { emptyListings = times }

  /// The next listing answers with what is listed now, but only once released.
  private var holdsNextList = false
  private var listGate: CheckedContinuation<Void, Never>?
  var isHoldingList: Bool { listGate != nil }
  func holdNextList() { holdsNextList = true }
  func releaseList() {
    listGate?.resume()
    listGate = nil
  }

  /// The next call of one kind waits here until released or cancelled.
  private var held: Set<Call> = []
  private var gates: [Call: CheckedContinuation<Void, Never>] = [:]
  private(set) var cancelledHeldCalls: [Call] = []
  func isHolding(_ call: Call) -> Bool { gates[call] != nil }
  func hold(_ call: Call) { held.insert(call) }
  func release(_ call: Call) { gates.removeValue(forKey: call)?.resume() }
  private func cancelHeld(_ call: Call) {
    if let gate = gates.removeValue(forKey: call) {
      cancelledHeldCalls.append(call)
      gate.resume()
    }
  }
  private func waitIfHeld(_ call: Call) async throws {
    guard held.remove(call) != nil else { return }
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          cancelledHeldCalls.append(call)
          continuation.resume()
        } else {
          gates[call] = continuation
        }
      }
    } onCancel: {
      Task { await self.cancelHeld(call) }
    }
    try Task.checkCancellation()
  }

  func fail(_ call: Call, _ errors: any Error...) { failures[call, default: []] += errors.map(Optional.some) }
  /// The next call of this kind succeeds, ahead of any failure queued after it.
  func pass(_ call: Call) { failures[call, default: []].append(nil) }
  func on(_ call: Call, _ hook: @escaping @Sendable () -> Void) { hooks[call] = hook }
  func setListed(_ stories: [CircleStory]) { listed = stories }
  func setServerTime(_ date: Date) { serverTime = date }
  func setCircles(_ value: [CircleSummary]) { circles = value }
  func setStored(_ value: [CircleStoryStoredRecord]) { stored = value }
  func setStored(_ value: [CircleStoryStoredRecord], for space: SpaceRef) { storedBySpace[space.uriString()] = value }
  func setRecordsDelay(_ delay: Duration?) { recordsDelay = delay }
  func setRecord(_ story: String) { records[story] = StoryFixtures.sealedJSON }
  func setPublishLandsAnyway() { publishLandsAnyway = true }
  func count(_ call: Call) -> Int { calls.filter { $0 == call.rawValue }.count }

  private func note(_ call: Call) throws {
    calls.append(call.rawValue)
    hooks[call]?()
    if var queue = failures[call], !queue.isEmpty {
      let error = queue.removeFirst()
      failures[call] = queue
      if let error { throw error }
    }
  }

  func listStories(space: SpaceRef?, cursor: String?) async throws -> CircleStoryPage {
    try note(.list)
    try await waitIfHeld(.list)
    let page = CircleStoryPage(stories: emptyListings > 0 ? [] : listed, cursor: nil, serverTime: serverTime)
    emptyListings = max(0, emptyListings - 1)
    if holdsNextList {
      holdsNextList = false
      await withCheckedContinuation { listGate = $0 }
    }
    return page
  }
  func putStoryHalf(_ upload: CircleStoryHalfUpload) async throws {
    puts.append(upload)
    try note(.put)
  }
  func getStoryHalf(space: SpaceRef, story: ATProtocolURI) async throws -> CircleStoryHalf {
    try note(.get)
    return CircleStoryHalf(half: Data(repeating: 7, count: 32), serverTime: serverTime)
  }
  func endStory(space: SpaceRef, story: ATProtocolURI) async throws {
    try note(.end)
    try await waitIfHeld(.end)
  }
  func uploadStoryPicture(_ ciphertext: Data) async throws -> Blob {
    uploads.append(ciphertext)
    try note(.upload)
    try await waitIfHeld(.upload)
    return Blob(
      ref: ATProtoLink(cid: try CID.parse(StoryFixtures.cid)), mimeType: "application/octet-stream",
      size: ciphertext.count)
  }
  func publishStoryRecord(space: SpaceRef, story: ATProtocolURI, recordJSON: String) async throws {
    do { try note(.publish) } catch {
      if publishLandsAnyway { records[story.uriString()] = recordJSON }
      throw error
    }
    records[story.uriString()] = recordJSON
  }
  func storyRecordExists(space: SpaceRef, story: ATProtocolURI) async throws -> Bool {
    try note(.exists)
    try await waitIfHeld(.exists)
    return records[story.uriString()] != nil
  }
  func storyRecords(space: SpaceRef, cursor: String?) async throws
    -> (records: [CircleStoryStoredRecord], cursor: String?)
  {
    inFlightRecords += 1
    maxInFlightRecords = max(maxInFlightRecords, inFlightRecords)
    defer { inFlightRecords -= 1 }
    try note(.records)
    try await waitIfHeld(.records)
    if let recordsDelay { try await Task.sleep(for: recordsDelay) }
    return (storedBySpace[space.uriString()] ?? stored, nil)
  }
  func deleteStoryRecord(space: SpaceRef, story: ATProtocolURI) async throws {
    try note(.delete)
    try await waitIfHeld(.delete)
    records[story.uriString()] = nil
    stored.removeAll { $0.story == story }
    storedBySpace[space.uriString()]?.removeAll { $0.story == story }
  }
  func deleteStoryRecords(space: SpaceRef, stories: [ATProtocolURI]) async throws {
    guard !stories.isEmpty else { return }
    deleteBatches.append(stories)
    try note(.delete)
    try await waitIfHeld(.delete)
    let ids = Set(stories.map { $0.uriString() })
    for id in ids { records[id] = nil }
    stored.removeAll { ids.contains($0.story.uriString()) }
    storedBySpace[space.uriString()]?.removeAll { ids.contains($0.story.uriString()) }
  }
  func storyMedia(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data {
    try note(.media)
    return StoryFixtures.encrypted.ciphertext
  }

  // The rest of the transport.
  let publicEndpointCallCount = 0
  private struct Unused: Error {}
  func listCircles(cursor: String?) async throws -> CircleListPage {
    try note(.listCircles)
    try await waitIfHeld(.listCircles)
    return CircleListPage(circles: circles, cursor: nil)
  }
  func capabilities() async throws -> CircleCapability { throw Unused() }
  func getFeed(space: SpaceRef?, cursor: String?) async throws -> CircleFeedPage { throw Unused() }
  func getPostThread(uri: ATProtocolURI, space: SpaceRef) async throws -> CircleThreadPage { throw Unused() }
  func listNotifications(cursor: String?) async throws -> CircleNotificationPage { throw Unused() }
  func media(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data { throw Unused() }
  func updatePreferences(space: SpaceRef, muted: Bool) async throws -> Bool { throw Unused() }
  func report(post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?) async throws
    -> UUID
  { throw Unused() }
  func activateCircle(space: SpaceRef) async throws -> CircleSummary { throw Unused() }
  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI { throw Unused() }
  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI { throw Unused() }
  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws { throw Unused() }
  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws { throw Unused() }
  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary {
    throw Unused()
  }
  func deleteSpace(space: SpaceRef) async throws { throw Unused() }
  func addMember(space: SpaceRef, did: DID) async throws { throw Unused() }
  func removeMember(space: SpaceRef, did: DID) async throws { throw Unused() }
  func listMembers(space: SpaceRef) async throws -> [CircleMember] { throw Unused() }
}

actor StoryCrypto: CircleStoryCrypto {
  private(set) var drafts: [CircleStoryDraft] = []
  private(set) var opened: [(story: SealedCircleStory, now: Date)] = []
  private var excluded: [(did: String, reason: String)] = []
  private var unreachable: [String] = []
  private var sealError: (any Error)?
  private var openError: (any Error)?
  private var unreadable = false

  func setExcluded(_ value: [(did: String, reason: String)], unreachable: [String]) {
    excluded = value
    self.unreachable = unreachable
  }
  func setSealError(_ error: any Error) { sealError = error }
  func setOpenError(_ error: (any Error)?) { openError = error }
  func setUnreadable() { unreadable = true }

  func sealStory(_ draft: CircleStoryDraft) async throws -> CircleStorySealOutcome {
    drafts.append(draft)
    if let sealError { throw sealError }
    return CircleStorySealOutcome(
      sealedJSON: StoryFixtures.sealedJSON, serviceHalf: Data(repeating: 1, count: 32),
      serviceHalfCommitment: Data(repeating: 2, count: 32), authorEpochHead: Data(repeating: 3, count: 32),
      createdAt: ATProtocolDate(date: draft.createdAt).iso8601String,
      expiresAt: ATProtocolDate(date: draft.expiresAt).iso8601String,
      recipients: [StoryFixtures.bob], unapproved: [], missing: [], excluded: excluded, unreachable: unreachable)
  }

  func openStory(_ story: SealedCircleStory, serviceHalf: Data, now: Date) async throws -> CircleStoryPictureKey? {
    opened.append((story, now))
    if let openError { throw openError }
    if unreadable { return nil }
    let sealed = StoryFixtures.encrypted
    return CircleStoryPictureKey(
      cid: StoryFixtures.cid, key: sealed.key, iv: sealed.iv, sha256: sealed.sha256, mimeType: "image/jpeg",
      alt: nil, width: 4, height: 8)
  }
}

final class ManualMonotonic: Sendable {
  private let value = Mutex(Duration.zero)
  var now: Duration { value.withLock { $0 } }
  func advance(_ seconds: Int) { value.withLock { $0 += .seconds(seconds) } }
}

/// A story service over scripted doubles.
struct StoryHarness: Sendable {
  let transport = StoryTransport()
  let crypto = StoryCrypto()
  let time = ManualMonotonic()
  let notifications = NotificationCenter()
  let store: CircleStoryLocalStore
  let service: CircleStoryService

  init(
    supportsStories: Bool = true,
    account: String = StoryFixtures.alice,
    encrypted: Bool = true,
    awaitHousekeeping: Bool = true,
    endedRecordCleanupCooldown: TimeInterval = 300,
    audience: (@Sendable (CircleSummary) async throws -> CircleStoryAudience)? = nil
  ) {
    let suite = "CircleStoryTests.\(UUID().uuidString)"
    let store = CircleStoryLocalStore(accountDID: account, defaults: UserDefaults(suiteName: suite)!)
    self.store = store
    let transport = self.transport
    let crypto = self.crypto
    let time = self.time
    let keys = Mutex(0)
    let resolveAudience: @Sendable (CircleSummary) async throws -> CircleStoryAudience =
      audience ?? { _ in CircleStoryAudience(memberDIDs: [StoryFixtures.bob], highestKeyVersion: 4) }
    var dependencies = CircleStoryService.Dependencies(
      transport: transport,
      context: {
        guard encrypted else { return nil }
        return CircleStoryContext(crypto: crypto, audience: resolveAudience)
      },
      capability: {
        CircleCapability(
          enabled: true, protocolRevision: CircleConfiguration.protocolRevision, supportsImages: false,
          supportsEncryptedPosts: true, supportsStories: supportsStories)
      },
      authorizePosting: {})
    dependencies.clock = CircleStoryClock(monotonic: { time.now })
    dependencies.newRecordKey = {
      keys.withLock { count in
        count += 1
        return "3kstory\(count)"
      }
    }
    dependencies.sleep = { _ in try await Task.sleep(for: .milliseconds(1)) }
    dependencies.endedRecordCleanupCooldown = endedRecordCleanupCooldown
    dependencies.awaitHousekeeping = awaitHousekeeping
    service = CircleStoryService(
      accountDID: account, dependencies: dependencies, store: store, notifications: notifications)
  }

  func post(
    alt: String? = nil,
    confirm: @escaping @Sendable (CircleStoryExclusions) async -> Bool = { _ in true }
  ) async throws -> CircleStoryPostResult {
    try await service.post(
      jpeg: StoryFixtures.jpeg, width: 4, height: 8, alt: alt, to: StoryFixtures.circle, confirm: confirm)
  }

  func switchAccount() {
    notifications.post(
      name: .circleAccountInvalidated, object: nil,
      userInfo: ["accountDID": service.accountDID, "accountSwitch": true])
  }
}
// swiftlint:enable force_try
