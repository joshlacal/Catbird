import Foundation
import Petrel
import Testing
@testable import Catbird

// MARK: - Shared Fixtures

private enum TimedMuteFixtures {
  static let accountDID = "did:plc:ewvi7nxzyoun6zhxrhs64oiz"
  static let otherAccountDID = "did:plc:z72i7hdynmk6r22z27h6tvur"
  static let threadURI = "at://did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.bsky.feed.post/3l7nqwxq2gk2a"
  static let start = Date(timeIntervalSince1970: 1_800_000_000)

  static func isolatedDefaults() -> UserDefaults {
    let suite = "blue.catbird.tests.timedMutes.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
      Issue.record("Couldn't create an isolated UserDefaults suite")
      return .standard
    }
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  static func liveRecord(
    kind: TimedMute.Kind = .account,
    subject: String = accountDID,
    expiresAt: Date
  ) -> AppBskyActorDefs.Nux? {
    TimedMuteRecordCodec.encodeLive(
      TimedMute(kind: kind, subject: subject, expiresAt: expiresAt, updatedAt: start, isSynced: true)
    )
  }
}

// MARK: - Duration Parser

@Suite("Timed mute duration parser")
struct TimedMuteDurationParserTests {
  @Test func readsWrittenLengths() {
    #expect(TimedMuteDurationParser.intervals(in: "mute him for 2 hours") == [7_200])
    #expect(TimedMuteDurationParser.intervals(in: "mute them for a day") == [86_400])
    #expect(TimedMuteDurationParser.intervals(in: "mute this for an hour") == [3_600])
    #expect(TimedMuteDurationParser.intervals(in: "mute for 24h") == [86_400])
    #expect(TimedMuteDurationParser.intervals(in: "mute for 30 minutes") == [1_800])
    #expect(TimedMuteDurationParser.intervals(in: "mute for two weeks") == [14 * 86_400])
    #expect(TimedMuteDurationParser.intervals(in: "mute for a few hours") == [3 * 3_600])
  }

  @Test func ignoresWordsThatOnlyLookLikeLengths() {
    #expect(TimedMuteDurationParser.intervals(in: "a mute for this account").isEmpty)
    #expect(TimedMuteDurationParser.intervals(in: "mute this account").isEmpty)
  }

  @Test func refusesLengthsOutsideTheAllowedRange() {
    #expect(TimedMuteDurationParser.intervals(in: "mute for 30 seconds").isEmpty)
    #expect(TimedMuteDurationParser.intervals(in: "mute for 400 days").isEmpty)
  }

  @Test func singleIntervalNeedsExactlyOneLength() {
    #expect(TimedMuteDurationParser.interval(in: "for 2 hours") == 7_200)
    #expect(TimedMuteDurationParser.interval(in: "for 2 hours or 3 days") == nil)
    #expect(TimedMuteDurationParser.interval(in: "for a while") == nil)
  }

  @Test func everyMenuDurationHasMatchingLength() {
    #expect(TimedMuteDuration.indefinite.expirationDate(from: TimedMuteFixtures.start) == nil)
    #expect(
      TimedMuteDuration.oneDay.expirationDate(from: TimedMuteFixtures.start)
        == TimedMuteFixtures.start.addingTimeInterval(86_400)
    )
    let timed = TimedMuteDuration.allCases.filter { $0 != .indefinite }
    #expect(timed.allSatisfy { $0.interval != nil })
    #expect(TimedMuteDuration.allCases.last == .indefinite)
  }
}

// MARK: - Ask Catbird Requests

@Suite("Timed mute request resolver")
struct TimedMuteRequestResolverTests {
  @Test func writtenLengthWinsOverTheModel() {
    let resolution = TimedMuteRequestResolver.resolve(
      prompt: "Mute this account for 2 hours",
      excluding: nil,
      modelDuration: "5 days"
    )
    #expect(resolution == .interval(7_200))
  }

  @Test func requestWithoutALengthLastsUntilUnmuted() {
    let resolution = TimedMuteRequestResolver.resolve(
      prompt: "Mute this account",
      excluding: nil,
      modelDuration: "1 day"
    )
    #expect(resolution == .untilUnmuted)
  }

