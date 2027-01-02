import Foundation
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Encrypted-chat push key registration serialization")
@MainActor
struct SignedPushRegistrationCoordinatorTests {
  private enum TestFailure: Error {
    case transientDeliveryFailure
  }

  private struct DeliveryCall: Equatable {
    let pushKey: String
    let enabled: Bool
    let accountDID: String
  }

  private final class FakePushBackend {
    var issuedKeyCounter = 0
    var gatewayCalls: [SignedPushRegistrationCoordinator.KeyInputs] = []
    var deliveryCalls: [DeliveryCall] = []
    var storedWakeKeys: [String: SignedPushRegistrationCoordinator.KeyMaterial] = [:]
    var activeGatewayKeyByAccount: [String: String] = [:]
    var gatewaySuspendGate: CheckedContinuation<Void, Never>?
    var shouldFailNextDelivery = false
    var shouldThrowOnNextDelivery = false

    func makeOperations() -> SignedPushRegistrationCoordinator.Operations {
      SignedPushRegistrationCoordinator.Operations(
        registerKeyOnGateway: { [unowned self] inputs in
          await self.handleGatewayKeyRequest(inputs)
        },
        persistWakeKey: { [unowned self] pushKey, appID, accountDID in
          if let pushKey {
            self.storedWakeKeys[accountDID] = SignedPushRegistrationCoordinator.KeyMaterial(
              gatewayURL: "https://push.catbird.blue",
              appID: appID,
              pushKey: pushKey
            )
          } else {
            self.storedWakeKeys.removeValue(forKey: accountDID)
          }
          return true
        },
        hasPersistedWakeKey: { [unowned self] material, accountDID in
          self.storedWakeKeys[accountDID] == material
        },
        registerOnDeliveryService: { [unowned self] material, enabled, accountDID in
          try self.handleDeliveryRequest(material: material, enabled: enabled, accountDID: accountDID)
        }
      )
    }

