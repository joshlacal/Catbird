#if os(iOS)
  import Foundation
  import Testing

  @testable import Catbird

  /// Snapshot, fail-closed, and concurrent mutation tests for `DraftImageFileJanitor`.
  @Suite("Draft photo janitor snapshots")
  @MainActor
  struct DraftImageFileJanitorSnapshotTests {
    @Test("A failing main-actor state flush cancels the pass and deletes no files")
    func throwingPrepareMainActorStateCancels() async throws {
      struct FlushError: Error {}
      let sandbox = try DraftPhotoSandbox()
      defer { sandbox.remove() }
      let file = try sandbox.managedFile()
      let janitor = DraftImageFileJanitor(
        directory: sandbox.directory,
        storedReferences: { [] },
        prepareMainActorState: { throw FlushError() }
      )

      let snapshot = await janitor.collectReferenceSnapshot()
      let outcome = await janitor.removeUnreferenced([file.absoluteString])

      #expect(snapshot == nil)
      #expect(outcome.cancelled)
      #expect(outcome.removed.isEmpty)
      #expect(DraftPhotoSandbox.exists(file))
    }

    @Test("A concurrent draft save during an in-flight background scan prevents unlinking")
    func concurrentSaveDuringBackgroundScanPreventsUnlink() async throws {
      let sandbox = try DraftPhotoSandbox()
      defer { sandbox.remove() }
      let file = try sandbox.managedFile()
      let gate = ScanGate()
      let janitor = DraftImageFileJanitor(
        directory: sandbox.directory,
        storedReferences: {
          await gate.waitForRelease()
          return []
        }
      )

      let cleanupTask = Task {
        await janitor.removeUnreferenced([file.absoluteString])
      }
      await gate.waitUntilEntered()

      // While the background scan is in flight, a draft referencing the photo is saved on MainActor.
      _ = try sandbox.persistence.saveDraft(
        DraftPhotoSandbox.draft(naming: file),
        accountDID: "did:plc:concurrentsave"
      )
      await gate.release()

      let outcome = await cleanupTask.value
      #expect(outcome.cancelled)
      #expect(outcome.cancelledByMutation)
      #expect(outcome.removed.isEmpty)
      #expect(DraftPhotoSandbox.exists(file))
    }

    @Test("A live editor claiming a photo during an in-flight background scan prevents unlinking")
    func concurrentLiveEditorClaimDuringScanPreventsUnlink() async throws {
      let sandbox = try DraftPhotoSandbox()
      defer { sandbox.remove() }
      let file = try sandbox.managedFile()
      let holder = DraftPhotoTestHolder([])
      let gate = ScanGate()
      let janitor = DraftImageFileJanitor(
        directory: sandbox.directory,
        storedReferences: {
          await gate.waitForRelease()
          return []
        }
      )

      let cleanupTask = Task {
        await janitor.removeUnreferenced([file.absoluteString])
      }
      await gate.waitUntilEntered()

      // Even without a SwiftData mutation, a live editor claiming the file keeps it on re-verification.
      holder.heldDraftMediaURLStrings = [file.absoluteString]
      await gate.release()

      let outcome = await cleanupTask.value
      #expect(!outcome.cancelled)
      #expect(outcome.removed.isEmpty)
      #expect(outcome.kept == [file.absoluteString])
      #expect(DraftPhotoSandbox.exists(file))
      withExtendedLifetime(holder) {}
    }
  }

  private actor ScanGate {
    private var entered = false
    private var released = false
    private var enterWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func waitForRelease() async {
      entered = true
      enterWaiter?.resume()
      enterWaiter = nil
      guard !released else { return }
      await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
      guard !entered else { return }
      await withCheckedContinuation { enterWaiter = $0 }
    }

    func release() {
      released = true
      releaseWaiter?.resume()
      releaseWaiter = nil
    }
  }
#endif
