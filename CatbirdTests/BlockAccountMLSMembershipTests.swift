import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

@Suite("BlockAccountMLSMembershipVerifier")
struct BlockAccountMLSMembershipTests {
  private func makeConversation(id: String, title: String? = nil) -> MLSConversationModel {
    MLSConversationModel(
      conversationID: id,
      currentUserDID: "did:plc:viewer",
      groupID: Data(id.utf8),
      title: title
    )
  }

  @Test func formerSenderWhoLeftIsExcludedFromBatchAndPreselection() {
    let formerChat = makeConversation(id: "mls-former", title: "Old Group")
    let result = BlockAccountMLSMembershipVerifier.reconcile(
      candidates: [formerChat],
      targetDID: "did:plc:alice",
      membersByConversationID: [
        "mls-former": ["did:plc:viewer#device-1", "did:plc:bob#device-1"]
      ]
    )

    #expect(result.conversations.isEmpty)
    #expect(result.verifiedConversationIDs.isEmpty)
    #expect(result.preselectedConversationIDs.isEmpty)
    #expect(result.unverifiedConversationIDs.isEmpty)
    #expect(!result.isVerificationUnavailable)
  }

  @Test func failedMembershipLookupLeavesConversationUnselectedAndUnavailable() {
    let verifiedChat = makeConversation(id: "mls-verified", title: "Active Group")
    let failedChat = makeConversation(id: "mls-failed", title: "Unverified Group")

    let result = BlockAccountMLSMembershipVerifier.reconcile(
      candidates: [verifiedChat, failedChat],
      targetDID: "did:plc:alice",
      membersByConversationID: [
        "mls-verified": ["did:plc:viewer", "did:plc:alice"]
      ]
    )

    #expect(result.conversations.map(\.conversationID) == ["mls-verified", "mls-failed"])
    #expect(result.verifiedConversationIDs == ["mls-verified"])
    #expect(result.preselectedConversationIDs == ["mls-verified"])
    #expect(result.unverifiedConversationIDs == ["mls-failed"])
    #expect(result.membershipStates["mls-verified"] == .verified(memberCount: 2))
    #expect(result.membershipStates["mls-failed"] == .verificationUnavailable)
    #expect(result.verifiedMemberCounts == ["mls-verified": 2])
    #expect(result.isVerificationUnavailable)
  }

  @Test func unavailableCoordinatorLeavesAllCandidatesUnselected() {
    let chat = makeConversation(id: "mls-1", title: "Secret Chat")

    let result = BlockAccountMLSMembershipVerifier.reconcile(
      candidates: [chat],
      targetDID: "did:plc:alice",
      membersByConversationID: nil
    )

    #expect(result.conversations.map(\.conversationID) == ["mls-1"])
    #expect(result.verifiedConversationIDs.isEmpty)
    #expect(result.preselectedConversationIDs.isEmpty)
    #expect(result.unverifiedConversationIDs == ["mls-1"])
    #expect(result.membershipStates["mls-1"] == .verificationUnavailable)
    #expect(result.isVerificationUnavailable)
  }

  @Test func deviceQualifiedMemberIDVerifiesTargetAndDeduplicatesCount() {
    let chat = makeConversation(id: "mls-device", title: "Multi-Device Chat")

    let result = BlockAccountMLSMembershipVerifier.reconcile(
      candidates: [chat],
      targetDID: "did:plc:alice",
      membersByConversationID: [
        "mls-device": [
          "DID:PLC:ALICE#iphone-1",
          "did:plc:alice#ipad-2",
          "did:plc:viewer#mac-1"
        ]
      ]
    )

    #expect(result.conversations.map(\.conversationID) == ["mls-device"])
    #expect(result.verifiedConversationIDs == ["mls-device"])
    #expect(result.preselectedConversationIDs == ["mls-device"])
    #expect(result.unverifiedConversationIDs.isEmpty)
    #expect(result.verifiedMemberCounts["mls-device"] == 2)
    #expect(!result.isVerificationUnavailable)
  }

  @Test func suppliedConversationsPathVerifiesMembershipWithoutRefetching() async {
    let activeChat = makeConversation(id: "mls-active", title: "Active")
    let leftChat = makeConversation(id: "mls-left", title: "Left")
    let failedChat = makeConversation(id: "mls-failed", title: "Failed")

    var fetchAffectedCalls = 0
    var fetchedMemberIDs: [[String]] = []

    let result = await BlockAccountMLSMembershipVerifier.resolveAndVerify(
      suppliedConversations: [activeChat, leftChat, failedChat],
      providedCount: nil,
      targetDID: "did:plc:alice",
      fetchAffectedConversations: {
        fetchAffectedCalls += 1
        return []
      },
      fetchMembersBatch: { ids in
        fetchedMemberIDs.append(ids)
        return [
          "mls-active": ["did:plc:alice#device-1", "did:plc:viewer"],
          "mls-left": ["did:plc:viewer", "did:plc:bob"]
        ]
      }
    )

    #expect(fetchAffectedCalls == 0)
    #expect(fetchedMemberIDs == [["mls-active", "mls-left", "mls-failed"]])
    #expect(result.conversations.map(\.conversationID) == ["mls-active", "mls-failed"])
    #expect(result.preselectedConversationIDs == ["mls-active"])
    #expect(result.unverifiedConversationIDs == ["mls-failed"])
    #expect(result.isVerificationUnavailable)
  }

  @Test func fetchedConversationsPathVerifiesMembershipAndFiltersFormerSender() async {
    let activeChat = makeConversation(id: "mls-active", title: "Active")
    let leftChat = makeConversation(id: "mls-left", title: "Left")

    var fetchedMemberIDs: [[String]] = []
    let result = await BlockAccountMLSMembershipVerifier.resolveAndVerify(
      suppliedConversations: nil,
      providedCount: 2,
      targetDID: "did:plc:alice",
      fetchAffectedConversations: { [activeChat, leftChat] },
      fetchMembersBatch: { ids in
        fetchedMemberIDs.append(ids)
        return [
          "mls-active": ["did:plc:alice#device-9", "did:plc:viewer"],
          "mls-left": ["did:plc:viewer"]
        ]
      }
    )

    #expect(fetchedMemberIDs == [["mls-active", "mls-left"]])
    #expect(result.conversations.map(\.conversationID) == ["mls-active"])
    #expect(result.preselectedConversationIDs == ["mls-active"])
    #expect(result.unverifiedConversationIDs.isEmpty)
    #expect(!result.isVerificationUnavailable)
  }

  @Test func fetchedPathMarksVerificationUnavailableWhenBlockCoordinatorMissing() async {
    let result = await BlockAccountMLSMembershipVerifier.resolveAndVerify(
      suppliedConversations: nil,
      providedCount: 2,
      targetDID: "did:plc:alice",
      fetchAffectedConversations: { nil },
      fetchMembersBatch: { _ in [:] }
    )

    #expect(result.conversations.isEmpty)
    #expect(result.preselectedConversationIDs.isEmpty)
    #expect(result.isVerificationUnavailable)
  }
}
