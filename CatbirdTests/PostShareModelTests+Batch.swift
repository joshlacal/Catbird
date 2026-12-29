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

// MARK: - Bounded concurrency & error isolation

@MainActor
private final class ConcurrencyGate {
  private(set) var activeCount = 0
  private(set) var peakCount = 0
  private(set) var startedOrder: [String] = []
  private var continuations: [String: CheckedContinuation<Void, Never>] = [:]
  private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

  func enter(_ id: String) async {
    activeCount += 1
    peakCount = max(peakCount, activeCount)
    startedOrder.append(id)
    notifyWaiters()
    await withCheckedContinuation { continuation in
      continuations[id] = continuation
    }
    activeCount -= 1
  }

  func waitUntilStarted(count: Int) async {
    if startedOrder.count >= count { return }
    await withCheckedContinuation { continuation in
      waiters.append((count: count, continuation: continuation))
    }
  }

  func release(_ id: String) {
    continuations.removeValue(forKey: id)?.resume()
  }

  private func notifyWaiters() {
    var remaining: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    for waiter in waiters {
      if startedOrder.count >= waiter.count {
        waiter.continuation.resume()
      } else {
        remaining.append(waiter)
      }
    }
    waiters = remaining
  }
}

extension PostShareModelTests {
  @Test("Mixed targets execute concurrently up to the worker cap and preserve original selection order")
  func boundedConcurrencyAcrossMixedTargetsPreservesSelectionOrder() async {
    let gate = ConcurrencyGate()
    var announcements: [PostShareAnnouncement] = []
    let targets = [
      target(.bluesky(conversationID: "b1"), title: "Bluesky 1"),
      target(.person(did: "did:plc:p1"), title: "Person 1"),
      target(.encrypted(conversationID: "e1"), title: "Encrypted 1"),
      target(.bluesky(conversationID: "b2"), title: "Bluesky 2"),
      target(.person(did: "did:plc:p2"), title: "Person 2"),
      target(.encrypted(conversationID: "e2"), title: "Encrypted 2")
    ]

    let model = PostShareModel(
      services: PostShareModel.Services(
        isOriginValid: { true },
        isOnline: { true },
        sendBluesky: { chat, _ in await gate.enter(chat) },
        encryptedBody: { $0 },
        sendEncrypted: { chat, _, _ in await gate.enter(chat) },
        resolvePerson: { did in
          did == "did:plc:p1" ? "p1-chat" : "p2-chat"
        },
        failureMessage: { $0.localizedDescription },
        announce: { announcements.append($0) }
      ),
      maxConcurrentDeliveries: 3
    )

    for item in targets { model.toggle(item) }
    model.send()

    await gate.waitUntilStarted(count: 3)
    #expect(gate.activeCount == 3)
    #expect(gate.peakCount == 3)
    #expect(gate.startedOrder == ["b1", "p1-chat", "e1"])

    // Finish in reverse order to verify deterministic selection-order collection.
    gate.release("e1")
    gate.release("p1-chat")
    gate.release("b1")

    await gate.waitUntilStarted(count: 6)
    #expect(gate.peakCount == 3)
    gate.release("e2")
    gate.release("p2-chat")
    gate.release("b2")

    await model.waitForSend()
    #expect(model.didFinishSending)
    #expect(model.sentTargets == targets)
    guard case .sentBatch(let announcedTargets)? = announcements.first, announcements.count == 1 else {
      Issue.record("Expected a single sentBatch announcement")
      return
    }
    #expect(announcedTargets == targets)
  }

