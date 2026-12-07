import CatbirdMLSCore
import Testing
@testable import Catbird

/// The text typed for a new one-to-one encrypted chat travels inside the request. It is
/// never sent as a second message while the request is waiting.
@Suite("MLS Direct Chat Start Tests")
struct MLSDirectChatStartTests {
  private typealias Start = MLSDirectChatStart

  @Test("A new request that carries the typed text needs nothing more sent")
  func newRequestCarriesTheText() {
    let plan = Start.plan(
      typedText: "Hello there",
      request: .init(consent: "outgoingPending", openingText: "Hello there"))
    #expect(plan == .carriedByRequest)
  }

  @Test("Surrounding whitespace does not make the carried text different")
  func whitespaceIsIgnored() {
    let plan = Start.plan(
      typedText: "  Hello there\n",
      request: .init(consent: "outgoingPending", openingText: "Hello there"))
    #expect(plan == .carriedByRequest)
  }

  @Test("An earlier waiting request with other text is reported, not sent into")
  func earlierRequestWithOtherText() {
    let plan = Start.plan(
      typedText: "Are you around?",
      request: .init(consent: "outgoingPending", openingText: "Hello there"))
    #expect(plan == .earlierRequestWaiting)
    #expect(Start.Delivery.earlierRequestWaiting.delivered == false)
    #expect(Start.Delivery.earlierRequestWaiting.notice != nil)
  }

  @Test("A waiting request whose text cannot be read is not assumed to carry the typed text")
  func unreadableOpening() {
    let plan = Start.plan(
      typedText: "Hello there",
      request: .init(consent: "outgoingPending", openingText: nil))
    #expect(plan == .earlierRequestWaiting)
  }

  @Test("Their request waiting for your answer is reported, not sent into")
  func theirRequestWaiting() {
    let plan = Start.plan(
      typedText: "Hello there",
      request: .init(consent: "incomingPending", openingText: "Hi"))
    #expect(plan == .theirRequestWaiting)
    #expect(Start.Delivery.theirRequestWaiting.notice != nil)
  }

  @Test("An accepted request, or a chat with no request, gets the text as a message")
  func openChatGetsAMessage() {
    #expect(Start.plan(typedText: "Hello", request: nil) == .sendMessage)
    #expect(
      Start.plan(typedText: "Hello", request: .init(consent: "accepted", openingText: "Earlier"))
        == .sendMessage)
  }

  @Test("Delivered outcomes carry no notice")
  func deliveredOutcomesHaveNoNotice() {
    #expect(Start.Delivery.sentWithRequest.delivered)
    #expect(Start.Delivery.sentAsMessage.delivered)
    #expect(Start.Delivery.sentWithRequest.notice == nil)
    #expect(Start.Delivery.sentAsMessage.notice == nil)
  }

  @Test("ExistingDirect error detection and direct conversation lookup prefer active requests and untitled 1:1 chats")
  func existingDirectErrorAndCandidateSelection() {
    #expect(Start.isExistingDirectError(MlsError.InvalidState(message: "Invalid state: ExistingDirect")))
    #expect(!Start.isExistingDirectError(MlsError.InvalidState(message: "Invalid state: StaleCoordinates")))

    let selfDID = "did:plc:selfdirectuser0000000001"
    let peerDID = "did:plc:peerdirectuser0000000002"
    let otherDID = "did:plc:thirdgroupuser0000000003"

    let groupWithPeer = Start.DirectConversationCandidate(
      conversationID: "group-3-party",
      title: "Team Chat",
      updatedAtMs: 500,
      memberDIDs: [selfDID, peerDID, otherDID]
    )
    let namedTwoPersonGroup = Start.DirectConversationCandidate(
      conversationID: "named-2-person",
      title: "Project Alpha",
      updatedAtMs: 400,
      memberDIDs: [selfDID, peerDID]
    )
    let untitledDirect = Start.DirectConversationCandidate(
      conversationID: "direct-1-to-1",
      title: nil,
      updatedAtMs: 300,
      memberDIDs: ["\(selfDID)#dev-1", "\(peerDID)#dev-2"]
    )
    let removedDirect = Start.DirectConversationCandidate(
      conversationID: "removed-direct",
      title: nil,
      updatedAtMs: 900,
      memberDIDs: [peerDID]
    )

    // Untitled 1:1 where self is still a member beats 3-party group, named 2-person group, and removed chat.
    let matched = Start.findExistingDirectConversationID(
      recipientDID: peerDID,
      currentUserDID: selfDID,
      requests: [],
      conversations: [groupWithPeer, namedTwoPersonGroup, untitledDirect, removedDirect]
    )
    #expect(matched == "direct-1-to-1")

    // Active pending request takes priority over older conversations, while declined requests are ignored.
    let declinedReq = CatbirdMLSCore.RequestRow(
      requestId: "req-declined",
      conversationId: "convo-declined",
      senderDid: selfDID,
      recipientDid: peerDID,
      consent: "declined",
      firstMessageId: nil,
      firstMessageArchived: false,
      payloadJson: "{}",
      expiresAtMs: 0,
      updatedAtMs: 1000
    )
    let activeReq = CatbirdMLSCore.RequestRow(
      requestId: "req-active",
      conversationId: "convo-pending",
      senderDid: peerDID,
      recipientDid: selfDID,
      consent: "incomingPending",
      firstMessageId: nil,
      firstMessageArchived: false,
      payloadJson: "{}",
      expiresAtMs: 0,
      updatedAtMs: 600
    )
    let matchedReq = Start.findExistingDirectConversationID(
      recipientDID: peerDID,
      currentUserDID: selfDID,
      requests: [declinedReq, activeReq],
      conversations: [untitledDirect]
    )
    #expect(matchedReq == "convo-pending")
  }
}
