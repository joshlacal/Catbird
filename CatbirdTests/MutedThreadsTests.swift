import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

// MARK: - Fixtures

private enum MutedThreadTestFixtures {
  static let accountADID = "did:plc:ewvi7nxzyoun6zhxrhs64oiz"
  static let accountBDID = "did:plc:z72i7hdynmk6r22z27h6tvur"
  static let rootURIString = "at://did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.bsky.feed.post/3l7nqwxq2gk2a"
  static let replyURIString = "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.post/3l7nqwxq2gk2b"
  static let start = Date(timeIntervalSince1970: 1_800_000_000)

  static func isolatedDefaults() -> UserDefaults {
    let suite = "blue.catbird.tests.mutedThreads.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
      Issue.record("Couldn't create an isolated UserDefaults suite")
      return .standard
    }
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  static func makePost(
    uri: String = rootURIString,
    authorDID: String = accountADID,
    handle: String = "alice.bsky.social",
    text: String = "Hello muted thread",
    threadMuted: Bool? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    let postURI = try ATProtocolURI(uriString: uri)
    let did = try DID(didString: authorDID)
    let parsedHandle = try Handle(handleString: handle)
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: did,
      handle: parsedHandle,
      displayName: "Alice",
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let cid = CIDString(CID.fromDAGCBOR(Data(uri.utf8)))
    let viewer = threadMuted.map { muted in
      AppBskyFeedDefs.ViewerState(
        repost: nil,
        like: nil,
        bookmarked: nil,
        threadMuted: muted,
        replyDisabled: nil,
        embeddingDisabled: nil,
        pinned: nil,
        knownLikers: nil
      )
    }
    return AppBskyFeedDefs.PostView(
      uri: postURI,
      cid: cid,
      author: author,
      record: .record(
        AppBskyFeedPost(
          text: text,
          createdAt: ATProtocolDate(date: start)
        )
      ),
      embed: nil,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: nil,
      indexedAt: ATProtocolDate(date: start),
      viewer: viewer,
      labels: nil,
      threadgate: nil,
      debug: nil
    )
  }

  static func makeThreadURI(index: Int) -> String {
    "at://did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.bsky.feed.post/3l7nqwxq2g\(String(format: "%03d", index))"
  }
}

// MARK: - Per-Account Indefinite Store Tests

@MainActor
@Suite("Muted threads per-account local store")
struct MutedThreadsStoreTests {
  @Test("Stores and persists indefinite thread mutes strictly per account DID")
  func isolatesRecordsByAccountDID() {
    let defaults = MutedThreadTestFixtures.isolatedDefaults()
    let storeA = MutedThreadsStore(accountDID: MutedThreadTestFixtures.accountADID, defaults: defaults)
    let storeB = MutedThreadsStore(accountDID: MutedThreadTestFixtures.accountBDID, defaults: defaults)

    let uriA = MutedThreadTestFixtures.makeThreadURI(index: 1)
    let uriB = MutedThreadTestFixtures.makeThreadURI(index: 2)

    storeA.record(uriA, mutedAt: MutedThreadTestFixtures.start)
    storeB.record(uriB, mutedAt: MutedThreadTestFixtures.start.addingTimeInterval(60))

    #expect(storeA.contains(uriA))
    #expect(!storeA.contains(uriB))
    #expect(storeB.contains(uriB))
    #expect(!storeB.contains(uriA))

    // Reloading from UserDefaults preserves strict per-account isolation.
    let reloadedA = MutedThreadsStore(accountDID: MutedThreadTestFixtures.accountADID, defaults: defaults)
    let reloadedB = MutedThreadsStore(accountDID: MutedThreadTestFixtures.accountBDID, defaults: defaults)
    #expect(reloadedA.allEntries.map(\.rootURI) == [uriA])
    #expect(reloadedB.allEntries.map(\.rootURI) == [uriB])
  }

  @Test("Rejects invalid thread URIs and removes records cleanly")
  func validatesAndRemovesEntries() {
    let defaults = MutedThreadTestFixtures.isolatedDefaults()
    let store = MutedThreadsStore(accountDID: MutedThreadTestFixtures.accountADID, defaults: defaults)

    store.record("not-a-valid-uri")
    store.record("did:plc:ewvi7nxzyoun6zhxrhs64oiz")
    #expect(store.allEntries.isEmpty)

    let validURI = MutedThreadTestFixtures.rootURIString
    store.record(validURI, mutedAt: MutedThreadTestFixtures.start)
    #expect(store.contains(validURI))

    store.remove(validURI)
    #expect(!store.contains(validURI))
    #expect(store.allEntries.isEmpty)

    let reloaded = MutedThreadsStore(accountDID: MutedThreadTestFixtures.accountADID, defaults: defaults)
    #expect(reloaded.allEntries.isEmpty)
  }
}