  @Test("Concurrent Bluesky sends isolate distinct per-call error messages without cross-talk")
  func concurrentBlueskyErrorIsolation() async {
    let gate = ConcurrencyGate()
    let locked = target(.bluesky(conversationID: "locked"), title: "Locked Group")
    let healthy = target(.bluesky(conversationID: "healthy"), title: "Maya Lin")
    let throttled = target(.bluesky(conversationID: "throttled"), title: "Rate Limited")

    let model = PostShareModel(
      services: PostShareModel.Services(
        isOriginValid: { true },
        isOnline: { true },
        sendBluesky: { chat, _ in
          await gate.enter(chat)
          switch chat {
          case "locked":
            throw PostShareSendError(message: "This conversation is locked.")
          case "throttled":
            throw PostShareSendError(message: "Too many requests.")
          default:
            return
          }
        },
        encryptedBody: { $0 },
        sendEncrypted: { _, _, _ in },
        resolvePerson: { _ in "" },
        failureMessage: { ($0 as? PostShareSendError)?.message ?? "Not sent." },
        announce: { _ in }
      ),
      maxConcurrentDeliveries: 4
    )

    model.toggle(locked)
    model.toggle(healthy)
    model.toggle(throttled)
    model.send()

    await gate.waitUntilStarted(count: 3)
    #expect(gate.peakCount == 3)

    // Complete out of order.
    gate.release("throttled")
    gate.release("healthy")
    gate.release("locked")
    await model.waitForSend()

    #expect(!model.didFinishSending)
    #expect(model.status(for: locked) == .failed("This conversation is locked."))
    #expect(model.status(for: healthy) == .sent)
    #expect(model.status(for: throttled) == .failed("Too many requests."))
    #expect(model.sentTargets == [healthy])
    #expect(model.selectedTargets == [locked, throttled])
    #expect(
      model.inlineErrorMessage
        == "Locked Group: This conversation is locked.\nRate Limited: Too many requests."
    )
  }

  @Test("ChatManager.sendMessageResult returns per-call errors without mutating errorState")
  func chatManagerSendMessageResultIsolatesErrorState() async {
    let manager = ChatManager(client: nil, appState: nil)
    manager.errorState = .conversationLocked

    let result = await manager.sendMessageResult(convoId: "convo-1", text: "Hello")
    guard case .failure(let error) = result else {
      Issue.record("Expected sendMessageResult to fail with .noClient")
      return
    }
    #expect(error == .noClient)
    #expect(manager.errorState == .conversationLocked)

    // Existing sendMessage wrapper still writes into errorState.
    let sent = await manager.sendMessage(convoId: "convo-1", text: "Hello")
    #expect(!sent)
    #expect(manager.errorState == .noClient)
  }

  @Test("Multiple person targets resolve concurrently without serializing on selection state")
  func concurrentPersonResolution() async {
    let gate = ConcurrencyGate()
    var sentBluesky: [String] = []
    let alice = target(.person(did: "did:plc:alice"), title: "Alice")
    let bob = target(.person(did: "did:plc:bob"), title: "Bob")
    let carol = target(.person(did: "did:plc:carol"), title: "Carol")

    let model = PostShareModel(
      services: PostShareModel.Services(
        isOriginValid: { true },
        isOnline: { true },
        sendBluesky: { chat, _ in sentBluesky.append(chat) },
        encryptedBody: { $0 },
        sendEncrypted: { _, _, _ in },
        resolvePerson: { did in
          await gate.enter(did)
          if did == "did:plc:bob" {
            throw ShareRecipientError.unavailable
          }
          return "chat-\(did)"
        },
        failureMessage: { ShareRecipientError.message(for: $0) },
        announce: { _ in }
      ),
      maxConcurrentDeliveries: 4
    )

    model.toggle(alice)
    model.toggle(bob)
    model.toggle(carol)
    model.send()

    await gate.waitUntilStarted(count: 3)
    #expect(gate.peakCount == 3)

    gate.release("did:plc:carol")
    gate.release("did:plc:bob")
    gate.release("did:plc:alice")
    await model.waitForSend()

    #expect(!model.didFinishSending)
    #expect(model.status(for: alice) == .sent)
    #expect(model.status(for: carol) == .sent)
    #expect(model.status(for: bob) == .failed(ShareRecipientError.unavailable.localizedDescription))
    #expect(model.sentTargets == [alice, carol])
    #expect(model.selectedTargets == [bob])
    #expect(Set(sentBluesky) == ["chat-did:plc:alice", "chat-did:plc:carol"])
  }

  @Test("Encrypted batch fetches pre-checks once, applies snapshot per target, and refreshes on retry")
  func singleFetchMLSPreCheckReuseAndRetryRefresh() async {
    let accountDID = "did:plc:viewer"
    let e1 = target(.encrypted(conversationID: "e1"), title: "Group 1")
    let e2 = target(.encrypted(conversationID: "e2"), title: "Group 2")
    let e3 = target(.encrypted(conversationID: "e3"), title: "Group 3")

    var events: [String] = []
    var prepareCalls: [[String]] = []
    var sentPayloads: [(id: String, messageID: String, body: String)] = []
    var pendingRequests: Set<String> = ["e2"]
    var membersByConvo: [String: [String]] = [
      "e1": [accountDID, "did:plc:peer1"],
      "e2": [accountDID, "did:plc:peer2"],
      "e3": ["did:plc:peer3"]
    ]

    let model = PostShareModel(
      services: PostShareModel.Services(
        isOriginValid: { true },
        isOnline: { true },
        sendBluesky: { _, _ in },
        encryptedBody: { "encoded:\($0)" },
        sendEncrypted: { _, _, _ in
          Issue.record("Expected encrypted sends to route through prepareEncryptedBatch")
        },
        resolvePerson: { _ in "" },
        failureMessage: { ($0 as? PostShareSendError)?.message ?? $0.localizedDescription },
        announce: { _ in },
        refreshEncrypted: { convoID in
          events.append("refresh:\(convoID)")
        },
        prepareEncryptedBatch: { conversationIDs in
          prepareCalls.append(conversationIDs)
          events.append("prepare:\(conversationIDs.joined(separator: ","))")
          let snapshot = PostShareLiveServices.EncryptedBatchSnapshot(
            pendingRequestIDs: pendingRequests,
            membersByConversationID: membersByConvo
          )
          return PostShareLiveServices.makeEncryptedBatchSender(
            snapshot: snapshot,
            accountDID: accountDID,
            isOriginValid: { true }
          ) { conversationID, messageID, body in
            sentPayloads.append((conversationID, messageID, body))
          }
        }
      ),
      attempts: EncryptedShareAttempts(),
      attemptScope: "scope",
      maxConcurrentDeliveries: 4
    )

    model.toggle(e1)
    model.toggle(e2)
    model.toggle(e3)
    model.note = "hello"
    model.send()
    await model.waitForSend()

    #expect(prepareCalls == [["e1", "e2", "e3"]])
    #expect(model.status(for: e1) == .sent)
    #expect(model.status(for: e2) == .failed(PostShareTarget.cannotMessageReason))
    #expect(model.status(for: e3) == .failed(PostShareTarget.removedReason))
    #expect(sentPayloads.map(\.id) == ["e1"])
    #expect(model.selectedTargets == [e2, e3])

    // Simulate request accepted and account re-added before retry.
    pendingRequests.removeAll()
    membersByConvo["e3"] = [accountDID, "did:plc:peer3"]
    events.removeAll()

    model.send()
    await model.waitForSend()

    #expect(model.didFinishSending)
    #expect(prepareCalls == [["e1", "e2", "e3"], ["e2", "e3"]])
    #expect(events.last == "prepare:e2,e3")
    #expect(Set(events.dropLast()) == ["refresh:e2", "refresh:e3"])
    #expect(Set(sentPayloads.map(\.id)) == ["e1", "e2", "e3"])
  }

  @Test("Mid-batch origin invalidation stops unstarted queued targets under bounded concurrency")
  func midBatchOriginInvalidationUnderBoundedConcurrency() async {
    let gate = ConcurrencyGate()
    var isOriginValid = true
    var announcements: [PostShareAnnouncement] = []
    let targets = (0..<6).map { index in
      target(.bluesky(conversationID: "chat-\(index)"), title: "Chat \(index)")
    }

    let model = PostShareModel(
      services: PostShareModel.Services(
        isOriginValid: { isOriginValid },
        isOnline: { true },
        sendBluesky: { chat, _ in await gate.enter(chat) },
        encryptedBody: { $0 },
        sendEncrypted: { _, _, _ in },
        resolvePerson: { _ in "" },
        failureMessage: { ShareRecipientError.message(for: $0) },
        announce: { announcements.append($0) }
      ),
      maxConcurrentDeliveries: 2
    )

    for item in targets { model.toggle(item) }
    model.send()

    await gate.waitUntilStarted(count: 2)
    #expect(gate.startedOrder == ["chat-0", "chat-1"])

    isOriginValid = false
    gate.release("chat-0")
    gate.release("chat-1")
    await model.waitForSend()

    #expect(gate.startedOrder == ["chat-0", "chat-1"])
    #expect(!model.didFinishSending)
    #expect(announcements.isEmpty)
    #expect(model.sentTargets == [targets[0], targets[1]])
    #expect(model.selectedTargets == Array(targets[2...]))
    for remaining in targets[2...] {
      #expect(model.status(for: remaining) == .failed(ShareRecipientError.accountChanged.localizedDescription))
    }
  }
}