  @Test func vagueTemporaryRequestUsesTheModelsLength() {
    #expect(
      TimedMuteRequestResolver.resolve(
        prompt: "Mute them until tomorrow", excluding: nil, modelDuration: "12 hours"
      ) == .interval(12 * 3_600)
    )
    #expect(
      TimedMuteRequestResolver.resolve(
        prompt: "Mute them temporarily", excluding: nil, modelDuration: nil
      ) == .interval(TimedMuteRequestResolver.defaultTemporaryInterval)
    )
  }

  @Test func twoWrittenLengthsNeedTheModelToPickOne() {
    let prompt = "Mute this thread for 2 hours, actually 3 hours"
    #expect(
      TimedMuteRequestResolver.resolve(prompt: prompt, excluding: nil, modelDuration: "3 hours")
        == .interval(3 * 3_600)
    )
    #expect(
      TimedMuteRequestResolver.resolve(prompt: prompt, excluding: nil, modelDuration: "1 day")
        == .ambiguous
    )
    #expect(
      TimedMuteRequestResolver.resolve(prompt: prompt, excluding: nil, modelDuration: nil)
        == .ambiguous
    )
  }

  @Test func mutedWordAndHandlesAreNotLengths() {
    #expect(
      TimedMuteRequestResolver.resolve(
        prompt: "Mute the word 24h", excluding: "24h", modelDuration: nil
      ) == .untilUnmuted
    )
    #expect(
      TimedMuteRequestResolver.resolve(
        prompt: "Mute the word 24h for 7 days", excluding: "24h", modelDuration: nil
      ) == .interval(7 * 86_400)
    )
    #expect(
      TimedMuteRequestResolver.resolve(
        prompt: "Mute @2h.bsky.social", excluding: nil, modelDuration: nil
      ) == .untilUnmuted
    )
  }
}

// MARK: - Record Codec

@Suite("Timed mute record codec")
struct TimedMuteRecordCodecTests {
  @Test func recordIDIsStableAndPrefixed() {
    let first = TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.accountDID)
    let second = TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.accountDID)
    let thread = TimedMuteRecordCodec.recordID(kind: .thread, subject: TimedMuteFixtures.accountDID)
    #expect(first == second)
    #expect(first != thread)
    #expect(first.hasPrefix(TimedMuteRecordCodec.idPrefix))
    #expect(first.count == TimedMuteRecordCodec.idPrefix.count + 32)
  }

  @Test func liveAccountMuteRoundTrips() throws {
    let expiresAt = TimedMuteFixtures.start.addingTimeInterval(3_600)
    let nux = try #require(TimedMuteFixtures.liveRecord(expiresAt: expiresAt))
    #expect(nux.completed == false)
    let record = try #require(TimedMuteRecordCodec.decode(nux))
    #expect(record.kind == .account)
    #expect(record.subject == TimedMuteFixtures.accountDID)
    #expect(record.expiresAt == expiresAt)
    #expect(record.isRemovalMarker == false)
  }

  @Test func liveThreadMuteRoundTrips() throws {
    let expiresAt = TimedMuteFixtures.start.addingTimeInterval(86_400)
    let nux = try #require(
      TimedMuteFixtures.liveRecord(kind: .thread, subject: TimedMuteFixtures.threadURI, expiresAt: expiresAt)
    )
    let record = try #require(TimedMuteRecordCodec.decode(nux))
    #expect(record.kind == .thread)
    #expect(record.subject == TimedMuteFixtures.threadURI)
  }

  @Test func removalMarkerRoundTrips() throws {
    let removedAt = TimedMuteFixtures.start
    let nux = try #require(
      TimedMuteRecordCodec.encodeRemovalMarker(
        kind: .account, subject: TimedMuteFixtures.accountDID, removedAt: removedAt
      )
    )
    #expect(nux.completed)
    let record = try #require(TimedMuteRecordCodec.decode(nux))
    #expect(record.isRemovalMarker)
    #expect(record.removedAt == removedAt)
    #expect(record.expiresAt == removedAt.addingTimeInterval(TimedMuteRecordCodec.removalMarkerLifetime))
  }

  @Test func refusesRecordsThatAreNotOurs() throws {
    let foreign = AppBskyActorDefs.Nux(id: "TenMillionUsers", completed: true)
    #expect(TimedMuteRecordCodec.decode(foreign) == nil)

    let expiresAt = TimedMuteFixtures.start.addingTimeInterval(3_600)
    let real = try #require(TimedMuteFixtures.liveRecord(expiresAt: expiresAt))
    let relabeled = AppBskyActorDefs.Nux(
      id: TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.otherAccountDID),
      completed: false,
      data: real.data,
      expiresAt: real.expiresAt
    )
    #expect(TimedMuteRecordCodec.decode(relabeled) == nil)
  }

  @Test func validatesSubjects() {
    #expect(TimedMuteRecordCodec.isValidSubject(TimedMuteFixtures.accountDID, kind: .account))
    #expect(!TimedMuteRecordCodec.isValidSubject("not a did", kind: .account))
    #expect(TimedMuteRecordCodec.isValidSubject(TimedMuteFixtures.threadURI, kind: .thread))
    #expect(!TimedMuteRecordCodec.isValidSubject(TimedMuteFixtures.accountDID, kind: .thread))
  }
}

