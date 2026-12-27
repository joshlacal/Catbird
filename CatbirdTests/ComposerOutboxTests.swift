#if os(iOS)
import Foundation
import Petrel
  import SwiftData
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

    @Test("A write failure does not leave an in-memory post eligible for automatic retry")
    func failedEnqueueRollsBack() async throws {
      let (dir, file) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      // A file in the directory path makes the write fail even on a writable simulator.
      try Data().write(to: file)
      let outbox = ComposerOutbox(queueURL: file.appendingPathComponent("queue.json"))
      let account = "did:plc:alice"
      let item = await outbox.enqueue(draft: sampleDraft(), accountDID: account, recordKeys: ["one"])
      #expect(item == nil)
      #expect(!outbox.hasPendingItems)
      #expect(!outbox.hasRetryableItems(for: account))
    }

    @Test("The public outbox refuses local polls and Circle drafts")
    func localAndPrivateDraftsCannotBeQueued() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      let outbox = ComposerOutbox(queueURL: queueURL)
      let account = "did:plc:alice"
      var poll = sampleDraft()
      poll.poll = CatbirdPollDraft()
      var circle = sampleDraft()
      let destination = """
        {"accountDID":"did:plc:alice","spaceURI":"at:space/did:plc:alice/blue.catbird.circle/example",
         "circleID":"example","name":"Friends","ownerDID":"did:plc:alice"}
        """
      circle.circleDestination = try JSONDecoder().decode(CircleDraftDestination.self, from: Data(destination.utf8))
      let localItem = await outbox.enqueuePrepared(draft: poll, accountDID: account, recordKeys: ["one"])
      let privateItem = await outbox.enqueuePrepared(draft: circle, accountDID: account, recordKeys: ["two"])
      #expect(localItem == nil)
      #expect(privateItem == nil)
      #expect(!outbox.hasPendingItems)
      #expect(!FileManager.default.fileExists(atPath: queueURL.path))
    }

    @Test("Persists full PostComposerDraft snapshots and pre-assigned record keys across reload")
  func persistenceRoundTrip() async throws {
    let (dir, queueURL) = try makeTempQueueURL()
    defer { try? FileManager.default.removeItem(at: dir) }

    let outbox = ComposerOutbox(queueURL: queueURL)
    let draft = sampleDraft(isThread: true)
    let expectedRecordIDs = ["3loutboxtid0001", "3loutboxtid0002"]

      let enqueuedResult = await outbox.enqueue(
      draft: draft,
      accountDID: "did:plc:alice",
      recordKeys: expectedRecordIDs
    )
      let enqueued = try #require(enqueuedResult)

    let reloaded = ComposerOutbox(queueURL: queueURL)
      await reloaded.ensureLoaded()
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
      let aliceItemResult = await outbox.enqueue(
      draft: sampleDraft(text: "Alice post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lalice0000001"]
    )
      let aliceItem = try #require(aliceItemResult)
      let bobItemResult = await outbox.enqueue(
      draft: sampleDraft(text: "Bob post"),
      accountDID: "did:plc:bob",
      recordKeys: ["3lbob000000001"]
    )
      let bobItem = try #require(bobItemResult)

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
      let enqueuedResult = await outbox.enqueue(
      draft: sampleDraft(text: "Queued offline"),
      accountDID: "did:plc:alice",
      recordKeys: [expectedTID]
    )
      let enqueued = try #require(enqueuedResult)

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

      let transientItemResult = await outbox.enqueue(
      draft: sampleDraft(text: "Flaky post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lflaky0000001"]
    )
      let transientItem = try #require(transientItemResult)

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

      let terminalItemResult = await outbox.enqueue(
      draft: sampleDraft(text: "Blocked post"),
      accountDID: "did:plc:alice",
      recordKeys: ["3lblocked00001"]
    )
      let terminalItem = try #require(terminalItemResult)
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

      let itemToPublishResult = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: publishedPhoto),
      accountDID: "did:plc:alice",
      recordKeys: ["3lphoto0000001"]
    )
      let itemToPublish = try #require(itemToPublishResult)
      let itemToDiscardResult = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: discardedPhoto),
      accountDID: "did:plc:alice",
      recordKeys: ["3lphoto0000002"]
    )
      let itemToDiscard = try #require(itemToDiscardResult)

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
      await outbox.discard(id: itemToDiscard.id) { urls in
        discardedCleanupURLs.formUnion(urls)
      }
    _ = await sandbox.janitor().removeUnreferenced(discardedCleanupURLs)
    #expect(!DraftPhotoSandbox.exists(discardedPhoto))
    #expect(outbox.items.isEmpty)
  }

  @Test("DraftsListView shows Outbox instead of emptyState when pending outbox items exist")
  func draftsEmptyStateVisibilityAccountsForOutbox() {
    #expect(
      DraftsListView.shouldShowEmptyState(
        savedDraftsCount: 0,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      !DraftsListView.shouldShowEmptyState(
        savedDraftsCount: 0,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: true
      )
    )
    #expect(
      !DraftsListView.shouldShowEmptyState(
        savedDraftsCount: 1,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      !DraftsListView.shouldShowEmptyState(
        savedDraftsCount: 0,
        hasMinimizedDraft: true,
        hasPendingOutboxItems: false
      )
    )
  }

  @Test("Banner mode and Drafts Retry All threshold switch at two queued items")
  func bannerModeAndRetryAllThreshold() {
    #expect(ComposerOutboxBannerMode.mode(for: 0) == .hidden)
    #expect(ComposerOutboxBannerMode.mode(for: 1) == .singleItem)
    #expect(ComposerOutboxBannerMode.mode(for: 2) == .multiItem)
    #expect(ComposerOutboxBannerMode.mode(for: 5) == .multiItem)

    #expect(!OutboxItemPresentation.showsRetryAll(for: 0))
    #expect(!OutboxItemPresentation.showsRetryAll(for: 1))
    #expect(OutboxItemPresentation.showsRetryAll(for: 2))
    #expect(OutboxItemPresentation.showsRetryAll(for: 3))
  }

  @Test("OutboxItemPresentation maps status badges, paused errors, and sending control disabling")
  func outboxItemPresentationStates() {
    let draft = sampleDraft(text: "Offline note", isThread: true)

    let pendingItem = ComposerOutboxItem(
      accountDID: "did:plc:alice",
      draft: draft,
      recordKeys: ["3lpending00001", "3lpending00002"],
      status: .pending,
      lastErrorMessage: "Transient timeout"
    )
    let pendingPresentation = OutboxItemPresentation(item: pendingItem)
    #expect(pendingPresentation.statusTitle == "Waiting to send")
    #expect(pendingPresentation.statusTone == .info)
    #expect(!pendingPresentation.areControlsDisabled)
    #expect(pendingPresentation.pausedErrorMessage == nil)

    let sendingItem = ComposerOutboxItem(
      accountDID: "did:plc:alice",
      draft: draft,
      recordKeys: ["3lsending00001", "3lsending00002"],
      status: .sending
    )
    let sendingPresentation = OutboxItemPresentation(item: sendingItem)
    #expect(sendingPresentation.statusTitle == "Sending…")
    #expect(sendingPresentation.statusTone == .accent)
    #expect(sendingPresentation.areControlsDisabled)
    #expect(sendingPresentation.pausedErrorMessage == nil)

    let pausedItem = ComposerOutboxItem(
      accountDID: "did:plc:alice",
      draft: draft,
      recordKeys: ["3lpaused000001", "3lpaused000002"],
      status: .paused,
      lastErrorMessage: "Upload failed. Check your connection and try again."
    )
    let pausedPresentation = OutboxItemPresentation(item: pausedItem)
    #expect(pausedPresentation.statusTitle == "Paused")
    #expect(pausedPresentation.statusTone == .warning)
    #expect(!pausedPresentation.areControlsDisabled)
    #expect(pausedPresentation.pausedErrorMessage == "Upload failed. Check your connection and try again.")
  }

  @Test("Confirmed discard copy explains removal of queued post and attached media")
  func confirmedDiscardCopyExplainsMediaRemoval() throws {
    let sandbox = try DraftPhotoSandbox()
    defer { sandbox.remove() }

    let textOnly = ComposerOutboxItem(
      accountDID: "did:plc:alice",
      draft: sampleDraft(text: "Text only"),
      recordKeys: ["3ltext00000001"]
    )
    #expect(ComposerOutboxDiscardCopy.title == "Discard Queued Post?")
    #expect(ComposerOutboxDiscardCopy.confirmButtonTitle == "Discard Post")
    #expect(ComposerOutboxDiscardCopy.message(for: textOnly).contains("attached media"))

    let photo1 = try sandbox.managedFile()
    let onePhoto = ComposerOutboxItem(
      accountDID: "did:plc:alice",
      draft: DraftPhotoSandbox.draft(naming: photo1),
      recordKeys: ["3lphoto1000001"]
    )
    #expect(ComposerOutboxDiscardCopy.message(for: onePhoto).contains("attached photo"))

    let photo2 = try sandbox.managedFile()
    let twoPhotoDraft = PostComposerDraft(
      postText: "Ferry sunset",
      mediaItems: [
        DraftPhotoSandbox.draft(naming: photo1).mediaItems[0],
        DraftPhotoSandbox.draft(naming: photo2).mediaItems[0]
      ],
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [],
      selectedLabels: [],
      outlineTags: [],
      threadEntries: [],
      isThreadMode: false,
      currentThreadIndex: 0,
      parentPostURI: nil,
      quotedPostURI: nil
    )
    let twoPhotos = ComposerOutboxItem(
      accountDID: "did:plc:alice",
      draft: twoPhotoDraft,
      recordKeys: ["3lphoto2000001"]
    )
    #expect(ComposerOutboxDiscardCopy.message(for: twoPhotos).contains("2 attached photos"))
  }

  @Test("Per-item retry, edit, and confirmed discard operate on item 2 without altering items 1 or 3")
  func perItemIsolationAcrossThreeQueuedPosts() async throws {
    let sandbox = try DraftPhotoSandbox()
    defer { sandbox.remove() }

    let photo1 = try sandbox.managedFile()
    let photo2 = try sandbox.managedFile()
    let photo3 = try sandbox.managedFile()

    let outbox = ComposerOutbox(
      queueURL: sandbox.outboxQueue,
      isConnectedProvider: { true },
      feedbackHandler: {}
    )

      let item1Result = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: photo1),
      accountDID: "did:plc:alice",
      recordKeys: ["3litem10000001"]
    )
      let item1 = try #require(item1Result)
      let item2Result = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: photo2),
      accountDID: "did:plc:alice",
      recordKeys: ["3litem20000001"]
    )
      let item2 = try #require(item2Result)
      let item3Result = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: photo3),
      accountDID: "did:plc:alice",
      recordKeys: ["3litem30000001"]
    )
      let item3 = try #require(item3Result)

    #expect(outbox.items(for: "did:plc:alice").map(\.id) == [item1.id, item2.id, item3.id])

    // Retrying only item 2 targets item 2 and leaves items 1 and 3 queued untouched.
    var publishedIDs: [UUID] = []
    await outbox.processAll(
      accountDID: "did:plc:alice",
      targetItemID: item2.id,
      forceRetry: true,
      publish: { item in
        publishedIDs.append(item.id)
        throw PlatformAgeAccess.AccessError.restricted(.generalContent)
      },
      cleanupMedia: { _ in }
    )
    #expect(publishedIDs == [item2.id])
    let afterRetry = outbox.items(for: "did:plc:alice")
    #expect(afterRetry.map(\.id) == [item1.id, item2.id, item3.id])
    #expect(afterRetry[0].status == .pending)
    #expect(afterRetry[1].status == .paused)
    #expect(afterRetry[2].status == .pending)

    // Taking item 2 for editing removes only item 2 and preserves its photo on disk.
      let taken = await outbox.takeForEditing(id: item2.id)
    #expect(taken?.id == item2.id)
    #expect(outbox.items(for: "did:plc:alice").map(\.id) == [item1.id, item3.id])
    #expect(DraftPhotoSandbox.exists(photo2))

    // Re-enqueue a replacement item 2 to verify confirmed discard removes only that item and its photo.
      let replacementItem2Result = await outbox.enqueue(
      draft: DraftPhotoSandbox.draft(naming: photo2),
      accountDID: "did:plc:alice",
      recordKeys: ["3litem20000002"]
    )
      let replacementItem2 = try #require(replacementItem2Result)
    #expect(outbox.items(for: "did:plc:alice").map(\.id) == [item1.id, item3.id, replacementItem2.id])

    // Confirmed discard removes replacementItem2 and cleans up photo2 while keeping items 1 and 3 intact.
    var discardedURLs: Set<String> = []
      await outbox.discard(id: replacementItem2.id) { urls in
        discardedURLs = urls
      }
    _ = await sandbox.janitor().removeUnreferenced(discardedURLs)
    #expect(outbox.items(for: "did:plc:alice").map(\.id) == [item1.id, item3.id])
    #expect(!DraftPhotoSandbox.exists(photo2))
    #expect(DraftPhotoSandbox.exists(photo1))
    #expect(DraftPhotoSandbox.exists(photo3))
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
        #if targetEnvironment(simulator)
          // A simulator may have no protection class. If one is reported, check it.
          guard attributes[.protectionKey] != nil else { return }
        #endif
        let protection = try #require(attributes[.protectionKey] as? FileProtectionType)
        #expect(protection == .completeUntilFirstUserAuthentication)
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
      await migrated.ensureLoaded()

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
      await outbox.flushPersistence()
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
      await outbox.flushPersistence()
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

    @Test("init() does not block @MainActor with synchronous disk reads and hydrates via ensureLoaded()")
    func initDoesNotLoadSynchronouslyAndHydratesAsynchronously() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      let diskItem = ComposerOutboxItem(
        accountDID: "did:plc:alice",
        draft: sampleDraft(text: "Persisted before launch"),
        recordKeys: ["3lprelaunch001"]
      )
      try JSONEncoder().encode([diskItem]).write(to: queueURL, options: .atomic)

      let outbox = ComposerOutbox(queueURL: queueURL)
      #expect(outbox.items.isEmpty)

      await outbox.ensureLoaded()
      #expect(outbox.items.map(\.id) == [diskItem.id])
    }

    @Test("Pre-hydration enqueuePrepared merges cleanly with loaded disk items and persists both")
    func preHydrationEnqueueMergesWithDiskItems() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      let diskItem = ComposerOutboxItem(
        accountDID: "did:plc:alice",
        draft: sampleDraft(text: "Existing disk post"),
        recordKeys: ["3ldisk00000001"]
      )
      try JSONEncoder().encode([diskItem]).write(to: queueURL, options: .atomic)

      let outbox = ComposerOutbox(queueURL: queueURL)
      let newItem = try #require(
        await outbox.enqueuePrepared(
          draft: sampleDraft(text: "Enqueued before hydration"),
          accountDID: "did:plc:alice",
          recordKeys: ["3lnew000000001"]
        )
      )
      #expect(outbox.items.map(\.id) == [diskItem.id, newItem.id])

      let reloaded = ComposerOutbox(queueURL: queueURL)
      await reloaded.ensureLoaded()
      #expect(reloaded.items.map(\.id) == [diskItem.id, newItem.id])
    }

    @Test("Pre-hydration removeAll purges departing account items from disk without dropping other accounts")
    func preHydrationRemoveAllPurgesOnlyTargetAccount() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      let aliceItem = ComposerOutboxItem(
        accountDID: "did:plc:alice",
        draft: sampleDraft(text: "Alice disk post"),
        recordKeys: ["3lalicedisk001"]
      )
      let bobItem = ComposerOutboxItem(
        accountDID: "did:plc:bob",
        draft: sampleDraft(text: "Bob disk post"),
        recordKeys: ["3lbobdisk00001"]
      )
      try JSONEncoder().encode([aliceItem, bobItem]).write(to: queueURL, options: .atomic)

      let outbox = ComposerOutbox(queueURL: queueURL)
      _ = outbox.removeAll(accountDID: "did:plc:alice")

      let flushed = await outbox.flushPersistence()
      #expect(flushed)
      #expect(outbox.items.map(\.id) == [bobItem.id])

      let reloaded = ComposerOutbox(queueURL: queueURL)
      await reloaded.ensureLoaded()
      #expect(reloaded.items.map(\.id) == [bobItem.id])
    }

    @Test("ComposerOutboxStore ignores stale revisions so older snapshots never overwrite newer writes")
    func storeRejectsStaleRevisions() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      let store = ComposerOutboxStore(queueURL: queueURL)
      let olderItem = ComposerOutboxItem(
        accountDID: "did:plc:alice",
        draft: sampleDraft(text: "Older snapshot"),
        recordKeys: ["3lolder0000001"]
      )
      let newerItem = ComposerOutboxItem(
        accountDID: "did:plc:alice",
        draft: sampleDraft(text: "Newer snapshot"),
        recordKeys: ["3lnewer0000001"]
      )

      let savedNewer = await store.save([newerItem], revision: 2)
      #expect(savedNewer)

      let skippedOlder = await store.save([olderItem], revision: 1)
      #expect(skippedOlder)

      let loaded = await store.load()
      #expect(loaded.map(\.id) == [newerItem.id])
    }

    @Test("enqueuePrepared rolls back and returns nil when store persistence fails")
    func failedEnqueuePreparedRollsBack() async throws {
      let (dir, blockerFile) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      try Data().write(to: blockerFile)

      let outbox = ComposerOutbox(queueURL: blockerFile.appendingPathComponent("queue.json"))
      let account = "did:plc:alice"
      let item = await outbox.enqueuePrepared(
        draft: sampleDraft(text: "Should roll back on write failure"),
        accountDID: account,
        recordKeys: ["3lfailprepared1"]
      )
      #expect(item == nil)
      #expect(!outbox.hasPendingItems)
      #expect(!outbox.hasRetryableItems(for: account))
      #expect(!outbox.hasUnpersistedChanges)
    }

    @Test("Failed persistence does not advance persistedRevision and retries on subsequent flush")
    func failedPersistenceRetriesOnSubsequentFlush() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      let firstItem = ComposerOutboxItem(
        accountDID: "did:plc:alice",
        draft: sampleDraft(text: "First post"),
        recordKeys: ["3lretryfirst001"]
      )
      let secondItem = ComposerOutboxItem(
        accountDID: "did:plc:alice",
        draft: sampleDraft(text: "Second post"),
        recordKeys: ["3lretrysecond01"]
      )
      try JSONEncoder().encode([firstItem, secondItem]).write(to: queueURL, options: .atomic)

      let outbox = ComposerOutbox(queueURL: queueURL)
      await outbox.ensureLoaded()
      #expect(outbox.items.map(\.id) == [firstItem.id, secondItem.id])

      // Replace queue file with a directory so atomic writes fail deterministically.
      try FileManager.default.removeItem(at: queueURL)
      try FileManager.default.createDirectory(at: queueURL, withIntermediateDirectories: true)

      let discarded = await outbox.discard(id: firstItem.id, cleanupMedia: { _ in })
      #expect(!discarded)
      let firstFlush = await outbox.flushPersistence()
      #expect(!firstFlush)
      #expect(outbox.hasUnpersistedChanges)

      var sentDuringFailure = false
      await outbox.processAll(
        accountDID: secondItem.accountDID,
        publish: { _ in sentDuringFailure = true },
        cleanupMedia: { _ in }
      )
      #expect(!sentDuringFailure)
      #expect(outbox.items.map(\.id) == [firstItem.id, secondItem.id])

      // Remove the blocking directory and verify a subsequent flush keeps the rejected discard rolled back.
      try FileManager.default.removeItem(at: queueURL)
      let retryFlush = await outbox.flushPersistence()
      #expect(retryFlush)
      #expect(!outbox.hasUnpersistedChanges)

      let reloaded = ComposerOutbox(queueURL: queueURL)
      await reloaded.ensureLoaded()
      #expect(reloaded.items.map(\.id) == [firstItem.id, secondItem.id])
    }

    @Test("processAll ignores cancellation and emits lastPauseEvent on terminal failure without AppState")
    func processAllEmitsPauseEventOnTerminalFailure() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      let outbox = ComposerOutbox(
        queueURL: queueURL,
        isConnectedProvider: { true },
        feedbackHandler: {}
      )

      let terminalItem = try #require(
        await outbox.enqueue(
          draft: sampleDraft(text: "Terminal failure post"),
          accountDID: "did:plc:alice",
          recordKeys: ["3lterm0000001"]
        )
      )

      #expect(outbox.lastPauseEvent == nil)

      // Cancellation must NOT emit a pause event.
      await outbox.processAll(
        accountDID: "did:plc:alice",
        targetItemID: terminalItem.id,
        publish: { _ in throw CancellationError() },
        cleanupMedia: { _ in }
      )
      #expect(outbox.lastPauseEvent == nil)

      // Terminal error immediately pauses and emits a pause event.
      await outbox.processAll(
        accountDID: "did:plc:alice",
        targetItemID: terminalItem.id,
        publish: { _ in throw Catbird.AuthError.badResponse(400) },
        cleanupMedia: { _ in }
      )
      let firstEvent = try #require(outbox.lastPauseEvent)
      #expect(firstEvent.itemID == terminalItem.id)
      #expect(firstEvent.accountDID == "did:plc:alice")
      #expect(!firstEvent.isThread)
      #expect(firstEvent.errorMessage != nil)

      // Network restoration retries pending sends immediately, but a paused post
      // must remain under the user's control even when another item is eligible.
      let pending = await outbox.enqueue(
        draft: sampleDraft(text: "Ready after reconnect"),
        accountDID: terminalItem.accountDID,
        recordKeys: ["3lready000001"]
      )
      let pendingItem = try #require(pending)
      var sent: [UUID] = []
      await outbox.processAll(
        accountDID: terminalItem.accountDID, forceRetry: true,
        publish: { sent.append($0.id) }, cleanupMedia: { _ in }
      )
      #expect(sent == [pendingItem.id])
      #expect(outbox.items.map(\.id) == [terminalItem.id])
      #expect(outbox.items.first?.status == .paused)
      await outbox.flushPersistence()
    }

    @Test("processAll emits lastPauseEvent only after transient retry exhaustion without AppState")
    func processAllEmitsPauseEventOnTransientRetryExhaustion() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      var fakeNow = Date(timeIntervalSince1970: 1_750_000_000)
      let outbox = ComposerOutbox(
        queueURL: queueURL,
        now: { fakeNow },
        isConnectedProvider: { true },
        feedbackHandler: {}
      )

      let transientItem = try #require(
        await outbox.enqueue(
          draft: sampleDraft(text: "Transient failure thread", isThread: true),
          accountDID: "did:plc:alice",
          recordKeys: ["3ltran0000001", "3ltran0000002"]
        )
      )

      // Transient failures below maxRetryAttempts must NOT emit a pause event.
      for attempt in 1..<ComposerOutbox.maxRetryAttempts {
        await outbox.processAll(
          accountDID: "did:plc:alice",
          targetItemID: transientItem.id,
          forceRetry: true,
          publish: { _ in throw URLError(.timedOut) },
          cleanupMedia: { _ in }
        )
        #expect(outbox.lastPauseEvent == nil, "Attempt \(attempt) should not emit a pause event")
        fakeNow = fakeNow.addingTimeInterval(ComposerOutbox.maxBackoffSeconds + 1)
      }

      // Final transient attempt pauses the thread and emits a pause event.
      await outbox.processAll(
        accountDID: "did:plc:alice",
        targetItemID: transientItem.id,
        forceRetry: true,
        publish: { _ in throw URLError(.timedOut) },
        cleanupMedia: { _ in }
      )
      let secondEvent = try #require(outbox.lastPauseEvent)
      #expect(secondEvent.itemID == transientItem.id)
      #expect(secondEvent.accountDID == "did:plc:alice")
      #expect(secondEvent.isThread)
    }

    @Test("Account-scoped pendingItemCount and pausedItemCount isolate accounts strictly")
    func accountScopedPendingAndPausedCounts() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }

      let outbox = ComposerOutbox(
        queueURL: queueURL,
        isConnectedProvider: { true },
        feedbackHandler: {}
      )

      let alicePaused = try #require(
        await outbox.enqueue(
          draft: sampleDraft(text: "Alice paused"),
          accountDID: "did:plc:alice",
          recordKeys: ["3lalice0000001"]
        )
      )
      _ = await outbox.enqueue(
        draft: sampleDraft(text: "Alice pending"),
        accountDID: "did:plc:alice",
        recordKeys: ["3lalice0000002"]
      )
      _ = await outbox.enqueue(
        draft: sampleDraft(text: "Bob pending"),
        accountDID: "did:plc:bob",
        recordKeys: ["3lbob00000001"]
      )

      await outbox.processAll(
        accountDID: "did:plc:alice",
        targetItemID: alicePaused.id,
        publish: { _ in throw Catbird.AuthError.badResponse(400) },
        cleanupMedia: { _ in }
      )

      #expect(outbox.pausedItemCount(for: "did:plc:alice") == 1)
      #expect(outbox.pendingItemCount(for: "did:plc:alice") == 1)
      #expect(outbox.pausedItemCount(for: "did:plc:bob") == 0)
      #expect(outbox.pendingItemCount(for: "did:plc:bob") == 1)
      #expect(outbox.pausedItemCount(for: "") == 0)
      #expect(outbox.pendingItemCount(for: "") == 0)
    }

    @Test("Stale outbox actions cannot edit or discard another account's post or a post already sending")
    func actionChecksAccountAndDeliveryState() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      let outbox = ComposerOutbox(queueURL: queueURL, feedbackHandler: {})
      let account = "did:plc:alice"
      let queued = await outbox.enqueue(draft: sampleDraft(), accountDID: account, recordKeys: ["3lcheckaction"])
      let item = try #require(queued)
      #expect(outbox.actionableItem(id: item.id, for: account) == item)
      #expect(outbox.actionableItem(id: item.id, for: "did:plc:bob") == nil)
      var didPublish = false
      await outbox.processAll(
        accountDID: account,
        publish: { sending in
          didPublish = true
          #expect(outbox.actionableItem(id: sending.id, for: account) == nil)
        },
        cleanupMedia: { _ in }
      )
      #expect(didPublish)
      #expect(outbox.actionableItem(id: item.id, for: account) == nil)
      await outbox.flushPersistence()
    }

    @Test("ComposerOutboxBannerDismissalState dismisses per account and re-shows on new pause or queue empty")
    func bannerDismissalStateLifecycle() {
      var state = ComposerOutboxBannerDismissalState()
      #expect(!state.isDismissed(for: "did:plc:alice"))
      #expect(!state.isDismissed(for: "did:plc:bob"))

      state.dismiss(for: "did:plc:alice")
      #expect(state.isDismissed(for: "did:plc:alice"))
      #expect(!state.isDismissed(for: "did:plc:bob"))

      // Pause event for another account does not un-dismiss Alice.
      state.handlePauseEvent(
        ComposerOutboxPauseEvent(
          itemID: UUID(),
          accountDID: "did:plc:bob",
          isThread: false,
          errorMessage: nil
        )
      )
      #expect(state.isDismissed(for: "did:plc:alice"))

      // Pause event for Alice re-shows Alice's banner.
      state.handlePauseEvent(
        ComposerOutboxPauseEvent(
          itemID: UUID(),
          accountDID: "did:plc:alice",
          isThread: false,
          errorMessage: nil
        )
      )
      #expect(!state.isDismissed(for: "did:plc:alice"))

      // Dismissing again and then emptying the queue resets dismissal for future items.
      state.dismiss(for: "did:plc:alice")
      state.reconcile(accountDID: "did:plc:alice", hasItems: true)
      #expect(state.isDismissed(for: "did:plc:alice"))
      state.reconcile(accountDID: "did:plc:alice", hasItems: false)
      #expect(!state.isDismissed(for: "did:plc:alice"))
    }

    @Test("ComposerOutboxPauseToast scopes strictly to active account and wires Review action")
    func pauseToastScopingAndAction() {
      let event = ComposerOutboxPauseEvent(
        itemID: UUID(),
        accountDID: "did:plc:alice",
        isThread: false,
        errorMessage: "Rejected"
      )
      var reviewTapped = false

      // Non-active account receives no toast.
      let wrongAccountToast = ComposerOutboxPauseToast.makeToast(
        for: event,
        activeAccountDID: "did:plc:bob",
        onReview: { reviewTapped = true }
      )
      #expect(wrongAccountToast == nil)

      // Active account receives actionable warning toast.
      let toast = ComposerOutboxPauseToast.makeToast(
        for: event,
        activeAccountDID: "did:plc:alice",
        onReview: { reviewTapped = true }
      )
      #expect(toast != nil)
      #expect(toast?.icon == "exclamationmark.triangle.fill")
      #expect(toast?.actionTitle == "Review")
      toast?.action?()
      #expect(reviewTapped)
    }

    @Test("ComposeButtonOutboxBadge prioritizes paused over pending and FAB announces outbox counts")
    func composeBadgeResolutionAndAccessibility() {
      #expect(ComposeButtonOutboxBadge.resolve(pendingCount: 0, pausedCount: 0) == .none)
      #expect(ComposeButtonOutboxBadge.resolve(pendingCount: 2, pausedCount: 0) == .pending(2))
      #expect(ComposeButtonOutboxBadge.resolve(pendingCount: 2, pausedCount: 1) == .paused(1))
      #expect(ComposeButtonOutboxBadge.resolve(pendingCount: 0, pausedCount: 3) == .paused(3))

      #expect(FAB.composeAccessibilityLabel(hasMinimizedComposer: false) == "Compose post")
      #expect(FAB.composeAccessibilityLabel(hasMinimizedComposer: true) == "Resume draft")
      #expect(
        FAB.composeAccessibilityLabel(
          hasMinimizedComposer: false,
          outboxPendingCount: 1,
          outboxPausedCount: 0
        ).contains("waiting to send")
      )
      #expect(
        FAB.composeAccessibilityLabel(
          hasMinimizedComposer: false,
          outboxPendingCount: 1,
          outboxPausedCount: 2
        ).contains("2 queued posts paused")
      )
    }
}

  extension ComposerOutboxTests {
    @Test("A retry during another upload keeps its target, including when several requests overlap")
    func targetedRetriesDuringDrain() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      let account = "did:plc:alice"
      let active = ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: ["A"])
      let delayed = ["B", "C", "D"].map { key in
        ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: [key], nextRetryAt: .distantFuture)
      }
      let paused = ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: ["E"], status: .paused)
      try JSONEncoder().encode([active] + delayed + [paused]).write(to: queueURL)
      let outbox = ComposerOutbox(queueURL: queueURL, feedbackHandler: {})
      var sent: [String] = []
      await outbox.processAll(
        accountDID: account,
        publish: { item in
          sent.append(contentsOf: item.recordKeys)
          guard item.id == active.id else { return }
          for target in [delayed[0], delayed[2]] {
            await outbox.processAll(
              accountDID: account, targetItemID: target.id, forceRetry: true,
              publish: { _ in Issue.record("Concurrent sender for the same account") },
              cleanupMedia: { _ in }
            )
          }
        },
        cleanupMedia: { _ in }
      )
      #expect(sent == ["A", "B", "D"])
      #expect(await outbox.flushPersistence())
      let reloaded = ComposerOutbox(queueURL: queueURL)
      await reloaded.ensureLoaded()
      #expect(reloaded.items == [delayed[1], paused])
    }

    @Test("A failed edit or discard retains the queued draft, row order and photo", arguments: [true, false])
    func failedRemovalKeepsMedia(edit: Bool) async throws {
      let sandbox = try DraftPhotoSandbox()
      defer { sandbox.remove() }
      let photo = try sandbox.managedFile()
      let account = "did:plc:alice"
      let original = ComposerOutboxItem(
        accountDID: account, draft: DraftPhotoSandbox.draft(naming: photo), recordKeys: ["photo"]
      )
      let next = ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: ["next"])
      try JSONEncoder().encode([original, next]).write(to: sandbox.outboxQueue)
      let gate = WriteGate()
      let outbox = ComposerOutbox(queueURL: sandbox.outboxQueue, saveItems: gate.save, feedbackHandler: {})
      await outbox.ensureLoaded()
      let manager = ComposerDraftManager(
        accountDID: account, modelContext: sandbox.container.mainContext, defaults: sandbox.recoveryDefaults
      )
      let session = SceneComposerEditingSession(
        manager: manager, accountDID: account, sceneID: UUID(), defaults: sandbox.recoveryDefaults
      )
      let action = Task { @MainActor in
        if edit { return try await outbox.moveToEditor(original, session: session) != nil }
        return await outbox.discard(id: original.id) { _ in Issue.record("Early photo cleanup") }
      }
      await gate.waitForFirstWrite()
      if edit { #expect(session.snapshot()?.draft == original.draft) }
      #expect(outbox.actionableItem(id: original.id, for: account) == nil)
      #expect(outbox.heldDraftMediaURLStrings.contains(photo.absoluteString))
      gate.finishFirstWrite(succeeded: false)
      let removed = try await action.value
      #expect(!removed)
      #expect(session.snapshot() == nil)
      #expect(outbox.items == [original, next])
      #expect(outbox.actionableItem(id: original.id, for: account) == original)
      #expect(DraftPhotoSandbox.exists(photo))
      #expect(await outbox.flushPersistence())
      #expect(gate.saved == [original, next])
      let reloaded = ComposerOutbox(queueURL: sandbox.outboxQueue)
      await reloaded.ensureLoaded()
      #expect(reloaded.items == [original, next])
    }

    @Test("Retrying after an account switch uses the new account's sender and leaves paused posts alone")
    func concurrentDrainsKeepRetriesAccountScoped() async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      let alice = "did:plc:alice"
      let bob = "did:plc:bob"
      let active = ComposerOutboxItem(accountDID: alice, draft: sampleDraft(), recordKeys: ["active"])
      let delayed = ComposerOutboxItem(
        accountDID: alice, draft: sampleDraft(), recordKeys: ["delayed"], nextRetryAt: .distantFuture
      )
      let retry = ComposerOutboxItem(
        accountDID: bob, draft: sampleDraft(), recordKeys: ["retry"], nextRetryAt: .distantFuture
      )
      let paused = ComposerOutboxItem(accountDID: bob, draft: sampleDraft(), recordKeys: ["paused"], status: .paused)
      try JSONEncoder().encode([active, delayed, retry, paused]).write(to: queueURL)
      let outbox = ComposerOutbox(queueURL: queueURL, feedbackHandler: {})
      var aliceSends: [UUID] = []
      var bobSends: [UUID] = []
      await outbox.processAll(
        accountDID: alice,
        publish: { item in
          aliceSends.append(item.id)
          guard item.id == active.id else { return }
          await outbox.processAll(
            accountDID: bob, forceRetry: true,
            publish: { bobSends.append($0.id) },
            cleanupMedia: { _ in }
          )
        },
        cleanupMedia: { _ in }
      )
      #expect(aliceSends == [active.id])
      #expect(bobSends == [retry.id])
      #expect(await outbox.flushPersistence())
      let reloaded = ComposerOutbox(queueURL: queueURL)
      await reloaded.ensureLoaded()
      #expect(reloaded.items == [delayed, paused])
    }

    /// Hold the first snapshot at the same suspension point as the disk actor.
    @MainActor
    private final class WriteGate {
      private let started = AsyncStream<Void>.makeStream()
      private var completion: CheckedContinuation<Bool, Never>?
      private(set) var saved: [ComposerOutboxItem] = []
      private(set) var stagedID: UUID?
      private var isFirstWrite = true
      var failLaterWrites = false

      func save(_ items: [ComposerOutboxItem], revision: UInt64) async -> Bool {
        // A rejected edit or discard retries the same revision. Block only the first attempt.
        if isFirstWrite {
          isFirstWrite = false
          stagedID = items.last?.id
          let accepted: Bool = await withCheckedContinuation { continuation in
            completion = continuation
            started.continuation.finish()
          }
          guard accepted else { return false }
        } else if failLaterWrites {
          return false
        }
        saved = items
        return true
      }

      func waitForFirstWrite() async {
        for await _ in started.stream {}
      }

      func finishFirstWrite(succeeded: Bool) {
        completion?.resume(returning: succeeded)
        completion = nil
      }
    }

    @Test("A reconnect during publication waits for the next post's first save", arguments: [true, false])
    func coalescedDrainWaitsForFirstWrite(succeeds: Bool) async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      let account = "did:plc:alice"
      let first = ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: ["first"])
      try JSONEncoder().encode([first]).write(to: queueURL)
      let gate = WriteGate()
      let outbox = ComposerOutbox(queueURL: queueURL, saveItems: gate.save, feedbackHandler: {})
      let next = sampleDraft(text: "Still in the editor until saved")
      var enqueue: Task<ComposerOutboxItem?, Never>?
      var sent: [String] = []
      await outbox.processAll(
        accountDID: account,
        publish: { item in
          sent.append(contentsOf: item.recordKeys)
          guard item.id == first.id else { return }
          enqueue = Task { await outbox.enqueuePrepared(draft: next, accountDID: account, recordKeys: ["next"]) }
          await gate.waitForFirstWrite()
          #expect(outbox.items.map(\.id) == [first.id])
          if let stagedID = gate.stagedID {
            #expect(outbox.actionableItem(id: stagedID, for: account) == nil)
          }
          await outbox.processAll(
            accountDID: account, forceRetry: true,
            publish: { _ in Issue.record("A second drain started while the first was active") },
            cleanupMedia: { _ in }
          )
          gate.finishFirstWrite(succeeded: succeeds)
        },
        cleanupMedia: { _ in }
      )
      let result = await enqueue?.value
      #expect((result != nil) == succeeds)
      #expect(sent == (succeeds ? ["first", "next"] : ["first"]))
      #expect(await outbox.flushPersistence())
      #expect(gate.saved.isEmpty)
      #expect(outbox.items.isEmpty)
    }

    @Test("An unrelated write failure cannot undo a saved enqueue or revive a purged post", arguments: [true, false])
    func firstWriteReceiptSurvivesConcurrentPurge(purgeEnqueuingAccount: Bool) async throws {
      let (dir, queueURL) = try makeTempQueueURL()
      defer { try? FileManager.default.removeItem(at: dir) }
      let alice = "did:plc:alice"
      let bob = "did:plc:bob"
      let existing = ComposerOutboxItem(accountDID: bob, draft: sampleDraft(), recordKeys: ["existing"])
      try JSONEncoder().encode([existing]).write(to: queueURL)
      let gate = WriteGate()
      let outbox = ComposerOutbox(queueURL: queueURL, saveItems: gate.save)
      let draft = sampleDraft(text: "Alice's new post")
      let enqueue = Task { await outbox.enqueuePrepared(draft: draft, accountDID: alice, recordKeys: ["new"]) }
      await gate.waitForFirstWrite()
      outbox.removeAll(accountDID: purgeEnqueuingAccount ? alice : bob)
      gate.failLaterWrites = true
      gate.finishFirstWrite(succeeded: true)
      let result = await enqueue.value
      #expect((result == nil) == purgeEnqueuingAccount)
      #expect(outbox.hasUnpersistedChanges)
      let expected = purgeEnqueuingAccount ? [existing.id] : [try #require(result).id]
      #expect(outbox.items.map(\.id) == expected)
      gate.failLaterWrites = false
      #expect(await outbox.flushPersistence())
      #expect(gate.saved.map(\.id) == expected)
    }
  }

