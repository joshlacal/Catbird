import Foundation
import Petrel
import Testing
@testable import Catbird

@MainActor
struct FeedLibraryActionsTests {
  private let did = "did:plc:librarytest"
  private func uri(_ key: String = "new") throws -> ATProtocolURI {
    try ATProtocolURI(uriString: "at://did:plc:feedcreator/app.bsky.feed.generator/\(key)")
  }

  @Test func pinnedOrderPreservesMembershipAndOtherPreferences() async throws {
    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following", "unknown-type", "selected", "remote-new"]
    prefs.savedFeeds = ["saved"]
    prefs.primaryLanguage = "fr"
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in writes += 1; return .synced })
    await actions.refresh()
    #expect(writes == 0)
    try await actions.reorderPinned(["selected", "following", "unknown-type"])
    #expect(prefs.pinnedFeeds == ["selected", "following", "unknown-type", "remote-new"])
    #expect(prefs.savedFeeds == ["saved"])
    #expect(prefs.primaryLanguage == "fr")
    #expect(writes == 1)
  }

  @Test func pinnedOrderFailureRetainsRetryWithoutChangingConfirmedOrder() async throws {
    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following", "selected"]
    var fails = true
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      if fails { throw NSError(domain: "Local", code: 1) }
      return .synced
    })
    do { try await actions.reorderPinned(["selected", "following"]); Issue.record("Failure returned success") } catch {}
    #expect(prefs.pinnedFeeds == ["following", "selected"])
    fails = false
    try await actions.retryPinnedOrder()
    #expect(prefs.pinnedFeeds == ["selected", "following"])
  }

  @Test func pendingPinnedOrderSurvivesRecreationAndNewRemoteMembership() async throws {
    let suite = "FeedLibraryOrderTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = FeedLibraryPendingStore(defaults: defaults)
    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following", "selected"]
    let original = FeedLibraryActions(accountDID: did, pendingStore: store, read: { prefs }, persist: { _ in .pendingSync("Offline") })
    do { try await original.reorderPinned(["selected", "following"]) } catch {}
    prefs.pinnedFeeds = ["following", "remote-new", "selected"]
    let recreated = FeedLibraryActions(accountDID: did, pendingStore: store, read: { prefs }, persist: { _ in .synced })
    await recreated.refresh()
    #expect(recreated.pinnedFeeds == ["selected", "following", "remote-new"])
    try await recreated.retryPinnedOrder()
    #expect(prefs.pinnedFeeds == ["selected", "following", "remote-new"])
    #expect(store.pinnedOrder(accountDID: did) == nil)
  }

  @Test func pinnedServerOrderKeepsIDsTypesAndUnpinnedSlots() {
    let order = FeedLibraryPendingStore.PinnedOrder(uris: ["chosen", "following"], revision: UUID())
    let feeds: [AppBskyActorDefs.SavedFeed] = [
      .init(id: "timeline-id", type: "timeline", value: "following", pinned: true),
      .init(id: "saved-id", type: "future", value: "saved", pinned: false),
      .init(id: "chosen-id", type: "future", value: "chosen", pinned: true),
      .init(id: "remote-id", type: "feed", value: "remote-new", pinned: true)
    ]
    let result = FeedLibraryServerMerge.applyPinnedOrder(order, to: feeds)
    #expect(result.map(\.id) == ["chosen-id", "saved-id", "timeline-id", "remote-id"])
    #expect(result.map(\.type) == ["future", "future", "timeline", "feed"])
    #expect(result.map(\.value) == ["chosen", "saved", "following", "remote-new"])
  }

  @Test func savedOrderKeepsServerIDsAndUnrelatedSlots() {
    let order = FeedLibraryPendingStore.SavedOrder(uris: ["chosen", "saved"], revision: UUID())
    let feeds: [AppBskyActorDefs.SavedFeed] = [
      .init(id: "saved-id", type: "feed", value: "saved", pinned: false),
      .init(id: "future-id", type: "future", value: "remote-new", pinned: false),
      .init(id: "timeline-id", type: "timeline", value: "following", pinned: true),
      .init(id: "chosen-id", type: "feed", value: "chosen", pinned: false)
    ]
    let result = FeedLibraryServerMerge.applySavedOrder(order, to: feeds)
    #expect(result.map(\.id) == ["chosen-id", "future-id", "timeline-id", "saved-id"])
    #expect(result.map(\.type) == ["feed", "future", "timeline", "feed"])
    #expect(result.map(\.pinned) == [false, false, true, false])
  }

  @Test func addPreservesDefaultAndOtherFields() async throws {
    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following", "existing"]
    prefs.savedFeeds = ["saved"]
    prefs.primaryLanguage = "fr"
    prefs.adultContentEnabled = true
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in .synced })
    let feed = try uri()
    #expect(try await actions.add(feed) == .saved)
    #expect(prefs.pinnedFeeds == ["following", "existing"])
    #expect(prefs.savedFeeds == ["saved", feed.uriString()])
    #expect(prefs.primaryLanguage == "fr")
    #expect(prefs.adultContentEnabled)
  }

  @Test func addingExistingFeedIsIdempotent() async throws {
    let prefs = Preferences(accountDID: did)
    let feed = try uri()
    prefs.savedFeeds = [feed.uriString()]
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      writes += 1
      return .synced
    })
    #expect(try await actions.add(feed) == .saved)
    #expect(writes == 0)
  }

  @Test func pinPreservesOtherPinnedOrder() async throws {
    let prefs = Preferences(accountDID: did)
    let feed = try uri()
    prefs.pinnedFeeds = ["other", "following", "last"]
    prefs.savedFeeds = ["saved", feed.uriString()]
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in .synced })
    #expect(try await actions.add(feed, to: .pinned) == .pinned)
    #expect(prefs.pinnedFeeds == ["other", "following", "last", feed.uriString()])
    #expect(prefs.savedFeeds == ["saved"])
  }

  @Test func saveFailureDoesNotReportSuccess() async throws {
    let prefs = Preferences(accountDID: did)
    prefs.savedFeeds = ["existing"]
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      throw NSError(domain: "LocalWrite", code: 1)
    })
    let feed = try uri()
    do { _ = try await actions.add(feed); Issue.record("Local failure returned success") } catch {}
    #expect(prefs.savedFeeds == ["existing"])
    #expect(actions.membership(for: feed) == .absent)
    guard case .failed = actions.state(for: feed) else { Issue.record("Missing failure state"); return }
  }

  @Test func pendingSyncRetainsLocalMembershipAndRetries() async throws {
    let prefs = Preferences(accountDID: did)
    var writes = 0
    var notifications = 0
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      writes += 1
      return writes == 1 ? .pendingSync("Offline") : .synced
    }, invalidate: { notifications += 1 })
    let feed = try uri()
    do { _ = try await actions.add(feed); Issue.record("Pending sync returned success") } catch {}
    #expect(actions.membership(for: feed) == .saved)
    #expect(actions.state(for: feed) == .pendingSync(FeedLibraryActions.pendingSyncMessage))
    #expect(notifications == 1)
    #expect(try await actions.add(feed) == .saved)
    #expect(writes == 2)
    #expect(notifications == 2)
    #expect(prefs.savedFeeds == [feed.uriString()])
  }

  @Test func rapidSameFeedAddsPerformOneWrite() async throws {
    let prefs = Preferences(accountDID: did)
    let gate = LibraryWriteGate()
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      writes += 1
      await gate.wait()
      return .synced
    })
    let feed = try uri()
    let first = Task { try await actions.add(feed) }
    while writes == 0 { await Task.yield() }
    let second = Task { try await actions.add(feed) }
    await Task.yield()
    gate.release()
    #expect(try await first.value == .saved)
    #expect(try await second.value == .saved)
    #expect(writes == 1)
    #expect(prefs.savedFeeds == [feed.uriString()])
  }

  @Test func concurrentDifferentFeedsPreserveBothWrites() async throws {
    let prefs = Preferences(accountDID: did)
    let gate = LibraryWriteGate()
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      writes += 1
      if writes == 1 { await gate.wait() }
      return .synced
    })
    let a = try uri("a"), b = try uri("b")
    let first = Task { try await actions.add(a) }
    while writes == 0 { await Task.yield() }
    let second = Task { try await actions.add(b) }
    await Task.yield()
    #expect(writes == 1)
    gate.release()
    _ = try await first.value
    _ = try await second.value
    #expect(prefs.savedFeeds == [a.uriString(), b.uriString()])
  }

  @Test func retryRetainsRemovalIntent() async throws {
    let prefs = Preferences(accountDID: did)
    let feed = try uri()
    prefs.savedFeeds = [feed.uriString()]
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      writes += 1
      return writes == 1 ? .pendingSync("Offline") : .synced
    })
    do { try await actions.remove(feed); Issue.record("Pending sync returned success") } catch {}
    try await actions.retry(feed)
    #expect(writes == 2)
    #expect(prefs.savedFeeds.isEmpty)
    #expect(actions.state(for: feed) == .success(.absent))
  }

  @Test func pendingIntentSurvivesRecreationAndServerRefresh() async throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following", "old"]
    let feed = try uri()
    let original = FeedLibraryActions(accountDID: did, pendingStore: store, read: { prefs },
      persist: { _ in .pendingSync("Offline") })
    do { _ = try await original.add(feed, to: .pinned) } catch {}
    // The manager applies this exact overlay before saving a server refresh.
    var serverPinned = ["following", "remote-new", "old"]
    var serverSaved = ["remote-saved"]
    let recreatedStore = FeedLibraryPendingStore(defaults: defaults)
    recreatedStore.reconcile(accountDID: did, pinned: &serverPinned, saved: &serverSaved)
    #expect(serverPinned == ["following", "remote-new", "old", feed.uriString()])
    #expect(serverSaved == ["remote-saved"])
    prefs.pinnedFeeds = serverPinned
    prefs.savedFeeds = serverSaved
    var writes = 0
    let recreated = FeedLibraryActions(accountDID: did, pendingStore: recreatedStore, read: { prefs },
      persist: { _ in writes += 1; return .synced })
    await recreated.refresh()
    guard case .pendingSync = recreated.state(for: feed) else { Issue.record("Lost pending state"); return }
    try await recreated.retry(feed)
    #expect(writes == 1)
    #expect(recreatedStore.entries(accountDID: did).isEmpty)
    #expect(prefs.pinnedFeeds == serverPinned)
  }

  @Test func durableIntentsAreAccountScopedAndRevisionChecked() throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let key = try uri().uriString()
    let first = store.record(uri: key, intent: .saved, accountDID: did)
    let second = store.record(uri: key, intent: .removed, accountDID: did)
    store.complete(first, accountDID: did)
    #expect(store.entries(accountDID: did) == [second])
    #expect(store.entries(accountDID: "another").isEmpty)
    var pinned = ["following", key, "last"], saved = ["other", key]
    store.reconcile(accountDID: did, pinned: &pinned, saved: &saved)
    #expect(pinned == ["following", "last"])
    #expect(saved == ["other"])
  }

  @Test func localFailureRestoresPreviousDurableIntent() async throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let feed = try uri()
    let previous = store.record(uri: feed.uriString(), intent: .saved, accountDID: did)
    let prefs = Preferences(accountDID: did)
    prefs.savedFeeds = [feed.uriString()]
    let actions = FeedLibraryActions(accountDID: did, pendingStore: store, read: { prefs }, persist: { _ in
      throw NSError(domain: "Local", code: 1)
    })
    do { _ = try await actions.add(feed, to: .pinned) } catch {}
    #expect(store.entries(accountDID: did) == [previous])
    #expect(prefs.savedFeeds == [feed.uriString()])
  }

  @Test func legacyRemovalSupersedesOfflineAdd() throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let key = try uri().uriString()
    store.record(uri: key, intent: .saved, accountDID: did)
    store.supersedePending(accountDID: did, pinned: ["following"], saved: [])
    var pinned = ["following"], saved = ["remote", key]
    store.reconcile(accountDID: did, pinned: &pinned, saved: &saved)
    #expect(saved == ["remote"])
    #expect(store.entries(accountDID: did).first?.intent == .removed)
  }

  @Test func legacyUnpinSupersedesOfflinePin() throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let key = try uri().uriString()
    store.record(uri: key, intent: .pinned, accountDID: did)
    store.supersedePending(accountDID: did, pinned: ["following"], saved: [key])
    var pinned = ["following", key], saved = ["remote"]
    store.reconcile(accountDID: did, pinned: &pinned, saved: &saved)
    #expect(pinned == ["following"])
    #expect(saved == ["remote", key])
    #expect(store.entries(accountDID: did).first?.intent == .unpinned)
  }

  @Test func serverMergePreservesRemoteFeedsIDsTypesAndOrder() {
    let intents = [FeedLibraryPendingStore.Entry(uri: "new", intent: .saved, revision: UUID()),
      .init(uri: "target", intent: .pinned, revision: UUID())]
    let feeds: [AppBskyActorDefs.SavedFeed] = [
      .init(id: "timeline-id", type: "timeline", value: "following", pinned: true),
      .init(id: "remote-id", type: "list", value: "remote", pinned: true),
      .init(id: "target-id", type: "feed", value: "target", pinned: false)]
    let result = FeedLibraryServerMerge.apply(intents, to: feeds, newIDs: ["new": "new-id"])
    #expect(result.map(\.value) == ["following", "remote", "new", "target"])
    #expect(result.map(\.id) == ["timeline-id", "remote-id", "new-id", "target-id"])
    #expect(result.map(\.type) == ["timeline", "list", "feed", "feed"])
    #expect(result.map(\.pinned) == [true, true, false, true])
  }

  @Test func pinMixedServerOrderPreservesDefault() {
    let entry = FeedLibraryPendingStore.Entry(uri: "saved", intent: .pinned, revision: UUID())
    let feeds: [AppBskyActorDefs.SavedFeed] = [
      .init(id: "s", type: "feed", value: "saved", pinned: false),
      .init(id: "d", type: "timeline", value: "following", pinned: true)]
    let result = FeedLibraryServerMerge.apply([entry], to: feeds, newIDs: [:])
    #expect(result.filter(\.pinned).map(\.value) == ["following", "saved"])
  }

  @Test func liveRetryUsesSupersedingLegacyRemoval() async throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let prefs = Preferences(accountDID: did)
    let feed = try uri()
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, pendingStore: store, read: { prefs }, persist: { _ in
      writes += 1; return writes == 1 ? .pendingSync("Offline") : .synced
    })
    do { _ = try await actions.add(feed) } catch {}
    prefs.savedFeeds = []
    store.supersedePending(accountDID: did, pinned: prefs.pinnedFeeds, saved: [])
    try await actions.retry(feed)
    #expect(prefs.savedFeeds.isEmpty)
    #expect(actions.state(for: feed) == .success(.absent))
  }

  @Test func failedLegacySaveRestoresPriorPendingRevision() throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let key = try uri().uriString()
    let prior = store.record(uri: key, intent: .saved, accountDID: did)
    let changes = store.supersedePending(accountDID: did, pinned: [], saved: [])
    for change in changes {
      store.complete(change.replacement, accountDID: did, restoring: change.previous)
    }
    #expect(store.entries(accountDID: did) == [prior])
  }

  @Test func acknowledgedIntentCannotBeRecreatedByStaleRetry() async throws {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    let prefs = Preferences(accountDID: did)
    let feed = try uri()
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, pendingStore: store, read: { prefs }, persist: { _ in
      writes += 1; return .pendingSync("Offline")
    })
    do { _ = try await actions.add(feed) } catch {}
    for entry in store.entries(accountDID: did) { store.complete(entry, accountDID: did) }
    prefs.savedFeeds = []
    try await actions.retry(feed)
    #expect(writes == 1)
    #expect(actions.membership(for: feed) == .absent)
    #expect(actions.state(for: feed) == .idle)
  }

  @Test func v1MigrationPreservesTimelinePlacementAndListType() {
    let list = "at://did:plc:creator/app.bsky.graph.list/list"
    let result = FeedLibraryServerMerge.migrateV1(pinned: ["first", list],
      saved: ["first", list, "saved"], timelineIndex: 1,
      newIDs: ["first": "a", list: "b", "saved": "c", "following": "d"])
    #expect(result.map(\.value) == ["first", "following", list, "saved"])
    #expect(result.map(\.type) == ["feed", "timeline", "list", "feed"])
    #expect(result.map(\.pinned) == [true, true, true, false])
    let clamped = FeedLibraryServerMerge.migrateV1(pinned: ["first"], saved: [], timelineIndex: 99,
      newIDs: ["first": "a", "following": "d"])
    #expect(clamped.map(\.value) == ["first", "following"])
  }

  @Test func legacyConfirmationDoesNotOverlayLaterRemoteMembership() {
    let defaults = UserDefaults(suiteName: "FeedLibraryTests.\(UUID().uuidString)")!
    let store = FeedLibraryPendingStore(defaults: defaults)
    store.record(uri: "removed", intent: .removed, accountDID: did)
    let captured = store.entries(accountDID: did)
    for entry in captured { store.complete(entry, accountDID: did) }
    var pinned = ["following"], saved = ["removed", "remote"]
    store.reconcile(accountDID: did, pinned: &pinned, saved: &saved)
    #expect(saved == ["removed", "remote"])
  }

  @Test func emptyServerLibraryKeepsFollowingDefaultWhenSavingAndPinning() {
    let saved = FeedLibraryPendingStore.Entry(uri: "new", intent: .saved, revision: UUID())
    let result = FeedLibraryServerMerge.apply([saved], to: [],
      newIDs: ["following": "timeline-id", "new": "new-id"])
    #expect(result.map(\.value) == ["following", "new"])
    #expect(result.map(\.pinned) == [true, false])
    let pin = FeedLibraryPendingStore.Entry(uri: "new", intent: .pinned, revision: UUID())
    let pinned = FeedLibraryServerMerge.apply([pin], to: result, newIDs: ["following": "unused"])
    #expect(pinned.filter(\.pinned).map(\.value) == ["following", "new"])
    let directlyPinned = FeedLibraryServerMerge.apply([pin], to: [],
      newIDs: ["following": "timeline-id", "new": "new-id"])
    #expect(directlyPinned.filter(\.pinned).map(\.value) == ["following", "new"])
  }

  @Test func missingTimelineDoesNotReplaceExistingPinnedDefault() {
    let entry = FeedLibraryPendingStore.Entry(uri: "new", intent: .pinned, revision: UUID())
    let result = FeedLibraryServerMerge.apply([entry], to: [
      .init(id: "existing-id", type: "feed", value: "existing-default", pinned: true)],
      newIDs: ["following": "timeline-id", "new": "new-id"])
    #expect(result.filter(\.pinned).map(\.value) == ["existing-default", "following", "new"])
  }

  @Test func timelineClassifierMatchesOnlySystemValues() {
    #expect(SystemFeedTypes.isTimelineFeed("following"))
    #expect(SystemFeedTypes.isTimelineFeed("home"))
    #expect(!SystemFeedTypes.isTimelineFeed("at://did:plc:creator/app.bsky.feed.generator/following-plus"))
    #expect(!SystemFeedTypes.isTimelineFeed("at://did:plc:creator/app.bsky.feed.generator/quiet-timeline"))
    #expect(SystemFeedTypes.savedFeedType(for: "at://did:plc:creator/app.bsky.graph.list/l") == "list")
  }

  @Test func addingFeedNamedLikeTimelineSavesItAsFeed() {
    let feed = "at://did:plc:creator/app.bsky.feed.generator/following-plus"
    let entry = FeedLibraryPendingStore.Entry(uri: feed, intent: .saved, revision: UUID())
    let result = FeedLibraryServerMerge.apply([entry], to: [
      .init(id: "t", type: "timeline", value: "following", pinned: true)],
      newIDs: ["following": "unused", feed: "f"])
    #expect(result.map(\.value) == ["following", feed])
    #expect(result.map(\.type) == ["timeline", "feed"])
  }

  @Test func existingLibraryWithoutTimelineIsNotGivenOne() {
    let entry = FeedLibraryPendingStore.Entry(uri: "new", intent: .saved, revision: UUID())
    let result = FeedLibraryServerMerge.apply([entry], to: [
      .init(id: "a", type: "feed", value: "existing", pinned: true)],
      newIDs: ["following": "timeline-id", "new": "new-id"], ensureTimeline: false)
    #expect(result.map(\.value) == ["existing", "new"])
  }

  @Test func normalizeRepairsMisTypedAndDuplicateTimelines() {
    let feed = "at://did:plc:creator/app.bsky.feed.generator/following-plus"
    let result = FeedLibraryServerMerge.normalize([
      .init(id: "t1", type: "timeline", value: "following", pinned: true),
      .init(id: "f", type: "timeline", value: feed, pinned: true),
      .init(id: "t2", type: "timeline", value: "following", pinned: false),
      .init(id: "s", type: "feed", value: "saved", pinned: false),
      .init(id: "s2", type: "feed", value: "saved", pinned: false)])
    #expect(result.map(\.id) == ["t1", "f", "s"])
    #expect(result.map(\.type) == ["timeline", "feed", "feed"])
  }

  @Test func timelineUnpinnedOnServerStaysPinnedLocally() {
    let prefs = Preferences(accountDID: did)
    prefs.updateFeeds(pinned: ["custom"], saved: ["following", "other"])
    #expect(prefs.pinnedFeeds == ["following", "custom"])
    #expect(prefs.savedFeeds == ["other"])
  }

  @Test func makeDefaultSurvivesSyncWhenServerUnpinsTimeline() {
    let order = FeedLibraryPendingStore.PinnedOrder(uris: ["x", "following", "a"], revision: UUID())
    let server = FeedLibraryServerMerge.applyPinnedOrder(order, to: [
      .init(id: "t", type: "timeline", value: "following", pinned: false),
      .init(id: "a", type: "feed", value: "a", pinned: true),
      .init(id: "x", type: "feed", value: "x", pinned: true)])
    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["x", "following", "a"]
    let pinned = FeedLibraryServerMerge.localPinnedValues(
      server: server.filter(\.pinned).map(\.value), local: prefs.pinnedFeeds)
    prefs.updateFeeds(pinned: pinned, saved: server.filter { !$0.pinned }.map(\.value))
    #expect(prefs.pinnedFeeds == ["x", "following", "a"])
    #expect(prefs.savedFeeds.isEmpty)
  }

  @Test func localTimelineKeepsItsSlotAfterSync() {
    #expect(FeedLibraryServerMerge.localPinnedValues(server: ["x", "a"], local: ["x", "a", "following"])
      == ["x", "a", "following"])
    #expect(FeedLibraryServerMerge.localPinnedValues(server: ["x", "new"], local: ["following", "x"])
      == ["following", "x", "new"])
    #expect(FeedLibraryServerMerge.localPinnedValues(server: ["remote", "x", "a"], local: ["x", "following", "a"])
      == ["remote", "x", "following", "a"])
    #expect(FeedLibraryServerMerge.localPinnedValues(server: ["a", "following"], local: ["following", "a"])
      == ["a", "following"])
  }

  @Test func wrongAccountCannotWrite() async throws {
    let prefs = Preferences(accountDID: "did:plc:another")
    var writes = 0
    let actions = FeedLibraryActions(accountDID: did, read: { prefs }, persist: { _ in
      writes += 1
      return .synced
    })
    do { _ = try await actions.add(try uri()); Issue.record("Wrong account accepted") } catch {}
    #expect(writes == 0)
  }

  @Test func batchAddPinsMultipleURIsInSingleReadPersistAndInvalidate() async throws {
    let suite = "FeedLibraryBatchTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = FeedLibraryPendingStore(defaults: defaults)

    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following"]
    prefs.savedFeeds = ["existing-saved"]

    let f1 = try uri("one")
    let f2 = try uri("two")
    let f3 = try uri("three")
    let f4 = try uri("four")
    prefs.savedFeeds.append(f2.uriString())

    var reads = 0
    var writes = 0
    var invalidations = 0
    let actions = FeedLibraryActions(
      accountDID: did,
      pendingStore: store,
      read: { reads += 1; return prefs },
      persist: { _ in writes += 1; return .synced },
      invalidate: { invalidations += 1 }
    )

    let count = try await actions.add([f1, f2, f3, f4, f2], to: .pinned)
    #expect(count == 4)
    #expect(reads == 1)
    #expect(writes == 1)
    #expect(invalidations == 1)
    #expect(prefs.pinnedFeeds == ["following", f1.uriString(), f2.uriString(), f3.uriString(), f4.uriString()])
    #expect(prefs.savedFeeds == ["existing-saved"])
    #expect(store.entries(accountDID: did).isEmpty)
    for feed in [f1, f2, f3, f4] {
      #expect(actions.membership(for: feed) == .pinned)
      #expect(actions.state(for: feed) == .success(.pinned))
    }
  }

  @Test func batchAddRollsBackPreferencesAndPendingStoreOnLocalError() async throws {
    let suite = "FeedLibraryBatchRollbackTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = FeedLibraryPendingStore(defaults: defaults)

    let f1 = try uri("first")
    let f2 = try uri("second")
    let f3 = try uri("third")
    let previous = store.record(uri: f1.uriString(), intent: .saved, accountDID: did)

    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following"]
    prefs.savedFeeds = [f1.uriString(), "keep-saved"]

    var invalidations = 0
    let actions = FeedLibraryActions(
      accountDID: did,
      pendingStore: store,
      read: { prefs },
      persist: { _ in throw NSError(domain: "LocalBatchWrite", code: 1) },
      invalidate: { invalidations += 1 }
    )

    do {
      _ = try await actions.add([f1, f2, f3], to: .pinned)
      Issue.record("Local batch failure returned success")
    } catch {}

    #expect(invalidations == 0)
    #expect(prefs.pinnedFeeds == ["following"])
    #expect(prefs.savedFeeds == [f1.uriString(), "keep-saved"])
    #expect(store.entries(accountDID: did) == [previous])
    #expect(actions.membership(for: f1) == .saved)
    #expect(actions.membership(for: f2) == .absent)
    #expect(actions.membership(for: f3) == .absent)
    for feed in [f1, f2, f3] {
      guard case .failed = actions.state(for: feed) else {
        Issue.record("Expected failed state for \(feed.uriString())")
        return
      }
    }
  }

  @Test func batchAddPendingSyncMarksChangedURIsAndKeepsLocalState() async throws {
    let suite = "FeedLibraryBatchPendingSyncTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = FeedLibraryPendingStore(defaults: defaults)

    let alreadyPinned = try uri("already")
    let f2 = try uri("new-two")
    let f3 = try uri("new-three")

    let prefs = Preferences(accountDID: did)
    prefs.pinnedFeeds = ["following", alreadyPinned.uriString()]

    var reads = 0
    var writes = 0
    var invalidations = 0
    let actions = FeedLibraryActions(
      accountDID: did,
      pendingStore: store,
      read: { reads += 1; return prefs },
      persist: { _ in writes += 1; return .pendingSync("Offline") },
      invalidate: { invalidations += 1 }
    )

    do {
      _ = try await actions.add([alreadyPinned, f2, f3], to: .pinned)
      Issue.record("Pending sync batch returned success")
    } catch FeedLibraryActionError.pendingSync {}

    #expect(reads == 1)
    #expect(writes == 1)
    #expect(invalidations == 1)
    #expect(prefs.pinnedFeeds == ["following", alreadyPinned.uriString(), f2.uriString(), f3.uriString()])
    #expect(actions.membership(for: f2) == .pinned)
    #expect(actions.membership(for: f3) == .pinned)
    #expect(actions.state(for: alreadyPinned) == .success(.pinned))
    #expect(actions.state(for: f2) == .pendingSync(FeedLibraryActions.pendingSyncMessage))
    #expect(actions.state(for: f3) == .pendingSync(FeedLibraryActions.pendingSyncMessage))
    #expect(store.entries(accountDID: did).map(\.uri) == [f2.uriString(), f3.uriString()])
  }

  @Test func pendingStoreBatchRecordAndCompleteRespectsRevisions() throws {
    let suite = "FeedLibraryPendingBatchTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = FeedLibraryPendingStore(defaults: defaults)

    let u1 = try uri("b1").uriString()
    let u2 = try uri("b2").uriString()
    let u3 = try uri("b3").uriString()

    let priorU1 = store.record(uri: u1, intent: .saved, accountDID: did)
    let recorded = store.recordBatch([u1, u2, u3, u2], intent: .pinned, accountDID: did)
    #expect(recorded.count == 3)
    #expect(store.entries(accountDID: did).map(\.uri) == [u1, u2, u3])

    let newerU2 = store.record(uri: u2, intent: .removed, accountDID: did)
    store.completeBatch(recorded, accountDID: did, restoring: [u1: priorU1])

    let remaining = store.entries(accountDID: did)
    #expect(remaining.count == 2)
    #expect(remaining.contains(priorU1))
    #expect(remaining.contains(newerU2))
  }
}

@MainActor
private final class LibraryWriteGate {
  private var continuation: CheckedContinuation<Void, Never>?
  func wait() async { await withCheckedContinuation { continuation = $0 } }
  func release() { continuation?.resume(); continuation = nil }
}