// MARK: - Merge

@Suite("Timed mute merge plan")
struct TimedMuteMergePlanTests {
  private let now = TimedMuteFixtures.start
  private var accountID: String {
    TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.accountDID)
  }

  @Test func writesAnUnsyncedLocalMute() throws {
    let expiresAt = now.addingTimeInterval(3_600)
    let mute = TimedMute(
      kind: .account, subject: TimedMuteFixtures.accountDID,
      expiresAt: expiresAt, updatedAt: now, isSynced: false
    )
    let foreign = AppBskyActorDefs.Nux(id: "OtherAppNux", completed: false)
    let plan = TimedMuteMergePlan.make(
      local: TimedMuteState(entries: [mute.id: mute]),
      remote: [foreign],
      now: now
    )
    let outgoing = try #require(plan.outgoing)
    #expect(outgoing.first?.id == "OtherAppNux")
    #expect(outgoing.contains { $0.id == mute.id && !$0.completed })
    #expect(plan.confirmedEntries[mute.id] == expiresAt)
  }

  @Test func leavesTheStoredListAloneWhenNothingChanged() {
    let foreign = AppBskyActorDefs.Nux(id: "OtherAppNux", completed: false)
    let plan = TimedMuteMergePlan.make(local: TimedMuteState(), remote: [foreign], now: now)
    #expect(plan.outgoing == nil)
  }

  @Test func adoptsAMuteFromAnotherDevice() throws {
    let expiresAt = now.addingTimeInterval(7_200)
    let stored = try #require(TimedMuteFixtures.liveRecord(expiresAt: expiresAt))
    let plan = TimedMuteMergePlan.make(local: TimedMuteState(), remote: [stored], now: now)
    #expect(plan.outgoing == nil)
    #expect(plan.adoptedEntries.count == 1)
    #expect(plan.adoptedEntries.first?.expiresAt == expiresAt)
    #expect(plan.adoptedEntries.first?.isSynced == true)
  }

  @Test func storedCopyWinsForASyncedMute() throws {
    let localEnd = now.addingTimeInterval(3_600)
    let storedEnd = now.addingTimeInterval(7_200)
    let mute = TimedMute(
      kind: .account, subject: TimedMuteFixtures.accountDID,
      expiresAt: localEnd, updatedAt: now, isSynced: true
    )
    let stored = try #require(TimedMuteFixtures.liveRecord(expiresAt: storedEnd))
    let plan = TimedMuteMergePlan.make(local: TimedMuteState(entries: [mute.id: mute]), remote: [stored], now: now)
    #expect(plan.outgoing == nil)
    #expect(plan.confirmedEntries[mute.id] == storedEnd)
  }

  @Test func dropsASyncedMuteAnotherDeviceRemoved() throws {
    let mute = TimedMute(
      kind: .account, subject: TimedMuteFixtures.accountDID,
      expiresAt: now.addingTimeInterval(3_600), updatedAt: now.addingTimeInterval(-60), isSynced: true
    )
    let marker = try #require(
      TimedMuteRecordCodec.encodeRemovalMarker(
        kind: .account, subject: TimedMuteFixtures.accountDID, removedAt: now
      )
    )
    let plan = TimedMuteMergePlan.make(local: TimedMuteState(entries: [mute.id: mute]), remote: [marker], now: now)
    #expect(plan.droppedEntryIDs == [mute.id])
  }

  @Test func writesARemovalMarkerForALocalUnmute() throws {
    let stored = try #require(TimedMuteFixtures.liveRecord(expiresAt: now.addingTimeInterval(3_600)))
    let removal = TimedMuteState.PendingRemoval(
      kind: .account, subject: TimedMuteFixtures.accountDID, removedAt: now
    )
    let plan = TimedMuteMergePlan.make(
      local: TimedMuteState(pendingRemovals: [accountID: removal]),
      remote: [stored],
      now: now
    )
    let outgoing = try #require(plan.outgoing)
    #expect(outgoing.count == 1)
    #expect(outgoing.first?.completed == true)
    #expect(plan.settledRemovals[accountID] == now)
    #expect(plan.adoptedEntries.isEmpty)
  }

  @Test func removalWithNothingStoredWritesNoMarker() {
    let removal = TimedMuteState.PendingRemoval(
      kind: .account, subject: TimedMuteFixtures.accountDID, removedAt: now
    )
    let plan = TimedMuteMergePlan.make(
      local: TimedMuteState(pendingRemovals: [accountID: removal]),
      remote: [],
      now: now
    )
    #expect(plan.outgoing == nil)
    #expect(plan.settledRemovals[accountID] == now)
  }

  @Test func dropsAnOldRemovalMarker() throws {
    let marker = try #require(
      TimedMuteRecordCodec.encodeRemovalMarker(
        kind: .account,
        subject: TimedMuteFixtures.accountDID,
        removedAt: now.addingTimeInterval(-TimedMuteRecordCodec.removalMarkerLifetime - 60)
      )
    )
    let plan = TimedMuteMergePlan.make(local: TimedMuteState(), remote: [marker], now: now)
    #expect(plan.outgoing == [])
  }
}

