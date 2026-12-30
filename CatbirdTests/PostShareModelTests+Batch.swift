import Foundation
import Testing

@testable import Catbird

// MARK: - Multi-select batch sending

extension PostShareModelTests {
  @Test("Picking a chat only selects it")
  func pickingDoesNotSend() {
    let recorder = Recorder()
    let model = recorder.makeModel()
    let chat = target(.bluesky(conversationID: "a"))
    #expect(!model.canSend)
    model.toggle(chat)
    #expect(model.selectedTargets == [chat])
    #expect(model.isSelected(chat))
    #expect(model.canSend)
    #expect(recorder.prepared == [chat.route])
    #expect(recorder.bluesky.isEmpty)
    model.toggle(chat)
    #expect(model.selectedTargets.isEmpty)
    #expect(!model.canSend)
  }

  @Test("A chat that can't receive a post can't be picked")
  func unavailableTarget() {
    let model = Recorder().makeModel()
    model.toggle(target(.bluesky(conversationID: "a"), unavailable: "This chat is locked"))
    #expect(model.selectedTargets.isEmpty)
  }

  @Test("Additive selection preserves order, prepares each added chat, and toggles off individually")
  func additiveSelectionAndDeselection() {
    let recorder = Recorder()
    let model = recorder.makeModel()
    let maya = target(.bluesky(conversationID: "maya"), title: "Maya Lin")
    let club = target(.encrypted(conversationID: "club"), title: "Design Club")
    let devon = target(.person(did: "did:plc:devon"), title: "Devon Park")

    model.toggle(maya)
    model.toggle(club)
    model.toggle(devon)
    #expect(model.selectedTargets == [maya, club, devon])
    #expect(recorder.prepared == [maya.route, club.route, devon.route])
    #expect(model.canSend)

    model.toggle(club)
    #expect(model.selectedTargets == [maya, devon])
    #expect(!model.isSelected(club))
    #expect(model.isSelected(maya))
    #expect(model.isSelected(devon))
  }

  @Test("Full batch send delivers to Bluesky and encrypted chats and announces a batch summary")
  func fullBatchSendSuccess() async {
    let recorder = Recorder()
    let model = recorder.makeModel()
    let maya = target(.bluesky(conversationID: "maya"), title: "Maya Lin")
    let club = target(.encrypted(conversationID: "club"), title: "Design Club")
    let devon = target(.bluesky(conversationID: "devon"), title: "Devon Park")

    model.toggle(maya)
    model.toggle(club)
    model.toggle(devon)
    model.note = "  check this out  "
    model.send()
    await model.waitForSend()

    #expect(model.didFinishSending)
    #expect(model.sentTargets == [maya, club, devon])
    #expect(model.status(for: maya) == .sent)
    #expect(model.status(for: club) == .sent)
    #expect(model.status(for: devon) == .sent)
    #expect(recorder.bluesky.map(\.chat) == ["maya", "devon"])
    #expect(recorder.bluesky.map(\.note) == ["check this out", "check this out"])
    #expect(recorder.encrypted == [.encrypted(conversationID: "club")])
    guard case .sentBatch(let targets)? = recorder.announcements.first, recorder.announcements.count == 1 else {
      Issue.record("Expected a single sentBatch announcement")
      return
    }
    #expect(targets == [maya, club, devon])
  }

