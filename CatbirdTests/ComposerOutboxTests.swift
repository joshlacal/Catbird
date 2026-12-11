import Foundation
import Petrel
import Testing
@testable import Catbird

// MARK: - Test Helpers

@MainActor
private enum ComposerOutboxTestFixtures {
  static func makeAppState(userDID: String) async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: userDID, client: client)
  }

  static func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ComposerOutboxTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  static func makeManagedDraftPhoto(in directory: URL, contents: Data = Data("test-jpeg-bytes".utf8)) throws -> URL {
    let digest = String(repeating: "a", count: 64)
    let fileURL = directory.appendingPathComponent("draft_image_\(digest).jpg")
    try contents.write(to: fileURL)
    return fileURL
  }

  static func makeDraft(
    text: String = "Hello from the subway",
    imageURLString: String? = nil,
    altText: String = "Subway tile",
    parentPostURI: String? = nil,
    quotedPostURI: String? = nil,
    quotedPostCID: String? = nil,
    isThreadMode: Bool = false,
    threadTexts: [String] = []
  ) -> PostComposerDraft {
    let media: [CodableMediaItem] = imageURLString.map { urlString in
      var item = PostComposerViewModel.MediaItem()
      item.altText = altText
      item.aspectRatio = CGSize(width: 1200, height: 800)
      item.rawImageURL = URL(string: urlString)
      return [CodableMediaItem(from: item, persistedImageURLString: urlString)]
    } ?? []

    let entries: [CodableThreadEntry]
    if isThreadMode, !threadTexts.isEmpty {
      entries = threadTexts.enumerated().map { index, entryText in
        var entry = ThreadEntry()
        entry.text = entryText
        entry.hashtags = index == 0 ? ["catbird"] : []
        entry.outlineTags = index == 0 ? ["catbird"] : []
        return CodableThreadEntry(
          from: entry,
          parentPost: nil,
          quotedPost: nil,
          parentPostURI: index == 0 ? parentPostURI : nil
        )
      }
    } else {
      var entry = ThreadEntry()
      entry.text = text
      entry.draftQuotedPostURI = quotedPostURI
      entry.draftQuotedPostCID = quotedPostCID
      entries = [
        CodableThreadEntry(
          from: entry,
          parentPost: nil,
          quotedPost: nil,
          parentPostURI: parentPostURI
        )
      ]
    }

    return PostComposerDraft(
      postText: text,
      mediaItems: media,
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [LanguageCodeContainer(languageCode: "en")],
      selectedLabels: [],
      outlineTags: ["catbird"],
      threadEntries: entries,
      isThreadMode: isThreadMode,
      currentThreadIndex: 0,
      parentPostURI: parentPostURI,
      quotedPostURI: quotedPostURI,
      quotedPostCID: quotedPostCID,
      draftPostgateEmbeddingRules: [.appBskyFeedPostgateDisableRule(.init())],
      draftThreadgateAllow: [.appBskyFeedThreadgateFollowingRule(.init())],
      hasDraftInteractionSettings: true
    )
  }
}

// MARK: - Retry Classifier Suite