// MARK: - Manager

@MainActor
private final class FakeTimedMuteBackend {
  var records: [AppBskyActorDefs.Nux] = []
  var now = TimedMuteFixtures.start
  var unmuteSucceeds = true
  var failExchange = false
  private(set) var unmutedAccounts: [String] = []
  private(set) var unmutedThreads: [String] = []
  private(set) var exchangeCount = 0

  struct ExchangeFailure: Error {}

  func environment() -> TimedMuteManager.Environment {
    TimedMuteManager.Environment(
      exchangeRecords: { [unowned self] transform in
        self.exchangeCount += 1
        if self.failExchange { throw ExchangeFailure() }
        if let updated = try transform(self.records) {
          self.records = updated
        }
      },
      unmuteAccount: { [unowned self] did in
        guard self.unmuteSucceeds else { return false }
        self.unmutedAccounts.append(did)
        return true
      },
      unmuteThread: { [unowned self] uri in
        guard self.unmuteSucceeds else { return false }
        self.unmutedThreads.append(uri.uriString())
        return true
      },
      // Background timers stay off; each test drives sweeps and syncs itself.
      startTask: { _ in nil },
      now: { [unowned self] in self.now },
      sleep: { _ in throw CancellationError() }
    )
  }
}

@Suite("Timed mute manager")
@MainActor
struct TimedMuteManagerTests {
  private func makeManager(
    backend: FakeTimedMuteBackend,
    defaults: UserDefaults = TimedMuteFixtures.isolatedDefaults()
  ) -> TimedMuteManager {
    let manager = TimedMuteManager(
      accountDID: TimedMuteFixtures.accountDID,
      store: TimedMuteStore(accountDID: TimedMuteFixtures.accountDID, defaults: defaults)
    )
    manager.activate(environment: backend.environment())
    return manager
  }

  @Test func liftsAnAccountMuteOnceItEnds() async {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    let expiresAt = backend.now.addingTimeInterval(3_600)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: expiresAt)

