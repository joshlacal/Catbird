#if os(iOS)
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Post composer retry error classification")
struct PostComposerErrorClassifierTests {
  @Test("Classifies offline, URLError, timeout, rate-limit, and HTTP 5xx as transient")
  func transientErrors() {
    #expect(PostComposerErrorClassifier.classify(URLError(.notConnectedToInternet)) == .transient)
    #expect(PostComposerErrorClassifier.classify(URLError(.networkConnectionLost)) == .transient)
    #expect(PostComposerErrorClassifier.classify(URLError(.timedOut)) == .transient)
    #expect(PostComposerErrorClassifier.classify(URLError(.cannotFindHost)) == .transient)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.timeout) == .transient)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(500)) == .transient)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(503)) == .transient)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(408)) == .transient)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(429)) == .transient)
    #expect(PostComposerErrorClassifier.classify(PostComposerUploadError.badResponse(502)) == .transient)
    #expect(PostComposerErrorClassifier.classify(Petrel.NetworkError.requestFailed) == .transient)
    #expect(PostComposerErrorClassifier.classify(Petrel.NetworkError.serverError(code: 504, message: "timeout")) == .transient)
    #expect(PostComposerErrorClassifier.classify(VideoMultipartError.transferTimedOut) == .transient)
    #expect(PostComposerErrorClassifier.classify(VideoMultipartError.processingTimedOut) == .transient)
    #expect(PostComposerErrorClassifier.classify(VideoMultipartError.startUncertain) == .transient)

    let genericError = NSError(domain: "UnknownTransport", code: -1)
    #expect(PostComposerErrorClassifier.classify(genericError, isOffline: true) == .transient)
  }

  @Test("Classifies auth, validation, age-gate, blob-limit, and Circle rules as terminal")
  func terminalErrors() {
    #expect(PostComposerErrorClassifier.classify(PlatformAgeAccess.AccessError.restricted(.generalContent)) == .terminal)
    #expect(PostComposerErrorClassifier.classify(CircleError.invalidParameter("Unsupported in Circles")) == .terminal)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.clientNotInitialized) == .terminal)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.invalidCredentials) == .terminal)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.invalidSession) == .terminal)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(400)) == .terminal)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(401)) == .terminal)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(403)) == .terminal)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.badResponse(404)) == .terminal)
    #expect(PostComposerErrorClassifier.classify(PostComposerUploadError.badResponse(413)) == .terminal)
    #expect(
      PostComposerErrorClassifier.classify(
        VideoMultipartError.processingFailed(code: "pds_upload_unsupported_blob_size", message: "too big")
      ) == .terminal
    )
    #expect(PostComposerErrorClassifier.classify(VideoUploadError.tooLarge) == .terminal)
    #expect(PostComposerErrorClassifier.classify(VideoUploadError.processingTimeout) == .transient)
    #expect(PostComposerErrorClassifier.classify(NSError(domain: "PostError", code: 0)) == .terminal)
    #expect(PostComposerErrorClassifier.classify(NSError(domain: "ComposerEditingSession", code: 1)) == .terminal)
    #expect(PostComposerErrorClassifier.classify(NSError(domain: "ComposerMedia", code: 1)) == .terminal)
  }

  @Test("Classifies cancellations separately so they neither enqueue nor show errors")
  func cancelledErrors() {
    #expect(PostComposerErrorClassifier.classify(CancellationError()) == .cancelled)
    #expect(PostComposerErrorClassifier.classify(URLError(.cancelled)) == .cancelled)
    #expect(PostComposerErrorClassifier.classify(Catbird.AuthError.cancelled) == .cancelled)
  }
}

@Suite("ComposerOutbox persistence, isolation, draining, and janitor protection")
@MainActor
struct ComposerOutboxTests {
  private func makeTempQueueURL() throws -> (dir: URL, file: URL) {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ComposerOutboxTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (dir, dir.appendingPathComponent("composer_outbox.json"))
  }

