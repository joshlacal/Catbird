//
//  ChatPendingSendStoreSettleTests.swift
//  CatbirdTests
//

import Foundation
import Testing

@testable import Catbird

extension ChatPendingSendStorePersistenceTests {
  @Test("Settling interrupted sends keeps every send and persists the in-progress ones as failed")
  func settleInterruptedSendsKeepsEverySend() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-settle")
    let states: [PersistedPendingSendState] = [
      .failed("Offline"),
      .sending,
      .retrying(
        attempt: 2, nextAttemptAt: Date(timeIntervalSince1970: 1_750_000_100), reason: "Timed out"),
      .waitingForPeer(reason: "Waiting for them to join")
    ]
    let interrupted = PersistedPendingSendState.failed(
      ChatPendingSendStore.coldLaunchNotDeliveredReason)
    let settledStates = [states[0], interrupted, interrupted, states[3]]
    let mlsSends = states.enumerated().map { index, state in
      var send = makeMLSSend(
        id: "m\(index)", text: "MLS \(index)",
        createdAt: Date(timeIntervalSince1970: 1_750_000_000 + Double(index)))
      send.state = state
      return send
    }
    let blueskySends = states.enumerated().map { index, state in
      var send = makeBlueskySend(
        id: "b\(index)", text: "Bluesky \(index)",
        sentAt: Date(timeIntervalSince1970: 1_750_000_000 + Double(index)))
      send.state = state
      return send
    }

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    store.replaceMLSPendingSends(mlsSends, for: key)
    store.replaceBlueskyPendingSends(blueskySends, for: key)
    await store.settleInterruptedSends(accountDID: accountDID)

    #expect(store.mlsPendingSends(for: key).map(\.id) == mlsSends.map(\.id))
    #expect(store.mlsPendingSends(for: key).map(\.state) == settledStates)
    #expect(store.blueskyPendingSends(for: key).map(\.id) == blueskySends.map(\.id))
    #expect(store.blueskyPendingSends(for: key).map(\.state) == settledStates)

    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restarted.ensureHydrated(accountDID: accountDID)
    #expect(restarted.mlsPendingSends(for: key) == store.mlsPendingSends(for: key))
    #expect(restarted.blueskyPendingSends(for: key) == store.blueskyPendingSends(for: key))
  }

  @Test("A send finishing after settle is not resurrected from disk")
  func lateCompletionAfterSettleIsNotResurrected() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-late")
    var send = makeMLSSend(id: "m-late", text: "Finishes late")
    send.state = .sending

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    store.replaceMLSPendingSends([send], for: key)
    await store.settleInterruptedSends(accountDID: accountDID)

    store.replaceMLSPendingSends([], for: key)
    await store.flush(accountDID: accountDID)
    #expect(store.mlsPendingSends(for: key).isEmpty)

    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restarted.ensureHydrated(accountDID: accountDID)
    #expect(restarted.mlsPendingSends(for: key).isEmpty)
  }

  @Test("removeAllAndWait still removes settled files and the account key")
  func removeAllAndWaitErasesSettledSends() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-remove")

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    store.replaceMLSPendingSends([makeMLSSend(id: "m1", text: "MLS")], for: key)
    store.replaceBlueskyPendingSends([makeBlueskySend(id: "b1", text: "Bluesky")], for: key)
    await store.settleInterruptedSends(accountDID: accountDID)
    #expect(FileManager.default.fileExists(atPath: store.mlsFileURL(for: accountDID).path))
    #expect(FileManager.default.fileExists(atPath: store.blueskyFileURL(for: accountDID).path))

    await store.removeAllAndWait(accountDID: accountDID)

    #expect(!FileManager.default.fileExists(atPath: store.mlsFileURL(for: accountDID).path))
    #expect(!FileManager.default.fileExists(atPath: store.blueskyFileURL(for: accountDID).path))
    #expect(
      keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID) == nil)
  }

  @Test("Retiring a session-ended account settles in-flight sends while explicit removal erases them")
  func retireSessionEndedAccountPreservesSettledSendsUntilExplicitRemoval() async throws {
    let accountDID = "did:plc:sessionended\(UUID().uuidString.lowercased().prefix(8))"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-session-ended")
    defer {
      Task { @MainActor in
        await ChatPendingSendStore.shared.removeAllAndWait(accountDID: accountDID)
      }
    }

    var inFlight = makeBlueskySend(id: "b-inflight", text: "Queued before session expiry")
    inFlight.state = .sending
    ChatPendingSendStore.shared.replaceBlueskyPendingSends([inFlight], for: key)
    await ChatPendingSendStore.shared.flush(accountDID: accountDID)

    let manager = AppStateManager.isolatedForTesting()
    await manager.retireSessionEndedAccountForTesting(accountDID)

    let preserved = ChatPendingSendStore.shared.blueskyPendingSends(for: key)
    #expect(preserved.map(\.id) == ["b-inflight"])
    #expect(
      preserved.first?.state
        == .failed(ChatPendingSendStore.coldLaunchNotDeliveredReason)
    )

    try await manager.removeAccount(accountDID)
    #expect(ChatPendingSendStore.shared.blueskyPendingSends(for: key).isEmpty)
  }
}