// MARK: - NUX Cap Safety Tests

@MainActor
@Suite("Indefinite thread mute NUX cap safety")
struct IndefiniteThreadMuteNuxSafetyTests {
  @Test("Indefinite thread mutes stay in local storage and never write Bluesky NUX records")
  func indefiniteThreadMutesDoNotConsumeNuxSlots() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "https://invalid.example.com")!)
    let appState = AppState(userDID: MutedThreadTestFixtures.accountADID, client: client)
    appState.graphManager.muteThreadOverride = { _ in true }
    appState.graphManager.unmuteThreadOverride = { _ in true }

    let rootURI = try ATProtocolURI(uriString: MutedThreadTestFixtures.makeThreadURI(index: 42))
    let muted = try await appState.muteThread(threadRootUri: rootURI, for: .indefinite)
    #expect(muted)
    #expect(appState.mutedThreadsStore.contains(rootURI.uriString()))
    #expect(appState.timedMuteManager.expiry(for: .thread, subject: rootURI.uriString()) == nil)

    // Verify TimedMuteMergePlan produces no outgoing NUX record for indefinite mutes.
    let plan = TimedMuteMergePlan.make(
      local: TimedMuteState(entries: appState.timedMuteManager.entries, pendingRemovals: [:]),
      remote: [],
      now: MutedThreadTestFixtures.start
    )
    #expect(plan.outgoing == nil)

    // Clean up local UserDefaults entry written by AppState's default store.
    _ = try await appState.unmuteThread(threadRootUri: rootURI)
    #expect(!appState.mutedThreadsStore.contains(rootURI.uriString()))
  }
}

// MARK: - PostContextMenuViewModel Unmute Tests

@MainActor
@Suite("PostContextMenuViewModel thread mute & unmute")
struct PostContextMenuThreadMuteTests {
  @Test("unmuteThread clears timed mute, flips isThreadMuted across posts sharing root, and shows toast")
  func unmuteTimedThreadSynchronizesAcrossPosts() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "https://invalid.example.com")!)
    let appState = AppState(userDID: MutedThreadTestFixtures.accountADID, client: client)
    var unmutedURIs: [String] = []
    appState.graphManager.muteThreadOverride = { _ in true }
    appState.graphManager.unmuteThreadOverride = { uri in
      unmutedURIs.append(uri.uriString())
      return true
    }

    let rootPost = try MutedThreadTestFixtures.makePost(uri: MutedThreadTestFixtures.rootURIString)
    let replyPost = try MutedThreadTestFixtures.makePost(uri: MutedThreadTestFixtures.replyURIString)
    let rootVM = PostContextMenuViewModel(appState: appState, post: rootPost)
    let replyVM = PostContextMenuViewModel(
      appState: appState,
      post: replyPost,
      rootPostURI: rootPost.uri
    )

    #expect(!rootVM.isThreadMuted)
    #expect(!replyVM.isThreadMuted)

    await rootVM.muteThread(duration: .oneDay)
    #expect(rootVM.isThreadMuted)
    #expect(replyVM.isThreadMuted)
    #expect(rootVM.threadMuteRemainingDescription != nil)
    #expect(replyVM.threadMuteRemainingDescription != nil)

    await replyVM.unmuteThread()
    #expect(unmutedURIs == [rootPost.uri.uriString()])
    #expect(!rootVM.isThreadMuted)
    #expect(!replyVM.isThreadMuted)
    #expect(rootVM.threadMuteRemainingDescription == nil)
    #expect(appState.timedMuteManager.expiry(for: .thread, subject: rootPost.uri.uriString()) == nil)
    #expect(appState.toastManager.currentToast?.message == String(localized: "Thread unmuted", comment: "Toast shown after unmuting a thread"))
  }

  @Test("unmuteThread clears server-reported threadMuted from another Bluesky client")
  func unmuteThreadFromOtherClient() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "https://invalid.example.com")!)
    let appState = AppState(userDID: MutedThreadTestFixtures.accountADID, client: client)
    appState.graphManager.unmuteThreadOverride = { _ in true }

    let mutedOnWebPost = try MutedThreadTestFixtures.makePost(
      uri: MutedThreadTestFixtures.rootURIString,
      threadMuted: true
    )
    let vm = PostContextMenuViewModel(appState: appState, post: mutedOnWebPost)

    #expect(vm.isThreadMuted)
    #expect(vm.threadMuteRemainingDescription == nil)

    await vm.unmuteThread()
    #expect(!vm.isThreadMuted)
    #expect(appState.graphManager.threadMuteOverride(for: mutedOnWebPost.uri.uriString()) == false)
  }

  @Test("unmuteThread is skipped for private circle visibility context")
  func unmuteThreadSkippedForCircleContext() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "https://invalid.example.com")!)
    let appState = AppState(userDID: MutedThreadTestFixtures.accountADID, client: client)
    var called = false
    appState.graphManager.unmuteThreadOverride = { _ in
      called = true
      return true
    }

    let post = try MutedThreadTestFixtures.makePost(uri: MutedThreadTestFixtures.rootURIString, threadMuted: true)
    let circle = CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/blue.catbird.circle/3abc"),
      circleId: try TID(tidString: "3l7familycirc"),
      name: "Friends",
      owner: try DID(didString: MutedThreadTestFixtures.accountADID),
      memberCount: 3,
      muted: false,
      latestKeyVersion: nil
    )
    let vm = PostContextMenuViewModel(
      appState: appState,
      post: post,
      visibilityContext: .circle(circle)
    )

    await vm.unmuteThread()
    #expect(!called)
    #expect(appState.toastManager.currentToast == nil)
  }
}