    await manager.sweep()
    #expect(backend.unmutedAccounts.isEmpty)
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == expiresAt)

    backend.now = expiresAt.addingTimeInterval(1)
    await manager.sweep()
    #expect(backend.unmutedAccounts == [TimedMuteFixtures.otherAccountDID])
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == nil)
  }

  @Test func liftsAThreadMuteOnceItEnds() async {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    manager.record(.thread, subject: TimedMuteFixtures.threadURI, expiresAt: backend.now.addingTimeInterval(60))

    backend.now = backend.now.addingTimeInterval(120)
    await manager.sweep()
    #expect(backend.unmutedThreads == [TimedMuteFixtures.threadURI])
    #expect(manager.entries.isEmpty)
  }

  @Test func keepsTheEndDateWhenUnmutingFails() async {
    let backend = FakeTimedMuteBackend()
    backend.unmuteSucceeds = false
    let manager = makeManager(backend: backend)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: backend.now.addingTimeInterval(60))

    backend.now = backend.now.addingTimeInterval(120)
    await manager.sweep()
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) != nil)
  }

  @Test func muteOrUnmuteElsewhereClearsTheEndDate() async {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: backend.now.addingTimeInterval(3_600))

    manager.muteStateObserver(.account, TimedMuteFixtures.otherAccountDID)
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == nil)

    backend.now = backend.now.addingTimeInterval(7_200)
    await manager.sweep()
    #expect(backend.unmutedAccounts.isEmpty)
  }

  @Test func keepsAMuteAnotherDeviceExtended() async throws {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    let localEnd = backend.now.addingTimeInterval(3_600)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: localEnd)
    await manager.synchronize()

    let extendedEnd = backend.now.addingTimeInterval(86_400)
    backend.records = [
      try #require(TimedMuteFixtures.liveRecord(subject: TimedMuteFixtures.otherAccountDID, expiresAt: extendedEnd))
    ]
    backend.now = localEnd.addingTimeInterval(60)
    await manager.sweep()

    #expect(backend.unmutedAccounts.isEmpty)
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == extendedEnd)
  }

  @Test func keepsAMuteAnotherDeviceMadePermanent() async throws {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    let localEnd = backend.now.addingTimeInterval(3_600)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: localEnd)
    await manager.synchronize()

    backend.records = [
      try #require(
        TimedMuteRecordCodec.encodeRemovalMarker(
          kind: .account, subject: TimedMuteFixtures.otherAccountDID, removedAt: backend.now.addingTimeInterval(60)
        )
      )
    ]
    backend.now = localEnd.addingTimeInterval(60)
    await manager.sweep()

    #expect(backend.unmutedAccounts.isEmpty)
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == nil)
  }

  @Test func waitsToUnmuteWhenTheStoredCopyCantBeRead() async {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    let expiresAt = backend.now.addingTimeInterval(60)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: expiresAt)
    backend.failExchange = true

    backend.now = expiresAt.addingTimeInterval(60)
    await manager.sweep()

    #expect(backend.unmutedAccounts.isEmpty)
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == expiresAt)
  }

  @Test func plainMuteHereClearsAnEndDateSetElsewhere() async throws {
    let backend = FakeTimedMuteBackend()
    backend.records = [
      try #require(
        TimedMuteFixtures.liveRecord(
          subject: TimedMuteFixtures.otherAccountDID, expiresAt: backend.now.addingTimeInterval(3_600)
        )
      )
    ]
    let manager = makeManager(backend: backend)

    manager.muteStateObserver(.account, TimedMuteFixtures.otherAccountDID)
    await manager.synchronize()

    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == nil)
    let id = TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.otherAccountDID)
    let stored = try #require(backend.records.first { $0.id == id })
    #expect(stored.completed)
  }

  @Test func refusesAnInvalidSubject() {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    manager.record(.account, subject: "not a did", expiresAt: backend.now.addingTimeInterval(60))
    #expect(manager.entries.isEmpty)
  }

  @Test func syncWritesTheMuteAndAdoptsOnesFromOtherDevices() async throws {
    let backend = FakeTimedMuteBackend()
    let remoteEnd = backend.now.addingTimeInterval(7_200)
    backend.records = [try #require(TimedMuteFixtures.liveRecord(expiresAt: remoteEnd))]
    let manager = makeManager(backend: backend)
    let localEnd = backend.now.addingTimeInterval(3_600)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: localEnd)

    await manager.synchronize()

    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.accountDID) == remoteEnd)
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == localEnd)
    let localID = TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.otherAccountDID)
    #expect(manager.entries[localID]?.isSynced == true)
    #expect(backend.records.contains { $0.id == localID && !$0.completed })
  }

  @Test func syncTellsOtherDevicesAboutAnUnmute() async throws {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: backend.now.addingTimeInterval(3_600))
    await manager.synchronize()

    manager.forget(.account, subject: TimedMuteFixtures.otherAccountDID)
    await manager.synchronize()

    let id = TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.otherAccountDID)
    let stored = try #require(backend.records.first { $0.id == id })
    #expect(stored.completed)
  }

  @Test func failedSyncKeepsTheMuteOnThisDevice() async {
    let backend = FakeTimedMuteBackend()
    backend.failExchange = true
    let manager = makeManager(backend: backend)
    let expiresAt = backend.now.addingTimeInterval(3_600)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: expiresAt)

    await manager.synchronize()

    let id = TimedMuteRecordCodec.recordID(kind: .account, subject: TimedMuteFixtures.otherAccountDID)
    #expect(manager.entries[id]?.isSynced == false)
    #expect(manager.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == expiresAt)
  }

  @Test func endDatesSurviveARelaunch() {
    let backend = FakeTimedMuteBackend()
    let defaults = TimedMuteFixtures.isolatedDefaults()
    let expiresAt = backend.now.addingTimeInterval(3_600)
    let first = makeManager(backend: backend, defaults: defaults)
    first.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: expiresAt)
    first.deactivate()

    let relaunched = TimedMuteManager(
      accountDID: TimedMuteFixtures.accountDID,
      store: TimedMuteStore(accountDID: TimedMuteFixtures.accountDID, defaults: defaults)
    )
    #expect(relaunched.expiry(for: .account, subject: TimedMuteFixtures.otherAccountDID) == expiresAt)
  }

  @Test func remainingTimeIsDescribed() {
    let backend = FakeTimedMuteBackend()
    let manager = makeManager(backend: backend)
    #expect(manager.remainingDescription(for: .account, subject: TimedMuteFixtures.otherAccountDID) == nil)
    manager.record(.account, subject: TimedMuteFixtures.otherAccountDID, expiresAt: backend.now.addingTimeInterval(30))
    #expect(
      manager.remainingDescription(for: .account, subject: TimedMuteFixtures.otherAccountDID)
        == TimedMuteFormatting.remainingDescription(until: backend.now.addingTimeInterval(30), now: backend.now)
    )
  }
}