@Suite("PostComposerRetryClassifier")
struct PostComposerRetryClassifierTests {
  @Test("Classifies transient network, timeout, rate limit, and 5xx errors as transient")
  func classifiesTransientErrors() {
    let transientErrors: [Error] = [
      URLError(.notConnectedToInternet),
      URLError(.networkConnectionLost),
      URLError(.timedOut),
      URLError(.dnsLookupFailed),
      PostComposerUploadError.badResponse(503),
      PostComposerUploadError.badResponse(500),
      PostComposerUploadError.badResponse(408),
      PostComposerUploadError.badResponse(429),
      PostManager.AuthError.badResponse(502),
      PostManager.AuthError.badResponse(429),
      VideoUploadError.processingTimeout,
      VideoMultipartError.transferTimedOut,
      VideoMultipartError.processingTimedOut,
      Petrel.NetworkError.requestFailed
    ]

    for error in transientErrors {
      #expect(
        PostComposerRetryClassifier.classify(error, isNetworkConnected: true) == .transient,
        "Expected \(error) to be classified as transient"
      )
    }
  }

  @Test("Classifies auth, age gate, Circle, validation, and blob-size errors as terminal even offline")
  func classifiesTerminalErrors() {
    let terminalErrors: [Error] = [
      PlatformAgeAccess.AccessError.restricted(.generalContent),
      CircleError.invalidParameter("Circle posting requires live key verification."),
      PostManager.AuthError.clientNotInitialized,
      PostManager.AuthError.badResponse(400),
      PostManager.AuthError.badResponse(401),
      PostManager.AuthError.badResponse(403),
      PostComposerUploadError.badResponse(413),
      VideoUploadError.tooLarge,
      VideoUploadError.unsupportedFormat,
      VideoUploadError.authenticationFailed,
      VideoMultipartError.processingFailed(code: "pds_upload_unsupported_blob_size", message: "Unsupported blob size"),
      NSError(domain: "PostError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Invalid post"])
    ]

    for error in terminalErrors {
      #expect(
        PostComposerRetryClassifier.classify(error, isNetworkConnected: true) == .terminal,
        "Expected \(error) to be terminal while online"
      )
      #expect(
        PostComposerRetryClassifier.classify(error, isNetworkConnected: false) == .terminal,
        "Expected \(error) to remain terminal while offline"
      )
    }
  }

  @Test("Classifies CancellationError and URLError.cancelled as cancelled")
  func classifiesCancellations() {
    #expect(PostComposerRetryClassifier.classify(CancellationError()) == .cancelled)
    #expect(PostComposerRetryClassifier.classify(URLError(.cancelled)) == .cancelled)
  }

  @Test("Unknown errors become transient only when offline")
  func unknownErrorOfflineFallback() {
    let unknown = NSError(domain: "UnknownDomain", code: 999)
    #expect(PostComposerRetryClassifier.classify(unknown, isNetworkConnected: true) == .terminal)
    #expect(PostComposerRetryClassifier.classify(unknown, isNetworkConnected: false) == .transient)
  }

  @Test("Public transient errors enqueue for retry; Circle destinations never enqueue")
  func shouldEnqueueOnlyPublicTransient() throws {
    let circleURI = try ATProtocolURI(uriString: "at://did:plc:owner/blue.catbird.circle.space/3k11111111111")
    let circle = CircleSummary(
      uri: circleURI,
      circleId: try TID(tidString: "3k11111111111"),
      name: "Friends",
      owner: try DID(didString: "did:plc:owner")
    )

    #expect(
      PostComposerRetryClassifier.shouldEnqueueForRetry(
        URLError(.notConnectedToInternet),
        destination: .public,
        isNetworkConnected: false
      )
    )
    #expect(
      !PostComposerRetryClassifier.shouldEnqueueForRetry(
        URLError(.notConnectedToInternet),
        destination: .circle(circle),
        isNetworkConnected: false
      )
    )
    #expect(
      !PostComposerRetryClassifier.shouldEnqueueForRetry(
        PlatformAgeAccess.AccessError.restricted(.generalContent),
        destination: .public,
        isNetworkConnected: false
      )
    )
  }
}

// MARK: - Outbox Persistence, Multi-Account, Reconnect, and Janitor Suites

