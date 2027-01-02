import Foundation
import OSLog
import PetrelCatbird

/// Serializes encrypted-chat push key rotation (`nest` `blue.catbird.push.registerKey`) and
/// delivery-service binding (`mls-ds` `blue.catbird.chat.registerPushGateway`).
///
/// Every `registerKey` call mints a fresh `pushKey` and retires the previous one on `nest`.
/// Single-flight execution prevents concurrent calls from overwriting Keychain or `mls-ds` with
/// an already-retired key, skips redundant rotations when nothing changed, and finishes
/// half-completed gateway registrations without rotating the minted key a second time.
@MainActor
final class SignedPushRegistrationCoordinator {
  struct KeyInputs: Equatable, Sendable {
    let accountDID: String
    let deviceID: String
    let appID: String
    let platform: BlueCatbirdPushRegisterKey.InputPlatform
    let nativeTokenHex: String
  }

  struct KeyMaterial: Equatable, Sendable {
    let gatewayURL: String
    let appID: String
    let pushKey: String
  }

  struct Target: Equatable, Sendable {
    let inputs: KeyInputs
    let enabled: Bool
  }

  struct Operations {
    let registerKeyOnGateway: @MainActor (KeyInputs) async throws -> KeyMaterial?
    let persistWakeKey: @MainActor (String?, String, String) -> Bool
    let hasPersistedWakeKey: @MainActor (KeyMaterial, String) -> Bool
    let registerOnDeliveryService: @MainActor (KeyMaterial, Bool, String) async throws -> Bool
  }

  private struct CompletedRegistration: Equatable {
    let inputs: KeyInputs
    let enabled: Bool
    let activeMaterial: KeyMaterial?
  }

  private struct PendingGatewayRegistration: Equatable {
    let inputs: KeyInputs
    let material: KeyMaterial
    var wakeKeyPersisted: Bool
  }

  private struct ResolvedMaterial {
    let material: KeyMaterial
    let reusedExistingActiveKey: Bool
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "Notifications")
  private var completed: CompletedRegistration?
  private var pendingGateway: PendingGatewayRegistration?
  private var tailTask: Task<Void, Never>?
  private var generation: UInt64 = 0

  nonisolated init() {}

  // periphery:ignore - used by the registration tests.
  var hasPendingGatewayRegistration: Bool {
    pendingGateway != nil
  }

  func reset() {
    generation &+= 1
    completed = nil
    pendingGateway = nil
    tailTask = nil
  }

  @discardableResult
  func synchronize(
    resolveTarget: @MainActor @escaping () async -> Target?,
    operations: Operations
  ) async -> Bool {
    let previousTask = tailTask
    let capturedGeneration = generation
    var outcome = false

    let stepTask = Task { @MainActor [weak self] in
      if let previousTask {
        await previousTask.value
      }
      guard let self, !Task.isCancelled, self.generation == capturedGeneration else { return }
      outcome = await self.performStep(
        capturedGeneration: capturedGeneration,
        resolveTarget: resolveTarget,
        operations: operations
      )
    }

    tailTask = Task { @MainActor in
      await stepTask.value
    }

    return await withTaskCancellationHandler {
      await stepTask.value
      return outcome
    } onCancel: {
      stepTask.cancel()
    }
  }

  private func performStep(
    capturedGeneration: UInt64,
    resolveTarget: @MainActor () async -> Target?,
    operations: Operations
  ) async -> Bool {
    guard let target = await resolveTarget(),
      !Task.isCancelled,
      generation == capturedGeneration
    else {
      return false
    }

    if shouldSkipRotation(for: target, operations: operations) {
      logger.debug("Skipping redundant encrypted-chat push registration (enabled=\(target.enabled))")
      return true
    }

    guard
      let resolved = await acquireKeyMaterial(
        for: target,
        capturedGeneration: capturedGeneration,
        operations: operations
      ),
      !Task.isCancelled,
      generation == capturedGeneration,
      persistWakeKeyBeforeDeliveryIfNeeded(
        for: target,
        material: resolved.material,
        operations: operations
      )
    else {
      return false
    }

    return await deliverAndFinalize(
      for: target,
      resolved: resolved,
      capturedGeneration: capturedGeneration,
      operations: operations
    )
  }

