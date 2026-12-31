import Foundation
import Testing

@testable import Catbird

@Suite("Private Report Safety Execution")
struct PrivateReportSafetyExecutionTests {
  private enum StubSafetyError: Error, Equatable {
    case failed
  }

  @MainActor
  @Test("On-demand MLS block opens coordinator and skips direct graph fallback")
  func onDemandMLSBlockUsesCoordinator() async throws {
    var mlsBlockedDIDs: [String] = []
    var checkedGraphBlock = false
    var graphBlockedDIDs: [String] = []

    let blocked = try await AppState.executeAccountBlock(
      did: "did:plc:harasser",
      tryMLSBlock: { did in
        mlsBlockedDIDs.append(did)
        return true
      },
      isBlocking: { _ in
        checkedGraphBlock = true
        return false
      },
      graphBlock: { did in
        graphBlockedDIDs.append(did)
        return true
      }
    )

    #expect(blocked)
    #expect(mlsBlockedDIDs == ["did:plc:harasser"])
    #expect(!checkedGraphBlock)
    #expect(graphBlockedDIDs.isEmpty)
  }

  @MainActor
  @Test("Block fallback publishes ATProto block once when MLS is unavailable")
  func blockFallbackPublishesWhenNotAlreadyBlocked() async throws {
    var graphBlockedDIDs: [String] = []

    let blocked = try await AppState.executeAccountBlock(
      did: "did:plc:harasser",
      tryMLSBlock: { _ in false },
      isBlocking: { _ in false },
      graphBlock: { did in
        graphBlockedDIDs.append(did)
        return true
      }
    )

    #expect(blocked)
    #expect(graphBlockedDIDs == ["did:plc:harasser"])
  }

  @MainActor
  @Test("Block fallback skips duplicate ATProto block when already blocking")
  func blockFallbackSkipsDuplicateBlock() async throws {
    var graphBlockCalled = false

    let blocked = try await AppState.executeAccountBlock(
      did: "did:plc:harasser",
      tryMLSBlock: { _ in false },
      isBlocking: { _ in true },
      graphBlock: { _ in
        graphBlockCalled = true
        return true
      }
    )

    #expect(blocked)
    #expect(!graphBlockCalled)
  }

  @MainActor
  @Test("On-demand MLS block propagates errors without falling back to graph block")
  func onDemandMLSBlockPropagatesErrors() async {
    var graphBlockCalled = false

    await #expect(throws: StubSafetyError.failed) {
      _ = try await AppState.executeAccountBlock(
        did: "did:plc:harasser",
        tryMLSBlock: { _ in throw StubSafetyError.failed },
        isBlocking: { _ in false },
        graphBlock: { _ in
          graphBlockCalled = true
          return true
        }
      )
    }
    #expect(!graphBlockCalled)
  }

  @MainActor
  @Test("Encrypted Circle removal authorizes before removing and refreshes attention")
  func encryptedCircleRemovalAuthorizesAndRefreshesAttention() async {
    var steps: [String] = []

    let outcome = await CircleReportView.executeMemberRemoval(
      CircleReportView.MemberRemovalDependencies(
        isEncrypted: true,
        ensureEncryptedPermission: { steps.append("authorize") },
        removeMember: { steps.append("remove") },
        refreshAttention: { steps.append("attention") },
        authorizationFailureMessage: { _ in "Auth failed" },
        removalFailureMessage: { _ in "Remove failed" }
      )
    )

    #expect(outcome == .removed)
    #expect(steps == ["authorize", "remove", "attention"])
  }

  @MainActor
  @Test("Encrypted Circle removal handles cancellation and account state changes quietly")
  func encryptedCircleRemovalHandlesQuietAbortErrors() async {
    let quietErrors: [Error] = [
      CancellationError(),
      GatewayPermissionError.cancelled,
      GatewayPermissionError.stateChanged
    ]

    for error in quietErrors {
      var removeCalled = false
      var attentionCalled = false

      let outcome = await CircleReportView.executeMemberRemoval(
        CircleReportView.MemberRemovalDependencies(
          isEncrypted: true,
          ensureEncryptedPermission: { throw error },
          removeMember: { removeCalled = true },
          refreshAttention: { attentionCalled = true },
          authorizationFailureMessage: { _ in "Auth failed" },
          removalFailureMessage: { _ in "Remove failed" }
        )
      )

      #expect(outcome == .cancelled)
      #expect(!removeCalled)
      #expect(!attentionCalled)
    }
  }

  @MainActor
  @Test("Encrypted Circle removal surfaces authorization errors without removing")
  func encryptedCircleRemovalSurfacesAuthorizationError() async {
    var removeCalled = false
    var attentionCalled = false

    let outcome = await CircleReportView.executeMemberRemoval(
      CircleReportView.MemberRemovalDependencies(
        isEncrypted: true,
        ensureEncryptedPermission: { throw StubSafetyError.failed },
        removeMember: { removeCalled = true },
        refreshAttention: { attentionCalled = true },
        authorizationFailureMessage: { _ in "Auth failed" },
        removalFailureMessage: { _ in "Remove failed" }
      )
    )

    #expect(outcome == .authorizationFailed("Auth failed"))
    #expect(!removeCalled)
    #expect(!attentionCalled)
  }

  @MainActor
  @Test("Encrypted Circle removal refreshes attention when removal fails after authorization")
  func encryptedCircleRemovalRefreshesAttentionOnRemovalFailure() async {
    var steps: [String] = []

    let outcome = await CircleReportView.executeMemberRemoval(
      CircleReportView.MemberRemovalDependencies(
        isEncrypted: true,
        ensureEncryptedPermission: { steps.append("authorize") },
        removeMember: {
          steps.append("remove")
          throw StubSafetyError.failed
        },
        refreshAttention: { steps.append("attention") },
        authorizationFailureMessage: { _ in "Auth failed" },
        removalFailureMessage: { _ in "Remove failed" }
      )
    )

    #expect(outcome == .removalFailed("Remove failed"))
    #expect(steps == ["authorize", "remove", "attention"])
  }

  @MainActor
  @Test("Standard Circle removal skips encrypted permission check and attention refresh")
  func standardCircleRemovalSkipsEncryptionGuards() async {
    var steps: [String] = []

    let outcome = await CircleReportView.executeMemberRemoval(
      CircleReportView.MemberRemovalDependencies(
        isEncrypted: false,
        ensureEncryptedPermission: { steps.append("authorize") },
        removeMember: { steps.append("remove") },
        refreshAttention: { steps.append("attention") },
        authorizationFailureMessage: { _ in "Auth failed" },
        removalFailureMessage: { _ in "Remove failed" }
      )
    )

    #expect(outcome == .removed)
    #expect(steps == ["remove"])
  }
}