@Suite("Post composer drafts button visibility")
@MainActor
struct PostComposerDraftsVisibilityTests {
  @Test("Shows Drafts button for saved drafts, minimized drafts, or pending outbox items when not editing a revision")
  func draftsButtonVisibilityStates() {
    #expect(
      !PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: false,
        hasSavedDrafts: false,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: false,
        hasSavedDrafts: true,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: false,
        hasSavedDrafts: false,
        hasMinimizedDraft: true,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: false,
        hasSavedDrafts: false,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: true
      )
    )
  }

  @Test("Hides Drafts button while editing an existing post revision even when drafts or outbox items exist")
  func hidesDraftsButtonDuringRevision() {
    #expect(
      !PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: true,
        hasSavedDrafts: false,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      !PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: true,
        hasSavedDrafts: true,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      !PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: true,
        hasSavedDrafts: false,
        hasMinimizedDraft: true,
        hasPendingOutboxItems: false
      )
    )
    #expect(
      !PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: true,
        hasSavedDrafts: false,
        hasMinimizedDraft: false,
        hasPendingOutboxItems: true
      )
    )
    #expect(
      !PostComposerViewUIKit.shouldShowDraftsButton(
        isRevision: true,
        hasSavedDrafts: true,
        hasMinimizedDraft: true,
        hasPendingOutboxItems: true
      )
    )
  }
}
#endif