// MARK: - Ask Catbird

@Suite("Ask Catbird timed mutes")
@MainActor
struct TimedMuteAskCatbirdTests {
  private let viewerDID = "did:plc:viewer123"
  private let aliceDID = "did:plc:alice"
  private let threadURI = "at://did:plc:alice/app.bsky.feed.post/456"

  private final class Recorder {
    var muteEnds: [(TimedMute.Kind, String, Date?)] = []
    var mutedAccounts: [String] = []
    var mutedThreads: [String] = []
    var mutedWordExpiry: Date??
  }

  private func environment(
    recorder: Recorder,
    alreadyMuted: Bool = false,
    now: Date = TimedMuteFixtures.start
  ) -> CopilotProposalExecutionEnvironment {
    let viewer = viewerDID
    return CopilotProposalExecutionEnvironment(
      currentAccountDID: { viewer },
      requireGeneralContentAccess: {},
      freshRelationshipState: { _ in (following: false, muted: alreadyMuted) },
      followActor: { _ in true },
      unfollowActor: { _ in true },
      muteActor: { did in
        recorder.mutedAccounts.append(did)
        return true
      },
      unmuteActor: { _ in true },
      muteThread: { uri in
        recorder.mutedThreads.append(uri.uriString())
        return true
      },
      unmuteThread: { _ in true },
      setMuteEnd: { kind, subject, expiresAt in recorder.muteEnds.append((kind, subject, expiresAt)) },
      now: { now },
      fetchPostViewer: { _ in CopilotPostViewerSnapshot(likeURI: nil, repostURI: nil, bookmarked: false) },
      createLikeRecord: { _, _ in try ATProtocolURI(uriString: "at://did:plc:viewer123/app.bsky.feed.like/1") },
      deleteLikeRecord: { _ in },
      updateLikeShadow: { _, _ in },
      createRepostRecord: { _, _ in try ATProtocolURI(uriString: "at://did:plc:viewer123/app.bsky.feed.repost/1") },
      deleteRepostRecord: { _ in },
      updateRepostShadow: { _, _ in },
      createBookmark: { _, _ in },
      deleteBookmark: { _ in },
      setBookmarkedShadow: { _, _ in },
      isPostHidden: { _ in false },
      hidePost: { _ in true },
      unhidePost: { _ in true },
      notifyPostVisibilityChanged: {},
      saveFeed: { _ in },
      unsaveFeed: { _ in },
      pinFeed: { _ in },
      unpinFeed: { _ in },
      fetchMutedWords: { [] },
      addMutedWord: { _, _, _, expiresAt, _ in
        recorder.mutedWordExpiry = .some(expiresAt)
      },
      fetchListMetadata: { _ in
        CopilotListMetadataSnapshot(purpose: .appbskygraphdefscuratelist, creatorDID: viewer)
      },
      existingListItemURI: { _, _ in nil },
      addMemberToList: { _, _ in },
      saveSmartFilter: { _ in },
      setSmartFilterEnabled: { _, _, _ in true }
    )
  }

