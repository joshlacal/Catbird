import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Message request accept and reply delivery")
struct MessageRequestAcceptAndReplyTests {
  private enum SampleSendError: Error {
    case transportFailed
  }

  private let accountDID = "did:plc:selfaccount"
  private let otherAccountDID = "did:plc:otheraccount"

  @Test("Failed Bluesky first reply reports failure, retains text, and retries only the send")
  func blueskyFailedSendThenSuccessfulRetryWithoutSecondAccept() async throws {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    let item = makeAcceptAndReplyTestItem(id: "bsky:maya", origin: .bluesky(convoID: "maya"))
    var acceptCalls = 0
    var sentPayloads: [(String, String)] = []
    var shouldSucceedSend = false

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in
          acceptCalls += 1
          return .bluesky(convoID: accepted.conversationID)
        },
        sendBlueskyReply: { convoID, text in
          sentPayloads.append((convoID, text))
          if !shouldSucceedSend {
            appState.chatManager.errorState = .operationFailed(operation: "send this message")
            return false
          }
          return true
        }
      )
    )

    let firstResult = await store.acceptAndReply(item, text: "  Hey Maya!  ")
    guard case .acceptedReplyFailed(let acceptance, let unsentText, let message) = firstResult else {
      Issue.record("Expected acceptedReplyFailed, got \(firstResult)")
      return
    }
    #expect(acceptance == .bluesky(convoID: "maya"))
    #expect(unsentText == "Hey Maya!")
    #expect(!message.isEmpty)
    #expect(acceptCalls == 1)
    #expect(sentPayloads.count == 1)
    #expect(appState.chatManager.errorState == nil)

    let retryState = try #require(store.pendingReplyRetry(for: "bsky:maya"))
    #expect(retryState.accountDID == accountDID)
    #expect(MessageRequestRoute.detail("bsky:maya").destination(in: store) == .acceptedReplyRetry(retryState))
    #expect(MessageRequestRoute.detail("bsky:other").destination(in: store) == .handled)

    shouldSucceedSend = true
    let retryResult = await store.retryAcceptedReply(for: .bluesky(convoID: "maya"), text: "Hey Maya, coffee Friday?")
    #expect(retryResult == .accepted(.bluesky(convoID: "maya")))
    #expect(acceptCalls == 1)
    #expect(sentPayloads.count == 2)
    #expect(sentPayloads[1].1 == "Hey Maya, coffee Friday?")
    #expect(store.pendingReplyRetries.isEmpty)
  }

  @Test("Retrying a different conversation than the failed reply is rejected without sending")
  func retryForDifferentConversationIsRejected() async {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    let item = makeAcceptAndReplyTestItem(id: "bsky:maya", origin: .bluesky(convoID: "maya"))
    var acceptCalls = 0
    var sendCalls = 0

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in
          acceptCalls += 1
          return .bluesky(convoID: accepted.conversationID)
        },
        sendBlueskyReply: { _, _ in
          sendCalls += 1
          return false
        }
      )
    )

    let firstResult = await store.acceptAndReply(item, text: "Hey Maya!")
    guard case .acceptedReplyFailed = firstResult else {
      Issue.record("Expected acceptedReplyFailed, got \(firstResult)")
      return
    }
    let wrongConvoResult = await store.retryAcceptedReply(for: .bluesky(convoID: "other"), text: "Hey Maya!")
    #expect(wrongConvoResult == .cancelled)
    #expect(acceptCalls == 1)
    #expect(sendCalls == 1)
  }

  @Test("Failed Bluesky first reply preserves unrelated chatManager.errorState")
  func blueskyFailedSendPreservesUnrelatedErrorState() async {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    let item = makeAcceptAndReplyTestItem(id: "bsky:maya", origin: .bluesky(convoID: "maya"))
    appState.chatManager.errorState = .customServerUnauthorized

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in .bluesky(convoID: accepted.conversationID) },
        sendBlueskyReply: { _, _ in
          appState.chatManager.errorState = .operationFailed(operation: "send this message")
          return false
        }
      )
    )

    let firstResult = await store.acceptAndReply(item, text: "Hello")
    guard case .acceptedReplyFailed = firstResult else {
      Issue.record("Expected acceptedReplyFailed, got \(firstResult)")
      return
    }
    #expect(appState.chatManager.errorState == .customServerUnauthorized)

    // Also preserve an unrelated error set concurrently when prior error was nil.
    appState.chatManager.errorState = nil
    let concurrentStore = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in .bluesky(convoID: accepted.conversationID) },
        sendBlueskyReply: { _, _ in
          appState.chatManager.errorState = .ownerCannotLeave
          return false
        }
      )
    )
    let secondResult = await concurrentStore.acceptAndReply(item, text: "Hello again")
    guard case .acceptedReplyFailed = secondResult else {
      Issue.record("Expected acceptedReplyFailed, got \(secondResult)")
      return
    }
    #expect(appState.chatManager.errorState == .ownerCannotLeave)
  }

  @Test("Failed encrypted first reply retains text and retries only the send")
  func encryptedFailedSendThenSuccessfulRetryWithoutSecondAccept() async throws {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    let item = makeAcceptAndReplyTestItem(id: "mls:designcrit", origin: .encryptedLegacy(conversationID: "designcrit"))
    var acceptCalls = 0
    var sentMessageIDs: [String] = []
    var shouldThrow = true

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in
          acceptCalls += 1
          return .encrypted(conversationID: accepted.conversationID)
        },
        sendEncryptedReply: { _, messageID, _, _ in
          sentMessageIDs.append(messageID)
          if shouldThrow {
            throw SampleSendError.transportFailed
          }
        }
      )
    )

    let firstResult = await store.acceptAndReply(item, text: "Sounds good!")
    guard case .acceptedReplyFailed(let acceptance, let unsentText, let message) = firstResult else {
      Issue.record("Expected acceptedReplyFailed, got \(firstResult)")
      return
    }
    #expect(acceptance == .encrypted(conversationID: "designcrit"))
    #expect(unsentText == "Sounds good!")
    #expect(!message.isEmpty)
    #expect(acceptCalls == 1)
    #expect(sentMessageIDs.count == 1)
    let firstMessageID = try #require(sentMessageIDs.first)
    #expect(!firstMessageID.isEmpty)
    let retryState = try #require(store.pendingReplyRetry(for: "mls:designcrit"))
    #expect(retryState.unsentText == "Sounds good!")
    #expect(retryState.messageID == firstMessageID)

    shouldThrow = false
    let retryResult = await store.retryAcceptedReply(
      for: .encrypted(conversationID: "designcrit"),
      text: "Sounds good!"
    )
    #expect(retryResult == .accepted(.encrypted(conversationID: "designcrit")))
    #expect(acceptCalls == 1)
    #expect(sentMessageIDs == [firstMessageID, firstMessageID])
    #expect(store.pendingReplyRetries.isEmpty)
  }

  @Test("Two failed replies on the same account preserve the first draft and never accept twice")
  func twoFailedRepliesOnSameAccountPreserveFirstDraftAndNeverAcceptTwice() async throws {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    let itemA = makeAcceptAndReplyTestItem(id: "bsky:alpha", origin: .bluesky(convoID: "alpha"))
    let itemB = makeAcceptAndReplyTestItem(id: "bsky:beta", origin: .bluesky(convoID: "beta"))
    var acceptCounts: [String: Int] = [:]
    var sentPayloads: [(String, String)] = []
    var shouldSucceedSend = false

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in
          acceptCounts[accepted.id, default: 0] += 1
          return .bluesky(convoID: accepted.conversationID)
        },
        sendBlueskyReply: { convoID, text in
          sentPayloads.append((convoID, text))
          return shouldSucceedSend
        }
      )
    )

    guard case .acceptedReplyFailed = await store.acceptAndReply(itemA, text: "Draft for A") else {
      Issue.record("Expected acceptedReplyFailed for A")
      return
    }
    guard case .acceptedReplyFailed = await store.acceptAndReply(itemB, text: "Draft for B") else {
      Issue.record("Expected acceptedReplyFailed for B")
      return
    }

    let retryA = try #require(store.pendingReplyRetry(for: itemA.id))
    let retryB = try #require(store.pendingReplyRetry(for: itemB.id))
    #expect(store.pendingReplyRetries.count == 2)
    #expect(retryA.unsentText == "Draft for A")
    #expect(retryB.unsentText == "Draft for B")
    #expect(MessageRequestRoute.detail(itemA.id).destination(in: store) == .acceptedReplyRetry(retryA))
    #expect(MessageRequestRoute.detail(itemB.id).destination(in: store) == .acceptedReplyRetry(retryB))

    shouldSucceedSend = true
    let retryResultA = await store.retryAcceptedReply(for: .bluesky(convoID: "alpha"), text: retryA.unsentText)
    #expect(retryResultA == .accepted(.bluesky(convoID: "alpha")))
    #expect(acceptCounts[itemA.id] == 1)
    #expect(acceptCounts[itemB.id] == 1)
    #expect(store.pendingReplyRetry(for: itemA.id) == nil)
    #expect(MessageRequestRoute.detail(itemB.id).destination(in: store) == .acceptedReplyRetry(retryB))

    let retryResultB = await store.retryAcceptedReply(for: .bluesky(convoID: "beta"), text: retryB.unsentText)
    #expect(retryResultB == .accepted(.bluesky(convoID: "beta")))
    #expect(acceptCounts[itemA.id] == 1)
    #expect(acceptCounts[itemB.id] == 1)
    #expect(sentPayloads.count == 4)
    #expect(store.pendingReplyRetries.isEmpty)
  }
}