    private func handleGatewayKeyRequest(
      _ inputs: SignedPushRegistrationCoordinator.KeyInputs
    ) async -> SignedPushRegistrationCoordinator.KeyMaterial {
      gatewayCalls.append(inputs)
      if let gate = gatewaySuspendGate {
        gatewaySuspendGate = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          gate.resume()
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            continuation.resume()
          }
        }
      }
      issuedKeyCounter += 1
      let pushKey = "push-key-\(issuedKeyCounter)"
      activeGatewayKeyByAccount[inputs.accountDID] = pushKey
      return SignedPushRegistrationCoordinator.KeyMaterial(
        gatewayURL: "https://push.catbird.blue",
        appID: inputs.appID,
        pushKey: pushKey
      )
    }

    private func handleDeliveryRequest(
      material: SignedPushRegistrationCoordinator.KeyMaterial,
      enabled: Bool,
      accountDID: String
    ) throws -> Bool {
      if shouldThrowOnNextDelivery {
        shouldThrowOnNextDelivery = false
        throw TestFailure.transientDeliveryFailure
      }
      if shouldFailNextDelivery {
        shouldFailNextDelivery = false
        return false
      }
      deliveryCalls.append(
        DeliveryCall(pushKey: material.pushKey, enabled: enabled, accountDID: accountDID)
      )
      return true
    }
  }

  private func sampleInputs(
    accountDID: String = "did:plc:alice",
    deviceID: String = "device-1",
    tokenHex: String = "aabbccdd"
  ) -> SignedPushRegistrationCoordinator.KeyInputs {
    SignedPushRegistrationCoordinator.KeyInputs(
      accountDID: accountDID,
      deviceID: deviceID,
      appID: "blue.catbird",
      platform: .value_apns,
      nativeTokenHex: tokenHex
    )
  }

  @Test("Concurrent registrations serialize single-flight and skip duplicate rotation")
  func concurrentRegistrationsSerializeAndCoalesce() async {
    let coordinator = SignedPushRegistrationCoordinator()
    let backend = FakePushBackend()
    let ops = backend.makeOperations()
    let inputs = sampleInputs()

    var firstTask: Task<Bool, Never>?
    await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
      backend.gatewaySuspendGate = entered
      firstTask = Task { @MainActor in
        await coordinator.synchronize(
          resolveTarget: { .init(inputs: inputs, enabled: true) },
          operations: ops
        )
      }
    }

    let secondTask = Task { @MainActor in
      await coordinator.synchronize(
        resolveTarget: { .init(inputs: inputs, enabled: true) },
        operations: ops
      )
    }

    let firstOutcome = await firstTask?.value
    let secondOutcome = await secondTask.value

    #expect(firstOutcome == true)
    #expect(secondOutcome == true)
    #expect(backend.gatewayCalls.count == 1)
    #expect(backend.deliveryCalls.count == 1)
    #expect(backend.storedWakeKeys[inputs.accountDID]?.pushKey == "push-key-1")
    #expect(backend.activeGatewayKeyByAccount[inputs.accountDID] == "push-key-1")
  }

  @Test("Skips redundant rotation when inputs are unchanged and repairs if Keychain lost wake key")
  func skipsUnchangedInputsAndRepairsMissingWakeKey() async {
    let coordinator = SignedPushRegistrationCoordinator()
    let backend = FakePushBackend()
    let ops = backend.makeOperations()
    let inputs = sampleInputs()

    #expect(
      await coordinator.synchronize(
        resolveTarget: { .init(inputs: inputs, enabled: true) },
        operations: ops
      )
    )
    #expect(
      await coordinator.synchronize(
        resolveTarget: { .init(inputs: inputs, enabled: true) },
        operations: ops
      )
    )
    #expect(backend.gatewayCalls.count == 1)
    #expect(backend.deliveryCalls.count == 1)

    // Simulates missing Keychain wake key: next pass must repair and rotate.
    backend.storedWakeKeys.removeAll()
    #expect(
      await coordinator.synchronize(
        resolveTarget: { .init(inputs: inputs, enabled: true) },
        operations: ops
      )
    )
    #expect(backend.gatewayCalls.count == 2)
    #expect(backend.deliveryCalls.count == 2)
    #expect(backend.storedWakeKeys[inputs.accountDID]?.pushKey == "push-key-2")
  }

  @Test("Retries half-completed gateway registrations without rotating the minted key again")
  func retriesHalfCompletedGatewayRegistration() async {
    let coordinator = SignedPushRegistrationCoordinator()
    let backend = FakePushBackend()
    let ops = backend.makeOperations()
    let inputs = sampleInputs()

    backend.shouldFailNextDelivery = true
    let firstAttempt = await coordinator.synchronize(
      resolveTarget: { .init(inputs: inputs, enabled: true) },
      operations: ops
    )
    #expect(!firstAttempt)
    #expect(coordinator.hasPendingGatewayRegistration)
    #expect(backend.gatewayCalls.count == 1)
    #expect(backend.deliveryCalls.isEmpty)
    #expect(backend.storedWakeKeys[inputs.accountDID]?.pushKey == "push-key-1")

    backend.shouldThrowOnNextDelivery = true
    let secondAttempt = await coordinator.synchronize(
      resolveTarget: { .init(inputs: inputs, enabled: true) },
      operations: ops
    )
    #expect(!secondAttempt)
    #expect(coordinator.hasPendingGatewayRegistration)
    #expect(backend.gatewayCalls.count == 1)

    let thirdAttempt = await coordinator.synchronize(
      resolveTarget: { .init(inputs: inputs, enabled: true) },
      operations: ops
    )
    #expect(thirdAttempt)
    #expect(!coordinator.hasPendingGatewayRegistration)
    #expect(backend.gatewayCalls.count == 1)
    #expect(backend.deliveryCalls.count == 1)
    #expect(backend.deliveryCalls.first?.pushKey == "push-key-1")
  }

  @Test("Token rotation during half-completed state discards stale pending key and disables cleanly")
  func tokenRotationDuringPendingAndOrderedDisable() async {
    let coordinator = SignedPushRegistrationCoordinator()
    let backend = FakePushBackend()
    let ops = backend.makeOperations()
    let initial = sampleInputs(tokenHex: "1111")
    let rotated = sampleInputs(tokenHex: "2222")

    backend.shouldFailNextDelivery = true
    #expect(
      !(await coordinator.synchronize(
        resolveTarget: { .init(inputs: initial, enabled: true) },
        operations: ops
      ))
    )
    #expect(backend.gatewayCalls.count == 1)

    #expect(
      await coordinator.synchronize(
        resolveTarget: { .init(inputs: rotated, enabled: true) },
        operations: ops
      )
    )
    #expect(backend.gatewayCalls.count == 2)
    #expect(backend.deliveryCalls.last?.pushKey == "push-key-2")

    // Disabling reuses push-key-2 on mls-ds and removes the wake key without a redundant third rotation.
    #expect(
      await coordinator.synchronize(
        resolveTarget: { .init(inputs: rotated, enabled: false) },
        operations: ops
      )
    )
    #expect(backend.gatewayCalls.count == 2)
    #expect(backend.deliveryCalls.last?.enabled == false)
    #expect(backend.storedWakeKeys[rotated.accountDID] == nil)

    // Subsequent foreground checks with enabled=false remain no-ops.
    #expect(
      await coordinator.synchronize(
        resolveTarget: { .init(inputs: rotated, enabled: false) },
        operations: ops
      )
    )
    #expect(backend.gatewayCalls.count == 2)
    #expect(backend.deliveryCalls.count == 2)
  }
}
