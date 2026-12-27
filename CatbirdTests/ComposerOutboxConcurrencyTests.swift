#if os(iOS)
  import Foundation
  import Petrel
  import SwiftData
  import Testing

  @testable import Catbird

  extension ComposerOutboxTests {
    @Test("Pause notifications are unique and Review requires a matching active, paused item")
    func pauseEventRequiresCurrentItemAndAccount() {
      let account = "did:plc:alice"
      var item = ComposerOutboxItem(
        accountDID: account, draft: sampleDraft(text: "Queued"), recordKeys: ["3lpaused00001"],
        status: .paused, lastErrorMessage: "Rejected"
      )
      func pause() -> ComposerOutboxPauseEvent {
        ComposerOutboxPauseEvent(
          itemID: item.id, accountDID: account, isThread: false, errorMessage: item.lastErrorMessage
        )
      }
      let event = pause()
      let copy = event
      #expect(copy == event)
      #expect(pause() != event)
      #expect(event.isCurrent(in: [item], for: account))
      #expect(!event.isCurrent(in: [item], for: "did:plc:bob"))
      #expect(!event.isCurrent(in: [], for: account))
      item.status = .pending
      #expect(!event.isCurrent(in: [item], for: account))
      item.status = .paused
      item.lastErrorMessage = "Another failure"
      #expect(!event.isCurrent(in: [item], for: account))
    }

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

    @Test("Closing the scene during an outbox edit preserves exactly one copy", arguments: [false, true], [false, true])
    func closingSceneDuringEdit(removalSucceeds: Bool, startNewDraft: Bool) async throws {
      let sandbox = try DraftPhotoSandbox()
      defer { sandbox.remove() }
      let photo = try sandbox.managedFile()
      let account = "did:plc:alice"
      let item = ComposerOutboxItem(
        accountDID: account, draft: DraftPhotoSandbox.draft(naming: photo), recordKeys: ["photo"]
      )
      try JSONEncoder().encode([item]).write(to: sandbox.outboxQueue)
      let gate = WriteGate()
      let outbox = ComposerOutbox(queueURL: sandbox.outboxQueue, saveItems: gate.save, feedbackHandler: {})
      await outbox.ensureLoaded()
      let manager = ComposerDraftManager(
        accountDID: account, modelContext: sandbox.container.mainContext, defaults: sandbox.recoveryDefaults
      )
      let sceneID = UUID()
      let key = SceneComposerEditingSession.persistenceKey(sceneID: sceneID, accountDID: account)
      func openScene() -> SceneComposerEditingSession {
        SceneComposerEditingSession(
          manager: manager, accountDID: account, sceneID: sceneID, defaults: sandbox.recoveryDefaults
        )
      }
      let session = openScene()
      let edit = Task { @MainActor in try await outbox.moveToEditor(item, session: session) }
      await gate.waitForFirstWrite()
      session.invalidate()
      #expect(manager.savedDrafts.isEmpty)
      #expect(sandbox.recoveryDefaults.data(forKey: key) != nil)
      let reopened = openScene()
      #expect(reopened.snapshot() == nil)
      var replacement: Data?
      if startNewDraft {
        let newClaim = try? reopened.beginNew(draft: sampleDraft(text: "A different draft"))
        replacement = sandbox.recoveryDefaults.data(forKey: key)
        #expect(newClaim != nil && replacement != nil)
      }
      gate.finishFirstWrite(succeeded: removalSucceeds)
      _ = try await edit.value

      #expect(session.snapshot() == nil)
      #expect(sandbox.recoveryDefaults.data(forKey: key) == replacement)
      #expect(outbox.items == (removalSucceeds ? [] : [item]))
      #expect(manager.savedDrafts.count == (removalSucceeds ? 1 : 0))
      if removalSucceeds {
        let saved = try #require(manager.savedDrafts.first)
        let restored = try #require(manager.savedDraftContent(id: saved.id))
        #expect(restored.referencedFileURLStrings.contains(photo.absoluteString))
      }
      #expect(DraftPhotoSandbox.exists(photo))
    }

    @Test("A failed archive keeps the original paused unless the account was purged", arguments: [false, true])
    func replacedEditCannotLoseOrResendOriginal(purge: Bool) async throws {
      let sandbox = try DraftPhotoSandbox()
      defer { sandbox.remove() }
      let account = "did:plc:alice"
      let item = ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: ["original"])
      try JSONEncoder().encode([item]).write(to: sandbox.outboxQueue)
      let gate = WriteGate()
      let outbox = ComposerOutbox(queueURL: sandbox.outboxQueue, saveItems: gate.save, feedbackHandler: {})
      await outbox.ensureLoaded()
      // The departed account no longer has a manager allowed to write its draft library.
      let manager = ComposerDraftManager()
      let sceneID = UUID()
      func openScene() -> SceneComposerEditingSession {
        SceneComposerEditingSession(
          manager: manager, accountDID: account, sceneID: sceneID, defaults: sandbox.recoveryDefaults
        )
      }
      let session = openScene()
      let edit = Task { @MainActor in try await outbox.moveToEditor(item, session: session) }
      await gate.waitForFirstWrite()
      session.invalidate()
      let newer = sampleDraft(text: "Newer draft")
      let newClaim = try? openScene().beginNew(draft: newer)
      #expect(newClaim != nil)
      if purge { outbox.removeAll(accountDID: account) }
      gate.finishFirstWrite(succeeded: true)
      do {
        let claim = try await edit.value
        #expect(purge && claim == nil)
      } catch ComposerEditingError.wrongAccount {
        #expect(!purge)
      }
      var paused = item
      paused.status = .paused
      let expected = purge ? [] : [paused]
      #expect(openScene().snapshot()?.draft == newer)
      #expect(outbox.items == expected)
      #expect(gate.saved == expected)
      await outbox.processAll(
        accountDID: account, forceRetry: true,
        publish: { _ in Issue.record("Restored post sent on reconnect") }, cleanupMedia: { _ in }
      )
      #expect(outbox.items == expected)
    }

    @Test("A restored edit skips an already selected batch until the user retries it")
    func restoredEditSkipsInFlightBatch() async throws {
      let sandbox = try DraftPhotoSandbox()
      defer { sandbox.remove() }
      let account = "did:plc:alice"
      let first = ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: ["first"])
      let second = ComposerOutboxItem(accountDID: account, draft: sampleDraft(), recordKeys: ["second"])
      try JSONEncoder().encode([first, second]).write(to: sandbox.outboxQueue)
      let gate = WriteGate()
      var published: [UUID] = []
      let outbox = ComposerOutbox(
        queueURL: sandbox.outboxQueue, saveItems: gate.save,
        publishHandler: { item, _ in published.append(item.id) }, feedbackHandler: {}
      )
      let session = SceneComposerEditingSession(
        manager: ComposerDraftManager(), accountDID: account, sceneID: UUID(), defaults: sandbox.recoveryDefaults
      )
      await outbox.processAll(
        accountDID: account,
        publish: { item in
          published.append(item.id)
          guard item.id == first.id else { return }
          let edit = Task { @MainActor in try await outbox.moveToEditor(second, session: session) }
          await gate.waitForFirstWrite()
          session.invalidate()
          gate.finishFirstWrite(succeeded: true)
          do {
            _ = try await edit.value
            Issue.record("Expected the closed scene's archive to be unavailable")
          } catch ComposerEditingError.wrongAccount {}
        },
        cleanupMedia: { _ in }
      )
      #expect(published == [first.id])
      #expect(outbox.items.first?.status == .paused)
      let url = try #require(URL(string: "https://outbox-retry-test.invalid"))
      let client = await ATProtoClient(baseURL: url)
      let appState = AppState(userDID: account, client: client)
      await outbox.retryNow(id: second.id, appState: appState)
      #expect(published == [first.id, second.id])
      #expect(await outbox.flushPersistence())
      #expect(gate.saved.isEmpty)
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
#endif