  private func sampleDraft(
    text: String = "Hello from subway tunnel #catbird",
    parentURI: String? = "at://did:plc:parent/app.bsky.feed.post/3kparent",
    quotedURI: String? = "at://did:plc:quoted/app.bsky.feed.post/3kquoted",
    quotedCID: String? = "bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku",
    isThread: Bool = false
  ) -> PostComposerDraft {
    let entries: [CodableThreadEntry]
    if isThread {
      var first = ThreadEntry()
      first.text = "\(text) (1/2)"
      first.hashtags = ["catbird"]
      first.outlineTags = ["catbird"]
      first.selectedLanguages = [LanguageCodeContainer(languageCode: "en")]
      first.draftQuotedPostURI = quotedURI
      first.draftQuotedPostCID = quotedCID

      var second = ThreadEntry()
      second.text = "\(text) (2/2)"
      second.selectedLanguages = [LanguageCodeContainer(languageCode: "en")]

      entries = [
        CodableThreadEntry(from: first, parentPost: nil, quotedPost: nil, parentPostURI: parentURI),
        CodableThreadEntry(from: second, parentPost: nil, quotedPost: nil),
      ]
    } else {
      entries = []
    }

    return PostComposerDraft(
      postText: text,
      mediaItems: [],
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [LanguageCodeContainer(languageCode: "en")],
      selectedLabels: [],
      outlineTags: ["catbird"],
      threadEntries: entries,
      isThreadMode: isThread,
      currentThreadIndex: 0,
      parentPostURI: parentURI,
      quotedPostURI: quotedURI,
      quotedPostCID: quotedCID,
      hasDraftInteractionSettings: true
    )
  }

  @Test("Persists full PostComposerDraft snapshots and pre-assigned record keys across reload")
  func persistenceRoundTrip() async throws {
    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    let outbox = ComposerOutbox(queueURL: queueURL)
    let draft = sampleDraft(isThread: true)
    let expectedRecordIDs = ["3loutboxtid0001", "3loutboxtid0002"]

    let enqueued = await outbox.enqueue(
      draft: draft,
      accountDID: "did:plc:alice",
      recordKeys: expectedRecordIDs
    )

    let reloaded = ComposerOutbox(queueURL: queueURL)
    let aliceItems = reloaded.items(for: "did:plc:alice")
    #expect(aliceItems.count == 1)
    let restored = try #require(aliceItems.first)
    #expect(restored.id == enqueued.id)
    #expect(restored.accountDID == "did:plc:alice")
    #expect(restored.recordKeys == expectedRecordIDs)
    #expect(restored.draft == draft)
    #expect(restored.isThread)
    #expect(restored.status == .pending)
  }

  @Test("Filters and skips items belonging to other accounts until that account is active")
  func multiAccountIsolation() async throws {
    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    let outbox = ComposerOutbox(queueURL: queueURL)
    let aliceItem = await outbox.enqueue(
      draft: sampleDraft(text: "Alice post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lalice0000001"]
    )
    let bobItem = await outbox.enqueue(
      draft: sampleDraft(text: "Bob post"),
      accountDID: "did:plc:bob",
      recordKeys: ["3lbob000000001"]
    )

    #expect(outbox.items(for: "did:plc:alice").map(\.id) == [aliceItem.id])
    #expect(outbox.items(for: "did:plc:bob").map(\.id) == [bobItem.id])

    var publishedDIDs: [String] = []
    await outbox.processAll(
      accountDID: "did:plc:bob",
      publish: { item in
        publishedDIDs.append(item.accountDID)
      },
      cleanupMedia: { _ in }
    )

    #expect(publishedDIDs == ["did:plc:bob"])
    #expect(outbox.items(for: "did:plc:bob").isEmpty)
    #expect(outbox.items(for: "did:plc:alice").map(\.id) == [aliceItem.id])
  }