  private var profileContext: CopilotContext {
    .profile(did: aliceDID, handle: "alice.test", displayName: "Alice")
  }

  @Test func confirmedTimedAccountMuteRecordsItsEnd() async throws {
    let recorder = Recorder()
    let expiresAt = TimedMuteFixtures.start.addingTimeInterval(3_600)
    try await CopilotProposalCoordinator.executeConfirmed(
      .muteActor(actorDID: aliceDID, expiresAt: expiresAt),
      context: profileContext,
      expectedAccountDID: viewerDID,
      environment: environment(recorder: recorder)
    )
    #expect(recorder.mutedAccounts == [aliceDID])
    #expect(recorder.muteEnds.count == 1)
    #expect(recorder.muteEnds.first?.0 == .account)
    #expect(recorder.muteEnds.first?.1 == aliceDID)
    #expect(recorder.muteEnds.first?.2 == expiresAt)
  }

  @Test func plainMuteOfATimedMuteMakesItLastUntilUnmuted() async throws {
    let recorder = Recorder()
    try await CopilotProposalCoordinator.executeConfirmed(
      .muteActor(actorDID: aliceDID),
      context: profileContext,
      expectedAccountDID: viewerDID,
      environment: environment(recorder: recorder, alreadyMuted: true)
    )
    #expect(recorder.mutedAccounts.isEmpty)
    #expect(recorder.muteEnds.count == 1)
    #expect(recorder.muteEnds.first?.2 == nil)
  }

  @Test func muteWhoseEndPassedIsRefused() async {
    let recorder = Recorder()
    await #expect(throws: CopilotProposalError.muteEndPassed) {
      try await CopilotProposalCoordinator.executeConfirmed(
        .muteActor(actorDID: aliceDID, expiresAt: TimedMuteFixtures.start.addingTimeInterval(-60)),
        context: profileContext,
        expectedAccountDID: viewerDID,
        environment: environment(recorder: recorder)
      )
    }
    #expect(recorder.mutedAccounts.isEmpty)
    #expect(recorder.muteEnds.isEmpty)
  }

  @Test func confirmedTimedThreadMuteRecordsItsEnd() async throws {
    let recorder = Recorder()
    let expiresAt = TimedMuteFixtures.start.addingTimeInterval(86_400)
    try await CopilotProposalCoordinator.executeConfirmed(
      .muteThread(uri: threadURI, expiresAt: expiresAt),
      context: .thread(anchorURI: threadURI),
      expectedAccountDID: viewerDID,
      environment: environment(recorder: recorder)
    )
    #expect(recorder.mutedThreads == [threadURI])
    #expect(recorder.muteEnds.first?.0 == .thread)
    #expect(recorder.muteEnds.first?.1 == threadURI)
    #expect(recorder.muteEnds.first?.2 == expiresAt)
  }

  @Test func timedMutedWordPassesItsEnd() async throws {
    let recorder = Recorder()
    let expiresAt = TimedMuteFixtures.start.addingTimeInterval(7 * 86_400)
    try await CopilotProposalCoordinator.executeConfirmed(
      .addMutedWord(value: "spoilers", targets: ["content", "tag"], actorTarget: nil, expiresAt: expiresAt),
      context: .general,
      expectedAccountDID: viewerDID,
      environment: environment(recorder: recorder)
    )
    #expect(recorder.mutedWordExpiry == .some(expiresAt))
  }

  @Test func confirmationShowsWhenTheMuteEnds() {
    let expiresAt = TimedMuteFixtures.start.addingTimeInterval(3_600)
    let timed = CopilotProposalCoordinator.confirmationText(
      for: .muteActor(actorDID: aliceDID, expiresAt: expiresAt),
      context: profileContext
    )
    let plain = CopilotProposalCoordinator.confirmationText(
      for: .muteActor(actorDID: aliceDID),
      context: profileContext
    )
    #expect(timed.hasPrefix(plain))
    #expect(timed.contains(TimedMuteFormatting.endDescription(expiresAt)))
    #expect(!plain.contains(TimedMuteFormatting.endDescription(expiresAt)))
  }

  @Test func proposalsKeepAndReplaceTheirEnd() {
    let expiresAt = TimedMuteFixtures.start
    let proposal = CopilotProposal.muteThread(uri: threadURI).withMuteExpiry(expiresAt)
    #expect(proposal == .muteThread(uri: threadURI, expiresAt: expiresAt))
    #expect(proposal.muteExpiry == expiresAt)
    #expect(proposal.withMuteExpiry(nil).muteExpiry == nil)
    #expect(CopilotProposal.followActor(actorDID: aliceDID).withMuteExpiry(expiresAt).muteExpiry == nil)
  }

  @Test func savedProposalsFromEarlierVersionsStillDecode() throws {
    let saved = Data(#"{"muteActor":{"actorDID":"did:plc:alice"}}"#.utf8)
    let decoded = try JSONDecoder().decode(CopilotProposal.self, from: saved)
    #expect(decoded == .muteActor(actorDID: "did:plc:alice"))
    #expect(decoded.muteExpiry == nil)

    let timed = CopilotProposal.muteActor(actorDID: aliceDID, expiresAt: TimedMuteFixtures.start)
    let roundTripped = try JSONDecoder().decode(CopilotProposal.self, from: JSONEncoder().encode(timed))
    #expect(roundTripped == timed)
  }
}