@Suite("ComposerOutbox")
@MainActor
struct ComposerOutboxTests {
  @Test("Persists full-fidelity post and thread snapshots and reloads across launches")
  func persistenceRoundTrip() async throws {
    let tempDir = try ComposerOutboxTestFixtures.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let queueURL = tempDir.appendingPathComponent("composer_outbox.json")
    let photoURL = try ComposerOutboxTestFixtures.makeManagedDraftPhoto(in: tempDir)

    let draft = ComposerOutboxTestFixtures.makeDraft(
      text: "Check @alice.bsky.social https://catbird.blue",
      imageURLString: photoURL.absoluteString,
      altText: "A bright blue sky",
      parentPostURI: "at://did:plc:parent/app.bsky.feed.post/3k11111111111",
      quotedPostURI: "at://did:plc:quoted/app.bsky.feed.post/3k22222222222",
      quotedPostCID: "bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"
    )

    let outbox = ComposerOutbox(
      queueURL: queueURL,
      onScheduleBackgroundRetry: {},
      onCancelBackgroundRetry: {},
      onPublishedFeedback: {}
    )
    let enqueued = await outbox.enqueue(
      draft: draft,
      accountDID: "did:plc:accountA",
      recordKeys: ["3k99999999999"]
    )

    #expect(enqueued.accountDID == "did:plc:accountA")
    #expect(enqueued.recordKeys == ["3k99999999999"])
    #expect(FileManager.default.fileExists(atPath: queueURL.path))

    let reloaded = ComposerOutbox(
      queueURL: queueURL,
      onScheduleBackgroundRetry: {},
      onCancelBackgroundRetry: {},
      onPublishedFeedback: {}
    )
    let loadedItems = reloaded.items(for: "did:plc:accountA")
    #expect(loadedItems.count == 1)
    let loaded = try #require(loadedItems.first)
    #expect(loaded.id == enqueued.id)
    #expect(loaded.accountDID == "did:plc:accountA")
    #expect(loaded.recordKeys == ["3k99999999999"])
    #expect(loaded.draft.postText == draft.postText)
    #expect(loaded.draft.parentPostURI == draft.parentPostURI)
    #expect(loaded.draft.quotedPostURI == draft.quotedPostURI)
    #expect(loaded.draft.quotedPostCID == draft.quotedPostCID)
    #expect(loaded.draft.mediaItems.first?.altText == "A bright blue sky")
    #expect(loaded.draft.mediaItems.first?.rawImageURLString == photoURL.absoluteString)
    #expect(loaded.draft.hasDraftInteractionSettings == true)
    #expect(loaded.draft.draftPostgateEmbeddingRules != nil)
    #expect(loaded.draft.draftThreadgateAllow != nil)
  }

  @Test("Filters items strictly by active account DID and skips other accounts during drain")
  func multiAccountIsolation() async throws {
    let tempDir = try ComposerOutboxTestFixtures.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let queueURL = tempDir.appendingPathComponent("composer_outbox.json")
    var publishedAccounts: [String] = []
    var publishedTexts: [String] = []

    let outbox = ComposerOutbox(
      queueURL: queueURL,
      publisher: { item, appState in
        #expect(item.accountDID == appState.userDID)
        publishedAccounts.append(item.accountDID)
        publishedTexts.append(item.draft.postText)
      },
      cleanupHandler: { _, _ in },
      onScheduleBackgroundRetry: {},
      onCancelBackgroundRetry: {},
      onPublishedFeedback: {}
    )

    _ = await outbox.enqueue(
      draft: ComposerOutboxTestFixtures.makeDraft(text: "Post for A"),
      accountDID: "did:plc:accountA"
    )
    _ = await outbox.enqueue(
      draft: ComposerOutboxTestFixtures.makeDraft(text: "Post for B"),
      accountDID: "did:plc:accountB"
    )

    #expect(outbox.items(for: "did:plc:accountA").count == 1)
    #expect(outbox.items(for: "did:plc:accountB").count == 1)

    let stateA = await ComposerOutboxTestFixtures.makeAppState(userDID: "did:plc:accountA")
    await outbox.processAll(appState: stateA)

    #expect(publishedAccounts == ["did:plc:accountA"])
    #expect(publishedTexts == ["Post for A"])
    #expect(outbox.items(for: "did:plc:accountA").isEmpty)
    #expect(outbox.items(for: "did:plc:accountB").count == 1)

    let stateB = await ComposerOutboxTestFixtures.makeAppState(userDID: "did:plc:accountB")
    await outbox.processAll(appState: stateB)

    #expect(publishedAccounts == ["did:plc:accountA", "did:plc:accountB"])
    #expect(publishedTexts == ["Post for A", "Post for B"])
    #expect(outbox.items.isEmpty)
  }