  @Test("NetworkMonitor reconnection triggers draining with pre-assigned record keys and feedback")
  func reconnectDrainingAndIdempotentKeys() async throws {
    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    let monitor = NetworkMonitor(startMonitoring: false)
    monitor.apply(.init(isConnected: false, connectionType: .none))
    #expect(!monitor.isConnected)
    #expect(monitor.restorationGeneration == 0)

    var feedbackCount = 0
    let outbox = ComposerOutbox(
      queueURL: queueURL,
      isConnectedProvider: { monitor.isConnected },
      feedbackHandler: { feedbackCount += 1 }
    )
    let expectedTID = "3lidempotent01"
    let enqueued = await outbox.enqueue(
      draft: sampleDraft(text: "Queued offline"),
      accountDID: "did:plc:alice",
      recordKeys: [expectedTID]
    )

    var receivedKeys: [[String]] = []
    // Reconnect network -> restorationGeneration advances -> drain runs.
    monitor.apply(.init(isConnected: true, connectionType: .wifi))
    #expect(monitor.restorationGeneration == 1)

    if monitor.isConnected && monitor.restorationGeneration > 0 {
      await outbox.processAll(
        accountDID: "did:plc:alice",
        publish: { item in
          receivedKeys.append(item.recordKeys)
        },
        cleanupMedia: { _ in }
      )
    }

    #expect(receivedKeys == [[expectedTID]])
    #expect(outbox.items(for: "did:plc:alice").isEmpty)
    #expect(!outbox.hasPendingItems)
    #expect(feedbackCount == 1)
    #expect(enqueued.recordKeys == [expectedTID])
  }

  @Test("Transient failures schedule exponential backoff and pause after retry cap; terminal failures pause immediately")
  func backoffRetryCapAndTerminalPause() async throws {
    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    var clock = Date(timeIntervalSince1970: 1_700_000_000)
    let outbox = ComposerOutbox(
      queueURL: queueURL,
      now: { clock },
      isConnectedProvider: { true },
      feedbackHandler: {}
    )

    let transientItem = await outbox.enqueue(
      draft: sampleDraft(text: "Flaky post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lflaky0000001"]
    )

    for attempt in 1...ComposerOutbox.maxRetryAttempts {
      await outbox.processAll(
        accountDID: "did:plc:alice",
        publish: { _ in throw URLError(.timedOut) },
        cleanupMedia: { _ in }
      )
      let current = try #require(outbox.items.first(where: { $0.id == transientItem.id }))
      #expect(current.attemptCount == attempt)
      if attempt < ComposerOutbox.maxRetryAttempts {
        #expect(current.status == .pending)
        let expectedDelay = ComposerOutbox.backoffDelay(forAttempt: attempt)
        #expect(current.nextRetryAt == clock.addingTimeInterval(expectedDelay))
        // Advance clock past backoff window for next attempt.
        clock = clock.addingTimeInterval(expectedDelay + 1)
      } else {
        #expect(current.status == .paused)
        #expect(current.nextRetryAt == nil)
      }
    }

    let terminalItem = await outbox.enqueue(
      draft: sampleDraft(text: "Blocked post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lblocked00001"]
    )
    await outbox.processAll(
      accountDID: "did:plc:alice",
      targetItemID: terminalItem.id,
      publish: { _ in throw PlatformAgeAccess.AccessError.restricted(.generalContent) },
      cleanupMedia: { _ in }
    )
    let paused = try #require(outbox.items.first(where: { $0.id == terminalItem.id }))
    #expect(paused.status == .paused)
    #expect(paused.attemptCount == 0)
    #expect(paused.lastErrorMessage != nil)
  }