#if canImport(FoundationModels)
@Suite("Ask Catbird timed mute proposals")
struct TimedMuteProposeActionTests {
  private static var supported: Bool {
    if #available(iOS 26.0, macOS 26.0, *) { return true }
    return false
  }

  @Test(.enabled(if: supported))
  func writtenLengthSetsTheProposalsEnd() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let context = CopilotContext.profile(did: "did:plc:alice", handle: "alice.test", displayName: "Alice")
    let sink = TurnProposalSink()
    let tool = ProposeActionTool(
      context: context,
      accountDID: "did:plc:viewer123",
      sink: sink,
      allowedActions: ["muteActor"],
      targetScope: .contextOnly,
      pinnedTargetHandle: nil,
      userPrompt: "Mute this account for 2 hours",
      entityRegistry: AskCatbirdEntityRegistry()
    )
    let before = Date()
    _ = try await tool.call(arguments: .init(
      action: "muteActor",
      payload: nil,
      targetRef: nil,
      secondaryTargetRef: nil,
      mutedWordTargets: nil,
      mutedWordActorTarget: nil,
      muteDuration: "5 days"
    ))
    let proposal = try #require(await sink.proposal)
    let expiresAt = try #require(proposal.muteExpiry)
    #expect(expiresAt.timeIntervalSince(before) >= 7_200 - 1)
    #expect(expiresAt.timeIntervalSince(before) <= 7_200 + 60)
  }

  @Test(.enabled(if: supported))
  func modelCannotAddAnEndTheUserDidNotAskFor() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let sink = TurnProposalSink()
    let tool = ProposeActionTool(
      context: .thread(anchorURI: "at://did:plc:alice/app.bsky.feed.post/456"),
      accountDID: "did:plc:viewer123",
      sink: sink,
      allowedActions: ["muteThread"],
      targetScope: .contextOnly,
      pinnedTargetHandle: nil,
      userPrompt: "Mute this thread",
      entityRegistry: AskCatbirdEntityRegistry()
    )
    _ = try await tool.call(arguments: .init(
      action: "muteThread",
      payload: nil,
      targetRef: nil,
      secondaryTargetRef: nil,
      mutedWordTargets: nil,
      mutedWordActorTarget: nil,
      muteDuration: "1 hour"
    ))
    #expect(await sink.proposal == .muteThread(uri: "at://did:plc:alice/app.bsky.feed.post/456"))
  }

  @Test(.enabled(if: supported))
  func twoLengthsAskInsteadOfProposing() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let sink = TurnProposalSink()
    let tool = ProposeActionTool(
      context: .general,
      accountDID: "did:plc:viewer123",
      sink: sink,
      allowedActions: ["addMutedWord"],
      targetScope: .contextOnly,
      pinnedTargetHandle: nil,
      userPrompt: "Mute the word spoilers for 2 days or maybe 3 days",
      entityRegistry: AskCatbirdEntityRegistry()
    )
    _ = try await tool.call(arguments: .init(
      action: "addMutedWord",
      payload: "spoilers",
      targetRef: nil,
      secondaryTargetRef: nil,
      mutedWordTargets: nil,
      mutedWordActorTarget: nil,
      muteDuration: nil
    ))
    #expect(await sink.proposal == nil)
  }
}
#endif
