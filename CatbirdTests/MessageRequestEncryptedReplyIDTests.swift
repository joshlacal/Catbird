import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Encrypted message request reply IDs")
struct MessageRequestEncryptedReplyIDTests {
  private enum SampleSendError: Error {
    case timedOut
  }

  private final class Recorder {
    var acceptCalls = 0
    var attempts: [(messageID: String, text: String)] = []
    var shouldFail = true
  }

  private let accountDID = "did:plc:selfaccount"

  @Test("Unchanged encrypted retry reuses the same message ID across attempts")
  func unchangedRetryReusesMessageID() async throws {
    let recorder = Recorder()
    let store = await makeStore(recorder: recorder)
    let item = makeEncryptedReplyIDTestItem(id: "mls:designcrit", conversationID: "designcrit")
    let acceptance = MessageRequestAcceptance.encrypted(conversationID: "designcrit")

    guard case .acceptedReplyFailed = await store.acceptAndReply(item, text: "Sounds good!") else {
      Issue.record("Expected initial encrypted reply to fail")
      return
    }
    let firstID = try #require(recorder.attempts.first?.messageID)
    #expect(!firstID.isEmpty)
    #expect(store.pendingReplyRetry(for: item.id)?.messageID == firstID)

    // Retry unchanged (with surrounding whitespace that trims to the same text) and fail again.
    let secondResult = await store.retryAcceptedReply(for: acceptance, text: "  Sounds good!  ")
    guard case .acceptedReplyFailed = secondResult else {
      Issue.record("Expected second encrypted reply attempt to fail")
      return
    }
    #expect(recorder.attempts.count == 2)
    #expect(recorder.attempts[1].messageID == firstID)
    #expect(store.pendingReplyRetry(for: item.id)?.messageID == firstID)

    recorder.shouldFail = false
    let finalResult = await store.retryAcceptedReply(for: acceptance, text: "Sounds good!")
    #expect(finalResult == .accepted(acceptance))
    #expect(recorder.acceptCalls == 1)
    #expect(recorder.attempts.map(\.messageID) == [firstID, firstID, firstID])
    #expect(store.pendingReplyRetries.isEmpty)
  }

  @Test("Edited encrypted retry generates a new message ID and reuses it on unchanged retry")
  func editedRetryGetsNewMessageID() async throws {
    let recorder = Recorder()
    let store = await makeStore(recorder: recorder)
    let item = makeEncryptedReplyIDTestItem(id: "mls:designcrit", conversationID: "designcrit")
    let acceptance = MessageRequestAcceptance.encrypted(conversationID: "designcrit")

    guard case .acceptedReplyFailed = await store.acceptAndReply(item, text: "Sounds good!") else {
      Issue.record("Expected initial encrypted reply to fail")
      return
    }
    let firstID = try #require(recorder.attempts.first?.messageID)
    #expect(store.pendingReplyRetry(for: item.id)?.messageID == firstID)

    // Edit the text and retry: must get a brand-new message ID.
    let editedResult = await store.retryAcceptedReply(for: acceptance, text: "Actually, tomorrow works better")
    guard case .acceptedReplyFailed = editedResult else {
      Issue.record("Expected edited encrypted reply attempt to fail")
      return
    }
    #expect(recorder.attempts.count == 2)
    let editedID = recorder.attempts[1].messageID
    #expect(!editedID.isEmpty)
    #expect(editedID != firstID)
    #expect(recorder.attempts[1].text == "Actually, tomorrow works better")
    let updatedRetry = try #require(store.pendingReplyRetry(for: item.id))
    #expect(updatedRetry.unsentText == "Actually, tomorrow works better")
    #expect(updatedRetry.messageID == editedID)

    // Retrying the edited text unchanged reuses the new ID.
    recorder.shouldFail = false
    let finalResult = await store.retryAcceptedReply(for: acceptance, text: "Actually, tomorrow works better")
    #expect(finalResult == .accepted(acceptance))
    #expect(recorder.acceptCalls == 1)
    #expect(recorder.attempts.count == 3)
    #expect(recorder.attempts[2].messageID == editedID)
    #expect(store.pendingReplyRetries.isEmpty)
  }

  private func makeStore(recorder: Recorder) async -> LiveMessageRequestsStore {
    let appState = await makeEncryptedReplyIDTestAppState(userDID: accountDID)
    return LiveMessageRequestsStore(
      appState: appState,
      replyHooks: .init(
        currentAccountDID: { self.accountDID },
        acceptItem: { accepted in
          recorder.acceptCalls += 1
          return .encrypted(conversationID: accepted.conversationID)
        },
        sendEncryptedReply: { _, messageID, text, _ in
          recorder.attempts.append((messageID: messageID, text: text))
          if recorder.shouldFail {
            throw SampleSendError.timedOut
          }
        }
      )
    )
  }
}

@MainActor
private func makeEncryptedReplyIDTestAppState(userDID: String) async -> AppState {
  let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
  return AppState(userDID: userDID, client: client)
}

private func makeEncryptedReplyIDTestItem(id: String, conversationID: String) -> MessageRequestItem {
  MessageRequestItem(
    id: id,
    origin: .encryptedLegacy(conversationID: conversationID),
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