// MARK: - MutedThreadsModel Tests

@MainActor
@Suite("MutedThreadsModel loading, batching, removal, and retry")
struct MutedThreadsModelTests {
  @Test("Loads timed and indefinite mutes in batches of at most 25 and falls back to URI for deleted posts")
  func batchesHydrationAndFallsBackForDeletedPosts() async {
    let model = MutedThreadsModel()
    var batchSizes: [Int] = []

    let records: [MutedThreadsModel.Record] = (0..<30).map { index in
      MutedThreadsModel.Record(
        rootURI: MutedThreadTestFixtures.makeThreadURI(index: index),
        expiresAt: index % 2 == 0 ? MutedThreadTestFixtures.start.addingTimeInterval(3_600) : nil,
        sortDate: MutedThreadTestFixtures.start.addingTimeInterval(TimeInterval(index))
      )
    }
    let deletedURI = MutedThreadTestFixtures.makeThreadURI(index: 5)

    model.configure(.init(
      isCurrent: { true },
      listRecords: { records },
      hydrateBatch: { batch in
        batchSizes.append(batch.count)
        var result: [String: MutedThreadsModel.HydratedPost] = [:]
        for uri in batch {
          let uriString = uri.uriString()
          guard uriString != deletedURI else { continue }
          result[uriString] = MutedThreadsModel.HydratedPost(
            rootURI: uriString,
            authorDisplayName: "Author",
            authorHandle: "author.bsky.social",
            authorAvatar: nil,
            text: "Preview text"
          )
        }
        return result
      },
      unmute: { _ in true }
    ))

    await model.load()

    #expect(batchSizes == [25, 5])
    #expect(model.hasLoaded)
    #expect(model.entries.count == 30)
    #expect(model.errorMessage == nil)

    let deletedEntry = model.entries.first { $0.rootURI == deletedURI }
    #expect(deletedEntry != nil)
    #expect(deletedEntry?.isHydrated == false)
    #expect(deletedEntry?.authorHandle == nil)
    #expect(deletedEntry?.previewText == nil)
  }

  @Test("Failed unmute preserves entry and retry succeeds cleanly")
  func failedUnmuteAndRetry() async {
    let model = MutedThreadsModel()
    let uri = MutedThreadTestFixtures.makeThreadURI(index: 1)
    var unmuteSucceeds = false
    var unmutedCount = 0

    model.configure(.init(
      isCurrent: { true },
      listRecords: {
        [MutedThreadsModel.Record(rootURI: uri, expiresAt: nil, sortDate: MutedThreadTestFixtures.start)]
      },
      hydrateBatch: { _ in
        [uri: MutedThreadsModel.HydratedPost(
          rootURI: uri,
          authorDisplayName: "Clara Vance",
          authorHandle: "claravance.art",
          authorAvatar: nil,
          text: "Live-tweeting tonight's doubleheader"
        )]
      },
      unmute: { _ in
        unmutedCount += 1
        return unmuteSucceeds
      }
    ))

    await model.load()
    #expect(model.entries.count == 1)

    let entry = model.entries[0]
    await model.unmute(entry)
    #expect(model.entries.count == 1)
    #expect(model.errorMessage != nil)
    #expect(unmutedCount == 1)

    unmuteSucceeds = true
    await model.retry()
    #expect(model.entries.isEmpty)
    #expect(model.errorMessage == nil)
    #expect(unmutedCount == 2)
  }