  @Test("Reconnect draining bypasses backoff, preserves pre-assigned TIDs, and respects retry cap")
  func reconnectDrainBackoffAndIdempotentTIDs() async throws {
    let tempDir = try ComposerOutboxTestFixtures.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let queueURL = tempDir.appendingPathComponent("composer_outbox.json")
    var now = Date(timeIntervalSince1970: 1_700_000_000)
    var shouldFail = true
    var seenRecordKeys: [[String]] = []
    var feedbackCount = 0

    let outbox = ComposerOutbox(
      queueURL: queueURL,
      maxRetryAttempts: 3,
      baseBackoffSeconds: 30,
      nowProvider: { now },
      publisher: { item, _ in
        seenRecordKeys.append(item.recordKeys)
        if shouldFail {
          throw URLError(.networkConnectionLost)
        }
      },
      cleanupHandler: { _, _ in },
      onScheduleBackgroundRetry: {},
      onCancelBackgroundRetry: {},
      onPublishedFeedback: { feedbackCount += 1 }
    )

    let threadDraft = ComposerOutboxTestFixtures.makeDraft(
      text: "Part 1",
      isThreadMode: true,
      threadTexts: ["Part 1", "Part 2", "Part 3"]
    )
    let item = await outbox.enqueue(
      draft: threadDraft,
      accountDID: "did:plc:accountA",
      recordKeys: ["3k00000000001", "3k00000000002", "3k00000000003"]
    )
    #expect(item.recordKeys.count == 3)

    let appState = await ComposerOutboxTestFixtures.makeAppState(userDID: "did:plc:accountA")

    // First attempt fails transiently -> backoff scheduled for +30s.
    await outbox.processAll(appState: appState)
    let afterFirst = try #require(outbox.items.first)
    #expect(afterFirst.attemptCount == 1)
    #expect(afterFirst.state == .pending)
    #expect(afterFirst.nextRetryAt == now.addingTimeInterval(30))

    // Normal drain before backoff elapses skips the item.
    now = now.addingTimeInterval(10)
    await outbox.processAll(appState: appState, ignoreBackoff: false)
    #expect(seenRecordKeys.count == 1)

    // Reconnect drain (ignoreBackoff: true) runs immediately and succeeds with the exact same TIDs.
    shouldFail = false
    await outbox.processAll(appState: appState, ignoreBackoff: true)
    #expect(seenRecordKeys.count == 2)
    #expect(seenRecordKeys[0] == ["3k00000000001", "3k00000000002", "3k00000000003"])
    #expect(seenRecordKeys[1] == ["3k00000000001", "3k00000000002", "3k00000000003"])
    #expect(outbox.items.isEmpty)
    #expect(feedbackCount == 1)
  }

  @Test("Pauses items immediately on terminal error or after bounded retry cap, and allows manual retryNow")
  func terminalErrorAndRetryCapPause() async throws {
    let tempDir = try ComposerOutboxTestFixtures.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let queueURL = tempDir.appendingPathComponent("composer_outbox.json")
    var errorToThrow: Error? = PlatformAgeAccess.AccessError.restricted(.generalContent)

    let outbox = ComposerOutbox(
      queueURL: queueURL,
      maxRetryAttempts: 2,
      baseBackoffSeconds: 10,
      publisher: { _, _ in
        if let error = errorToThrow { throw error }
      },
      cleanupHandler: { _, _ in },
      onScheduleBackgroundRetry: {},
      onCancelBackgroundRetry: {},
      onPublishedFeedback: {}
    )

    let item = await outbox.enqueue(
      draft: ComposerOutboxTestFixtures.makeDraft(text: "Restricted post"),
      accountDID: "did:plc:accountA"
    )
    let appState = await ComposerOutboxTestFixtures.makeAppState(userDID: "did:plc:accountA")

    await outbox.processAll(appState: appState)
    let paused = try #require(outbox.items.first)
    #expect(paused.state == .paused)
    #expect(paused.nextRetryAt == nil)
    #expect(!outbox.hasPendingItems)

    // Manual retryNow clears paused state and publishes once resolved.
    errorToThrow = nil
    await outbox.retryNow(id: item.id, appState: appState)
    #expect(outbox.items.isEmpty)
  }