  private func acquireKeyMaterial(
    for target: Target,
    capturedGeneration: UInt64,
    operations: Operations
  ) async -> ResolvedMaterial? {
    do {
      return try await resolveKeyMaterial(
        for: target,
        capturedGeneration: capturedGeneration,
        operations: operations
      )
    } catch {
      if generation == capturedGeneration {
        logger.warning("Push gateway key registration deferred: \(error.localizedDescription)")
      }
      return nil
    }
  }

  private func persistWakeKeyBeforeDeliveryIfNeeded(
    for target: Target,
    material: KeyMaterial,
    operations: Operations
  ) -> Bool {
    guard target.enabled, pendingGateway?.wakeKeyPersisted != true else {
      return true
    }
    let persisted = operations.persistWakeKey(
      material.pushKey,
      material.appID,
      target.inputs.accountDID
    )
    if persisted {
      pendingGateway?.wakeKeyPersisted = true
    }
    return persisted
  }

  private func deliverAndFinalize(
    for target: Target,
    resolved: ResolvedMaterial,
    capturedGeneration: UInt64,
    operations: Operations
  ) async -> Bool {
    do {
      let registered = try await operations.registerOnDeliveryService(
        resolved.material,
        target.enabled,
        target.inputs.accountDID
      )
      guard registered, generation == capturedGeneration else { return false }
    } catch {
      if generation == capturedGeneration {
        logger.warning("Push delivery gateway registration deferred: \(error.localizedDescription)")
      }
      return false
    }

    if !target.enabled,
      !operations.persistWakeKey(nil, resolved.material.appID, target.inputs.accountDID)
    {
      if resolved.reusedExistingActiveKey {
        completed = nil
        pendingGateway = PendingGatewayRegistration(
          inputs: target.inputs,
          material: resolved.material,
          wakeKeyPersisted: true
        )
      }
      return false
    }

    pendingGateway = nil
    completed = CompletedRegistration(
      inputs: target.inputs,
      enabled: target.enabled,
      activeMaterial: target.enabled ? resolved.material : nil
    )
    return true
  }

  private func shouldSkipRotation(for target: Target, operations: Operations) -> Bool {
    guard pendingGateway == nil,
      let completed,
      completed.inputs == target.inputs,
      completed.enabled == target.enabled
    else {
      return false
    }
    if !target.enabled {
      return true
    }
    guard let activeMaterial = completed.activeMaterial else {
      return false
    }
    return operations.hasPersistedWakeKey(activeMaterial, target.inputs.accountDID)
  }

  private func resolveKeyMaterial(
    for target: Target,
    capturedGeneration: UInt64,
    operations: Operations
  ) async throws -> ResolvedMaterial? {
    if let pending = pendingGateway, pending.inputs == target.inputs {
      return ResolvedMaterial(material: pending.material, reusedExistingActiveKey: false)
    }

    if !target.enabled,
      pendingGateway == nil,
      let completed,
      completed.inputs == target.inputs,
      completed.enabled,
      let activeMaterial = completed.activeMaterial
    {
      return ResolvedMaterial(material: activeMaterial, reusedExistingActiveKey: true)
    }

    pendingGateway = nil
    guard let freshMaterial = try await operations.registerKeyOnGateway(target.inputs) else {
      return nil
    }
    // `nest` retired any previously issued key as soon as `registerKey` succeeded; keep
    // `freshMaterial` staged even if this task is cancelled before `mls-ds` completes.
    if generation == capturedGeneration {
      completed = nil
      pendingGateway = PendingGatewayRegistration(
        inputs: target.inputs,
        material: freshMaterial,
        wakeKeyPersisted: false
      )
    }
    return ResolvedMaterial(material: freshMaterial, reusedExistingActiveKey: false)
  }
}