  @Test("Failed load surfaces error and retry reloads entries")
  func failedLoadAndRetry() async {
    let model = MutedThreadsModel()
    let uri = MutedThreadTestFixtures.makeThreadURI(index: 7)
    var shouldFail = true

    model.configure(.init(
      isCurrent: { true },
      listRecords: {
        [MutedThreadsModel.Record(rootURI: uri, expiresAt: nil, sortDate: MutedThreadTestFixtures.start)]
      },
      hydrateBatch: { _ in
        if shouldFail {
          throw URLError(.notConnectedToInternet)
        }
        return [uri: MutedThreadsModel.HydratedPost(
          rootURI: uri,
          authorDisplayName: "Maya Lin",
          authorHandle: "mayalin.bsky.social",
          authorAvatar: nil,
          text: "Transit map redesign"
        )]
      },
      unmute: { _ in true }
    ))

    await model.load()
    #expect(!model.hasLoaded)
    #expect(model.errorMessage != nil)

    shouldFail = false
    await model.retry()
    #expect(model.hasLoaded)
    #expect(model.errorMessage == nil)
    #expect(model.entries.map(\.rootURI) == [uri])
  }

  @Test("Account switch cancels in-flight hydration and drops stale results")
  func accountSwitchDropsStaleHydration() async {
    let model = MutedThreadsModel()
    let staleURI = MutedThreadTestFixtures.makeThreadURI(index: 1)
    let nextURI = MutedThreadTestFixtures.makeThreadURI(index: 2)
    var staleStarted = false
    var releaseStale: CheckedContinuation<Void, Never>?

    model.configure(.init(
      isCurrent: { true },
      listRecords: {
        [MutedThreadsModel.Record(rootURI: staleURI, expiresAt: nil, sortDate: MutedThreadTestFixtures.start)]
      },
      hydrateBatch: { _ in
        staleStarted = true
        await withCheckedContinuation { continuation in
          releaseStale = continuation
        }
        return [staleURI: MutedThreadsModel.HydratedPost(
          rootURI: staleURI,
          authorDisplayName: "Stale",
          authorHandle: "stale.test",
          authorAvatar: nil,
          text: "Stale post"
        )]
      },
      unmute: { _ in true }
    ))

    let firstLoad = Task { await model.load() }
    while !staleStarted {
      await Task.yield()
    }

    // Switch account while first hydration is in flight.
    model.configure(.init(
      isCurrent: { true },
      listRecords: {
        [MutedThreadsModel.Record(rootURI: nextURI, expiresAt: nil, sortDate: MutedThreadTestFixtures.start)]
      },
      hydrateBatch: { _ in
        [nextURI: MutedThreadsModel.HydratedPost(
          rootURI: nextURI,
          authorDisplayName: "Current",
          authorHandle: "current.test",
          authorAvatar: nil,
          text: "Current account post"
        )]
      },
      unmute: { _ in true }
    ))

    releaseStale?.resume()
    await firstLoad.value

    await model.load()
    #expect(model.entries.map(\.rootURI) == [nextURI])
  }
}

// MARK: - Settings Catalog & Routing Tests

@Suite("Muted Threads settings registration")
struct MutedThreadsSettingsRegistrationTests {
  @Test("Settings search finds Muted Threads")
  func settingsSearchFindsMutedThreads() {
    let results = SettingsCatalog.search("muted threads")
    #expect(results.contains { $0.target.screen == .mutedThreads })
  }

  #if os(macOS)
  @Test("macOS Settings routes Muted Threads under Moderation")
  func macOSSettingsRoutesMutedThreadsUnderModeration() {
    #expect(MacOSSettingsPane.rootPane(for: .mutedThreads) == .screen(.moderation))
      #expect(MacOSSettingsPane.screen(.mutedThreads).iconFamily == .moderation)
  }
  #endif
}