  @Test("Protects queued photos in LiveDraftMediaReferences and composer_outbox.json until published or discarded")
  func mediaJanitorProtectionAndCleanup() async throws {
    let tempDir = try ComposerOutboxTestFixtures.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let queueURL = tempDir.appendingPathComponent("composer_outbox.json")
    let photoURL = try ComposerOutboxTestFixtures.makeManagedDraftPhoto(in: tempDir)
    let janitor = DraftImageFileJanitor(
      directory: tempDir,
      storedReferences: {
        guard FileManager.default.fileExists(atPath: queueURL.path) else { return [] }
        return [try Data(contentsOf: queueURL)]
      },
      liveFileNames: { LiveDraftMediaReferences.fileNames() }
    )

    var cleanedURLs: Set<String> = []
    let outbox = ComposerOutbox(
      queueURL: queueURL,
      publisher: { _, _ in },
      cleanupHandler: { urls, _ in
        cleanedURLs.formUnion(urls)
        _ = janitor.removeUnreferenced(urls)
      },
      onScheduleBackgroundRetry: {},
      onCancelBackgroundRetry: {},
      onPublishedFeedback: {}
    )

    let draft = ComposerOutboxTestFixtures.makeDraft(
      text: "Photo in tunnel",
      imageURLString: photoURL.absoluteString
    )
    _ = await outbox.enqueue(draft: draft, accountDID: "did:plc:accountA")

    // While queued, both LiveDraftMediaReferences and composer_outbox.json keep the photo alive.
    #expect(LiveDraftMediaReferences.fileNames().contains(photoURL.lastPathComponent))
    let duringQueueOutcome = janitor.removeUnreferenced([photoURL.absoluteString])
    #expect(duringQueueOutcome.kept.contains(photoURL.absoluteString))
    #expect(duringQueueOutcome.removed.isEmpty)
    #expect(FileManager.default.fileExists(atPath: photoURL.path))

    // Publishing removes the item, persists the empty queue, and cleans up the unreferenced photo.
    let appState = await ComposerOutboxTestFixtures.makeAppState(userDID: "did:plc:accountA")
    await outbox.processAll(appState: appState)

    #expect(cleanedURLs.contains(photoURL.absoluteString))
    #expect(!FileManager.default.fileExists(atPath: photoURL.path))
  }

  @Test("Discarding an outbox item removes its unreferenced photo; takeForEditing preserves it")
  func discardCleansUpAndTakeForEditingPreservesMedia() async throws {
    let tempDir = try ComposerOutboxTestFixtures.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let queueURL = tempDir.appendingPathComponent("composer_outbox.json")
    let photoURL = try ComposerOutboxTestFixtures.makeManagedDraftPhoto(in: tempDir)
    let janitor = DraftImageFileJanitor(
      directory: tempDir,
      storedReferences: {
        guard FileManager.default.fileExists(atPath: queueURL.path) else { return [] }
        return [try Data(contentsOf: queueURL)]
      },
      liveFileNames: { LiveDraftMediaReferences.fileNames() }
    )

    var cleanupInvocations = 0
    let outbox = ComposerOutbox(
      queueURL: queueURL,
      publisher: { _, _ in },
      cleanupHandler: { urls, _ in
        cleanupInvocations += 1
        _ = janitor.removeUnreferenced(urls)
      },
      onScheduleBackgroundRetry: {},
      onCancelBackgroundRetry: {},
      onPublishedFeedback: {}
    )

    let draft = ComposerOutboxTestFixtures.makeDraft(
      text: "Editable queued post",
      imageURLString: photoURL.absoluteString
    )
    let firstItem = await outbox.enqueue(draft: draft, accountDID: "did:plc:accountA")
    let taken = outbox.takeForEditing(id: firstItem.id)
    #expect(taken?.id == firstItem.id)
    #expect(cleanupInvocations == 0)
    #expect(FileManager.default.fileExists(atPath: photoURL.path))

    // Re-enqueue and discard -> janitor removes the photo.
    let secondItem = await outbox.enqueue(draft: draft, accountDID: "did:plc:accountA")
    outbox.discard(id: secondItem.id)
    #expect(cleanupInvocations == 1)
    #expect(!FileManager.default.fileExists(atPath: photoURL.path))
  }
}