  @Test("DraftImageFileJanitor keeps photos referenced by pending outbox items and cleans them up after publish or discard")
  func mediaJanitorProtectionAndCleanup() async throws {
    let sandbox = try DraftPhotoSandbox()
    defer { sandbox.remove() }

    let publishedPhoto = try sandbox.managedFile()
    let discardedPhoto = try sandbox.managedFile()
    let outbox = ComposerOutbox(
      queueURL: sandbox.outboxQueue,
      isConnectedProvider: { true },
      feedbackHandler: {}
    )

    let itemToPublish = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: publishedPhoto),
      accountDID: "did:plc:alice",
      recordKeys: ["3lphoto0000001"]
    )
    let itemToDiscard = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: discardedPhoto),
      accountDID: "did:plc:alice",
      recordKeys: ["3lphoto0000002"]
    )

    // Both photos are protected in memory (LiveDraftMediaReferences) and on disk (composer_outbox.json).
    #expect(outbox.heldDraftMediaURLStrings.contains(publishedPhoto.absoluteString))
    #expect(outbox.heldDraftMediaURLStrings.contains(discardedPhoto.absoluteString))
    let protectedOutcome = await sandbox.janitor().removeUnreferenced([
      publishedPhoto.absoluteString,
      discardedPhoto.absoluteString,
    ])
    #expect(protectedOutcome.removed.isEmpty)
    #expect(DraftPhotoSandbox.exists(publishedPhoto))
    #expect(DraftPhotoSandbox.exists(discardedPhoto))

    // Publishing itemToPublish removes it from composer_outbox.json and cleans up its photo.
    var publishedCleanupURLs: Set<String> = []
    await outbox.processAll(
      accountDID: "did:plc:alice",
      targetItemID: itemToPublish.id,
      publish: { _ in },
      cleanupMedia: { urls in
        publishedCleanupURLs.formUnion(urls)
      }
    )
    _ = await sandbox.janitor().removeUnreferenced(publishedCleanupURLs)
    #expect(!DraftPhotoSandbox.exists(publishedPhoto))
    #expect(DraftPhotoSandbox.exists(discardedPhoto))

    // Discarding itemToDiscard removes it and cleans up its photo.
    var discardedCleanupURLs: Set<String> = []
    outbox.discard(id: itemToDiscard.id) { urls in
      discardedCleanupURLs.formUnion(urls)
    }
    _ = await sandbox.janitor().removeUnreferenced(discardedCleanupURLs)
    #expect(!DraftPhotoSandbox.exists(discardedPhoto))
    #expect(outbox.items.isEmpty)
  }

  @Test("Persists composer_outbox.json in Application Support with backup exclusion, 0o600 permissions, and protection")
  func storageProtectionAndLocation() async throws {
    let defaultURL = ComposerOutbox.queueFileURL
    #expect(defaultURL.lastPathComponent == "composer_outbox.json")
    #expect(defaultURL.deletingLastPathComponent().lastPathComponent == "Catbird")
    #expect(defaultURL.path.contains("Application Support"))

    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    let outbox = ComposerOutbox(queueURL: queueURL)
    _ = await outbox.enqueue(
      draft: sampleDraft(text: "Private queued post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lprotected001"]
    )

    #expect(FileManager.default.fileExists(atPath: queueURL.path))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(queueURL))
    let attributes = try FileManager.default.attributesOfItem(atPath: queueURL.path)
    let permissions = try #require(attributes[.posixPermissions] as? Int)
    #expect((permissions & 0o777) == 0o600)
    #if os(iOS)
      #expect(attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication)
    #endif
  }

  @Test("Migrates legacy Documents outbox file to protected storage and deletes the legacy file")
  func legacyMigrationDeletesOldFileAndProtectsNewFile() async throws {
    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    let legacyURL = dir.appendingPathComponent("legacy_composer_outbox.json")
    let legacyItem = ComposerOutboxItem(
      accountDID: "did:plc:alice",
      draft: sampleDraft(text: "Legacy queued post"),
      recordKeys: ["3llegacy000001"],
      status: .sending
    )
    let encoded = try JSONEncoder().encode([legacyItem])
    try encoded.write(to: legacyURL, options: .atomic)

    let migrated = ComposerOutbox(queueURL: queueURL, legacyQueueURL: legacyURL)

    #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
    #expect(FileManager.default.fileExists(atPath: queueURL.path))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(queueURL))
    let attributes = try FileManager.default.attributesOfItem(atPath: queueURL.path)
    let permissions = try #require(attributes[.posixPermissions] as? Int)
    #expect((permissions & 0o777) == 0o600)
    let restored = try #require(migrated.items(for: "did:plc:alice").first)
    #expect(restored.id == legacyItem.id)
    #expect(restored.status == .pending)
  }

  @Test("removeAll(accountDID:) purges only the target account, removes empty queue file, and reports removed media")
  func removeAllIsAccountScoped() async throws {
    let sandbox = try DraftPhotoSandbox()
    defer { sandbox.remove() }

    let alicePhoto = try sandbox.managedFile()
    let bobPhoto = try sandbox.managedFile()
    let outbox = ComposerOutbox(queueURL: sandbox.outboxQueue)

    _ = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: alicePhoto),
      accountDID: "did:plc:alice",
      recordKeys: ["3lalice0000001"]
    )
    _ = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: bobPhoto),
      accountDID: "did:plc:bob",
      recordKeys: ["3lbob000000001"]
    )

    var cleanedForAlice: Set<String> = []
    let removedAliceMedia = outbox.removeAll(accountDID: "did:plc:alice") { urls in
      cleanedForAlice = urls
      #expect(!outbox.hasPendingItems(for: "did:plc:alice"))
    }
    _ = await sandbox.janitor().removeUnreferenced(cleanedForAlice)

    #expect(removedAliceMedia == [alicePhoto.absoluteString])
    #expect(cleanedForAlice == [alicePhoto.absoluteString])
    #expect(!DraftPhotoSandbox.exists(alicePhoto))
    #expect(DraftPhotoSandbox.exists(bobPhoto))
    #expect(outbox.items(for: "did:plc:bob").count == 1)
    #expect(FileManager.default.fileExists(atPath: sandbox.outboxQueue.path))

    // Removing the last remaining account deletes composer_outbox.json from disk.
    var cleanedForBob: Set<String> = []
    outbox.removeAll(accountDID: "did:plc:bob") { urls in
      cleanedForBob = urls
    }
    _ = await sandbox.janitor().removeUnreferenced(cleanedForBob)
    #expect(outbox.items.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: sandbox.outboxQueue.path))
    #expect(!DraftPhotoSandbox.exists(bobPhoto))
  }

  @Test("BGTaskSchedulerManager schedules only when the active authenticated account has retryable outbox items")
  func bgTaskSchedulingIsScopedToActiveAccount() async throws {
    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    let outbox = ComposerOutbox(queueURL: queueURL)
    _ = await outbox.enqueue(
      draft: sampleDraft(text: "Alice retryable post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lalice0000001"]
    )

    // No active account -> must cancel, never submit.
    var submitCount = 0
    var cancelCount = 0
    let scheduledWhenSignedOut = BGTaskSchedulerManager.schedule(
      activeAccountDID: nil,
      outbox: outbox,
      submitRequest: { submitCount += 1 },
      cancelRequest: { cancelCount += 1 }
    )
    #expect(!scheduledWhenSignedOut)
    #expect(submitCount == 0)
    #expect(cancelCount == 1)

    // Active account is Bob (no items), only inactive Alice has retryable items -> must cancel.
    let scheduledForInactiveOwner = BGTaskSchedulerManager.schedule(
      activeAccountDID: "did:plc:bob",
      outbox: outbox,
      submitRequest: { submitCount += 1 },
      cancelRequest: { cancelCount += 1 }
    )
    #expect(!scheduledForInactiveOwner)
    #expect(submitCount == 0)
    #expect(cancelCount == 2)

    // Active account is Alice with a retryable item -> must submit.
    let scheduledForActiveOwner = BGTaskSchedulerManager.schedule(
      activeAccountDID: "did:plc:alice",
      outbox: outbox,
      submitRequest: { submitCount += 1 },
      cancelRequest: { cancelCount += 1 }
    )
    #expect(scheduledForActiveOwner)
    #expect(submitCount == 1)
    #expect(cancelCount == 2)

    // After Alice's outbox is purged, scheduling for Alice must cancel.
    outbox.removeAll(accountDID: "did:plc:alice")
    let scheduledAfterPurge = BGTaskSchedulerManager.schedule(
      activeAccountDID: "did:plc:alice",
      outbox: outbox,
      submitRequest: { submitCount += 1 },
      cancelRequest: { cancelCount += 1 }
    )
    #expect(!scheduledAfterPurge)
    #expect(submitCount == 1)
    #expect(cancelCount == 3)
  }
}
#endif