@MainActor
@Suite("Message request accept and reply fencing")
struct MessageRequestAcceptAndReplyFencingTests {
  private let accountDID = "did:plc:selfaccount"
  private let otherAccountDID = "did:plc:otheraccount"

  @Test("Cancellation during reply send returns cancelled without clearing unrelated errors")
  func cancellationDuringReplySendReturnsCancelled() async {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    appState.chatManager.errorState = .customServerUnauthorized
    let item = makeAcceptAndReplyTestItem(id: "mls:designcrit", origin: .encryptedLegacy(conversationID: "designcrit"))

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in .encrypted(conversationID: accepted.conversationID) },
        sendEncryptedReply: { _, _, _, _ in
          throw CancellationError()
        }
      )
    )

    let result = await store.acceptAndReply(item, text: "Hi there")
    #expect(result == .cancelled)
    #expect(store.pendingReplyRetries.isEmpty)
    #expect(appState.chatManager.errorState == .customServerUnauthorized)
  }

  @Test("Account change or invalidation blocks retry in the wrong account")
  func accountChangeAndInvalidationFenceRetry() async {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    appState.chatManager.errorState = .customServerUnauthorized
    let item = makeAcceptAndReplyTestItem(id: "bsky:maya", origin: .bluesky(convoID: "maya"))
    var activeDID = accountDID
    var sendCalls = 0

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { activeDID },
        acceptItem: { accepted in .bluesky(convoID: accepted.conversationID) },
        sendBlueskyReply: { _, _ in
          sendCalls += 1
          return false
        }
      )
    )

    let firstResult = await store.acceptAndReply(item, text: "First reply")
    guard case .acceptedReplyFailed = firstResult else {
      Issue.record("Expected acceptedReplyFailed, got \(firstResult)")
      return
    }
    #expect(sendCalls == 1)
    #expect(store.pendingReplyRetry(for: item.id) != nil)
    #expect(appState.chatManager.errorState == .customServerUnauthorized)

    activeDID = otherAccountDID
    let switchedRetry = await store.retryAcceptedReply(for: .bluesky(convoID: "maya"), text: "First reply")
    #expect(switchedRetry == .cancelled)
    #expect(sendCalls == 1)

    activeDID = accountDID
    store.invalidate()
    #expect(store.pendingReplyRetries.isEmpty)
    let invalidatedRetry = await store.retryAcceptedReply(for: .bluesky(convoID: "maya"), text: "First reply")
    #expect(invalidatedRetry == .cancelled)
    #expect(sendCalls == 1)
  }

  @Test("Account change mid-flight cancels acceptAndReply without sending or clearing unrelated errors")
  func accountChangeMidFlightCancelsReplySend() async {
    let appState = await makeAcceptAndReplyTestAppState(userDID: accountDID)
    appState.chatManager.errorState = .customServerUnauthorized
    let item = makeAcceptAndReplyTestItem(id: "bsky:maya", origin: .bluesky(convoID: "maya"))
    var activeDID = accountDID
    var sendCalls = 0

    let store = LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { activeDID },
        acceptItem: { accepted in
          activeDID = self.otherAccountDID
          return .bluesky(convoID: accepted.conversationID)
        },
        sendBlueskyReply: { _, _ in
          sendCalls += 1
          return true
        }
      )
    )

    let result = await store.acceptAndReply(item, text: "Should not send")
    #expect(result == .cancelled)
    #expect(sendCalls == 0)
    #expect(store.pendingReplyRetries.isEmpty)
    #expect(appState.chatManager.errorState == .customServerUnauthorized)
  }
}

@MainActor
private func makeAcceptAndReplyTestAppState(userDID: String) async -> AppState {
  let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
  return AppState(userDID: userDID, client: client)
}

private func makeAcceptAndReplyTestItem(id: String, origin: MessageRequestOrigin) -> MessageRequestItem {
  MessageRequestItem(
    id: id,
    origin: origin,
    sender: nil,
    participants: [],
    groupTitle: nil,
    memberCount: nil,
    date: nil,
    context: nil,
    preview: .description("Wants to chat"),
    isUnread: false
  )
}