  @Test("Partial failure deselects delivered chats and retries only the failed recipient")
  func partialFailureRetriesOnlyFailedTarget() async {
    let recorder = Recorder()
    let maya = target(.bluesky(conversationID: "maya"), title: "Maya Lin")
    let club = target(.encrypted(conversationID: "club"), title: "Design Club")
    let devon = target(.bluesky(conversationID: "devon"), title: "Devon Park")
    recorder.failingRoutes = [club.route]

    let model = recorder.makeModel()
    model.toggle(maya)
    model.toggle(club)
    model.toggle(devon)
    model.note = "worth reading"
    model.send()
    await model.waitForSend()

    #expect(!model.didFinishSending)
    #expect(model.status(for: maya) == .sent)
    #expect(model.status(for: devon) == .sent)
    #expect(model.status(for: club) == .failed("Not sent."))
    #expect(model.sentTargets == [maya, devon])
    #expect(model.selectedTargets == [club])
    #expect(model.failedTargets.map(\.target) == [club])
    #expect(model.inlineErrorMessage?.contains("Design Club") == true)
    #expect(recorder.announcements.isEmpty, "Open sheet keeps partial failure inline")

    // Already-delivered targets cannot be re-selected in the same session.
    model.toggle(maya)
    #expect(model.selectedTargets == [club])

    // Retrying sends only to Design Club without duplicating Maya or Devon.
    recorder.failingRoutes.removeAll()
    model.send()
    await model.waitForSend()

    #expect(model.didFinishSending)
    #expect(model.status(for: club) == .sent)
    #expect(model.sentTargets == [maya, devon, club])
    #expect(recorder.bluesky.map(\.chat) == ["maya", "devon"])
    #expect(recorder.encrypted == [.encrypted(conversationID: "club"), .encrypted(conversationID: "club")])
    guard case .sentBatch(let targets)? = recorder.announcements.last else {
      Issue.record("Expected sentBatch announcement after retry completes")
      return
    }
    #expect(targets.count == 3)
  }

  @Test("Closing the sheet mid-batch announces partial failure whose Try Again retries only failed targets")
  func closedMidBatchPartialFailureRetry() async {
    let recorder = Recorder()
    let maya = target(.bluesky(conversationID: "maya"), title: "Maya Lin")
    let club = target(.encrypted(conversationID: "club"), title: "Design Club")
    let devon = target(.bluesky(conversationID: "devon"), title: "Devon Park")
    recorder.failingRoutes = [club.route]

    let model = recorder.makeModel()
    recorder.onSend = { model.sheetClosed() }
    model.toggle(maya)
    model.toggle(club)
    model.toggle(devon)
    model.send()
    await model.waitForSend()

    guard case .failedBatch(let failedTargets, let sentCount, _, let retry)? = recorder.announcements.first else {
      Issue.record("Expected failedBatch announcement when sheet closed mid-batch")
      return
    }
    #expect(failedTargets == [club])
    #expect(sentCount == 2)

    recorder.failingRoutes.removeAll()
    retry()
    await model.waitForSend()

    #expect(model.didFinishSending)
    #expect(recorder.bluesky.map(\.chat) == ["maya", "devon"])
    #expect(recorder.encrypted.count == 2)
    guard case .sentBatch(let targets)? = recorder.announcements.last else {
      Issue.record("Expected sentBatch announcement after background retry succeeds")
      return
    }
    #expect(targets.count == 3)
  }

  @Test("Offline batch attempts no deliveries and keeps all recipients selected")
  func offlineBatchCancelsAll() async {
    let recorder = Recorder()
    recorder.isOnline = false
    let model = recorder.makeModel()
    let maya = target(.bluesky(conversationID: "maya"), title: "Maya Lin")
    let club = target(.encrypted(conversationID: "club"), title: "Design Club")

    model.toggle(maya)
    model.toggle(club)
    model.send()
    await model.waitForSend()

    #expect(!model.didFinishSending)
    #expect(recorder.bluesky.isEmpty)
    #expect(recorder.encrypted.isEmpty)
    #expect(model.selectedTargets == [maya, club])
    #expect(model.failedTargets.count == 2)
    #expect(model.inlineErrorMessage?.contains("offline") == true)
  }

  @Test("Account switch mid-batch stops before remaining recipients and emits no announcement")
  func accountSwitchMidBatchStopsRemaining() async {
    let recorder = Recorder()
    let maya = target(.bluesky(conversationID: "maya"), title: "Maya Lin")
    let club = target(.encrypted(conversationID: "club"), title: "Design Club")
    let devon = target(.bluesky(conversationID: "devon"), title: "Devon Park")

    let model = recorder.makeModel()
    recorder.onRouteSend = { route in
      if route == maya.route {
        recorder.isOriginValid = false
      }
    }
    model.toggle(maya)
    model.toggle(club)
    model.toggle(devon)
    model.send()
    await model.waitForSend()

    #expect(!model.didFinishSending)
    #expect(recorder.bluesky.map(\.chat) == ["maya"])
    #expect(recorder.encrypted.isEmpty)
    #expect(model.sentTargets == [maya])
    #expect(model.selectedTargets == [club, devon])
    #expect(recorder.announcements.isEmpty)
  }
}
