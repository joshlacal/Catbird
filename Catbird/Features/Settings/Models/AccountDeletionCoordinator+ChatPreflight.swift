import CatbirdMLS
import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftData

extension AccountDeletionCoordinator {
  private static let remoteChatDeviceCollection = "blue.catbird.chat.device"
  private static let remoteMailboxKeysCollection = "blue.catbird.labyrinth.mailboxKeys"

  struct HostedDeletionPreflightDecision: Sendable {
    let requiresRemoteErasure: Bool
    let resolvedPreflight: AccountDeletionChatPreflightState?

    func ensureAllowedForRemoteErasure() throws {
      if resolvedPreflight == .requiresDeviceApproval || resolvedPreflight == .verificationUnavailable {
        throw AccountErasureRecoveryRequired()
      }
    }
  }

  /// Classifies an account's Encrypted Chat enrollment status without initializing
  /// `MLSClientCoordinator`, opening SQLCipher storage, enabling Encrypted Chat, or
  /// publishing device key records.
  ///
  /// Offline, network, server, or missing-session lookup failures always classify as
  /// `.verificationUnavailable` (never `.notEnrolled`) so enrolled accounts remain fail-closed.
  static func resolveChatEnrollmentPreflight(
    forDID did: String,
    storageRoot: URL? = nil,
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    experimentalSettings: ExperimentalSettings = .shared,
    hasLocalMLSArtifactsCheck: ((String, URL?) -> Bool)? = nil,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)? = nil
  ) async -> AccountDeletionChatPreflightState {
    guard !did.isEmpty else { return .verificationUnavailable }

    let resolvedAppState = erasureAppState(for: did, override: appStateOverride)
    if let coordinatorResult = await resolveOpenCoordinatorPreflight(
      coordinatorOverride: coordinatorOverride,
      resolvedAppState: resolvedAppState
    ) {
      return coordinatorResult
    }

    let hasLocalArtifacts =
      hasLocalMLSArtifactsCheck?(did, storageRoot)
      ?? hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot)
    let hasRecordedEnrollment = experimentalSettings.hasRecordedMLSEnrollment(for: did)

    if hasLocalArtifacts && hasRecordedEnrollment {
      return .approvedOnThisDevice
    }
    if hasLocalArtifacts || hasRecordedEnrollment {
      return .requiresDeviceApproval
    }

    return await resolveRemoteEnrollmentPreflight(
      forDID: did,
      resolvedAppState: resolvedAppState,
      clientOverride: clientOverride,
      remoteDeviceCountLookup: remoteDeviceCountLookup
    )
  }

  /// Resolves whether hosted account deletion requires remote Labyrinth erasure.
  static func resolveHostedDeletionPreflight(
    forDID did: String,
    storageRoot: URL? = nil,
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    chatPreflightState: AccountDeletionChatPreflightState? = nil,
    experimentalSettings: ExperimentalSettings = .shared,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)? = nil,
    hasMintOverride: Bool = false,
    hasRemoteErasureOverride: Bool = false
  ) async -> HostedDeletionPreflightDecision {
    let hasExplicitRemoteOverride = hasMintOverride || hasRemoteErasureOverride || coordinatorOverride != nil
    let hasLocalArtifacts = hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot)
    let hasRecordedEnrollment = experimentalSettings.hasRecordedMLSEnrollment(for: did)
    let resolvedPreflight: AccountDeletionChatPreflightState?

    if hasExplicitRemoteOverride {
      resolvedPreflight = nil
    } else if let chatPreflightState, !hasLocalArtifacts, !hasRecordedEnrollment {
      resolvedPreflight = chatPreflightState
    } else {
      resolvedPreflight = await resolveChatEnrollmentPreflight(
        forDID: did,
        storageRoot: storageRoot,
        appStateOverride: appStateOverride,
        clientOverride: clientOverride,
        coordinatorOverride: coordinatorOverride,
        experimentalSettings: experimentalSettings,
        remoteDeviceCountLookup: remoteDeviceCountLookup
      )
    }

    let requiresRemoteErasure =
      hasExplicitRemoteOverride
      || hasLocalArtifacts
      || hasRecordedEnrollment
      || resolvedPreflight != .notEnrolled

    return HostedDeletionPreflightDecision(
      requiresRemoteErasure: requiresRemoteErasure,
      resolvedPreflight: resolvedPreflight
    )
  }

  struct PreparedHostedDeletionRemoteErasure {
    let capability: LabyrinthErasureCapability
    let coordinator: MLSClientCoordinator?
    let isTransient: Bool
  }

  /// Prepares the remote Labyrinth erasure capability for hosted account deletion.
  static func prepareHostedDeletionRemoteErasure(
    forDID did: String,
    preflightDecision: HostedDeletionPreflightDecision,
    storageRoot: URL? = nil,
    keystore: any PlatformKeyStore = KeychainPlatformKeyStore(),
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    mintRemoteErasureCapability: (@MainActor @Sendable (String) async throws -> LabyrinthErasureCapability)? = nil,
    hasRemoteErasureOverride: Bool = false
  ) async throws -> PreparedHostedDeletionRemoteErasure {
    if let mintRemoteErasureCapability {
      return PreparedHostedDeletionRemoteErasure(
        capability: try await mintRemoteErasureCapability(did),
        coordinator: nil,
        isTransient: false
      )
    }
    if hasRemoteErasureOverride {
      let overrideCapability = LabyrinthErasureCapability(
        accountDid: did,
        capabilityToken: "override-erasure-capability",
        deliveryServiceEndpoint: MLSEnvironment.production.endpointURL,
        deliveryServiceDid: MLSEnvironment.production.bareServiceDID,
        expiresAt: Date().addingTimeInterval(300),
        kind: .deliveryServiceCapability
      )
      return PreparedHostedDeletionRemoteErasure(
        capability: overrideCapability,
        coordinator: nil,
        isTransient: false
      )
    }
    try preflightDecision.ensureAllowedForRemoteErasure()
    let (coordinator, isTransient) = try await resolveCoordinatorForErasure(
      forDID: did,
      storageRoot: storageRoot,
      keystore: keystore,
      appStateOverride: appStateOverride,
      clientOverride: clientOverride,
      coordinatorOverride: coordinatorOverride
    )
    let capability = try await mintCapabilityWithApprovedDevice(coordinator)
    return PreparedHostedDeletionRemoteErasure(
      capability: capability,
      coordinator: coordinator,
      isTransient: isTransient
    )
  }

  /// Closes any active MLS coordinator and wipes remaining local Catbird data after PDS deletion.
  static func finishHostedDeletionLocalErasure(
    forDID did: String,
    storageRoot: URL? = nil,
    keystore: any PlatformKeyStore = KeychainPlatformKeyStore(),
    circleKeychain: any CircleKeychain = SystemCircleKeychain(),
    modelContext: ModelContext? = nil,
    appStateOverride: AppState? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    resolvedCoordinator: MLSClientCoordinator? = nil,
    localErasureOverride: (@MainActor @Sendable (String) async throws -> Void)? = nil
  ) async throws {
    let state = erasureAppState(for: did, override: appStateOverride)
    if let coordinator = coordinatorOverride ?? resolvedCoordinator ?? state?.mlsCoordinator {
      await coordinator.close()
    }
    if let localErasureOverride {
      try await localErasureOverride(did)
    } else {
      try await eraseCatbirdData(
        forDID: did,
        storageRoot: storageRoot,
        keystore: keystore,
        circleKeychain: circleKeychain,
        modelContext: modelContext,
        skipRemoteMLSErasure: true
      )
    }
  }

  /// Checks whether Labyrinth erasure can be skipped for a verified unenrolled account.
  static func shouldSkipLabyrinthErasure(
    forDID did: String,
    storageRoot: URL? = nil,
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    chatPreflightState: AccountDeletionChatPreflightState? = nil,
    experimentalSettings: ExperimentalSettings = .shared,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)? = nil
  ) async throws -> Bool {
    let hasLocalArtifacts = hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot)
    let hasRecordedEnrollment = experimentalSettings.hasRecordedMLSEnrollment(for: did)
    guard !hasLocalArtifacts && !hasRecordedEnrollment else {
      return false
    }

    let resolvedPreflight: AccountDeletionChatPreflightState
    if let chatPreflightState {
      resolvedPreflight = chatPreflightState
    } else {
      resolvedPreflight = await resolveChatEnrollmentPreflight(
        forDID: did,
        storageRoot: storageRoot,
        appStateOverride: appStateOverride,
        clientOverride: clientOverride,
        coordinatorOverride: coordinatorOverride,
        experimentalSettings: experimentalSettings,
        remoteDeviceCountLookup: remoteDeviceCountLookup
      )
    }

    switch resolvedPreflight {
    case .notEnrolled:
      logger.info("🗑️ Verified no local or remote Encrypted Chat enrollment; skipping Labyrinth erasure")
      return true
    case .requiresDeviceApproval, .verificationUnavailable:
      throw AccountErasureRecoveryRequired()
    case .approvedOnThisDevice:
      return false
    }
  }

  private static func resolveOpenCoordinatorPreflight(
    coordinatorOverride: MLSClientCoordinator?,
    resolvedAppState: AppState?
  ) async -> AccountDeletionChatPreflightState? {
    var existingCoordinator = coordinatorOverride ?? resolvedAppState?.mlsCoordinator
    if existingCoordinator?.isClosedForSession == true {
      existingCoordinator = nil
    }
    guard let coordinator = existingCoordinator, !coordinator.isHandleClosed else {
      return nil
    }
    do {
      let isPending = try await coordinator.isDevicePendingApproval()
      return isPending ? .requiresDeviceApproval : .approvedOnThisDevice
    } catch {
      logger.warning(
        "Chat preflight could not verify coordinator approval state: \(error.localizedDescription)"
      )
      return .verificationUnavailable
    }
  }

  private static func resolveRemoteEnrollmentPreflight(
    forDID did: String,
    resolvedAppState: AppState?,
    clientOverride: ATProtoClient?,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)?
  ) async -> AccountDeletionChatPreflightState {
    do {
      let remoteRecordCount: Int
      if let remoteDeviceCountLookup {
        remoteRecordCount = try await remoteDeviceCountLookup(did)
      } else {
        let resolvedClient =
          clientOverride
          ?? resolvedAppState?.atProtoClient
          ?? AppStateManager.shared.authentication.client
        guard let client = resolvedClient,
          (await client.getCurrentAccount())?.did == did
        else {
          return .verificationUnavailable
        }
        remoteRecordCount = try await fetchRemoteRegisteredChatDeviceCount(
          forDID: did,
          client: client
        )
      }
      return remoteRecordCount > 0 ? .requiresDeviceApproval : .notEnrolled
    } catch {
      logger.warning(
        "Chat enrollment preflight verification unavailable: \(error.localizedDescription)"
      )
      return .verificationUnavailable
    }
  }

  /// Queries remote registered Encrypted Chat device and mailbox key records via `atProtoClient`
  /// without touching `MLSClientCoordinator` or SQLCipher storage.
  private static func fetchRemoteRegisteredChatDeviceCount(
    forDID did: String,
    client: ATProtoClient
  ) async throws -> Int {
    let repo = try ATIdentifier(string: did)
    let deviceCollection = try NSID(nsidString: remoteChatDeviceCollection)
    let (deviceStatus, deviceOutput) = try await client.com.atproto.repo.listRecords(
      input: ComAtprotoRepoListRecords.Parameters(
        repo: repo,
        collection: deviceCollection,
        limit: 1
      )
    )
    guard (200..<300).contains(deviceStatus), let deviceOutput else {
      throw URLError(.badServerResponse)
    }
    if !deviceOutput.records.isEmpty {
      return deviceOutput.records.count
    }

    let mailboxKeysCollection = try NSID(nsidString: remoteMailboxKeysCollection)
    let (mailboxStatus, mailboxOutput) = try await client.com.atproto.repo.listRecords(
      input: ComAtprotoRepoListRecords.Parameters(
        repo: repo,
        collection: mailboxKeysCollection,
        limit: 1
      )
    )
    guard (200..<300).contains(mailboxStatus), let mailboxOutput else {
      throw URLError(.badServerResponse)
    }
    return mailboxOutput.records.count
  }

  static func eraseWithApprovedDevice(
    _ coordinator: MLSClientCoordinator,
    requirePeerErasureConfirmation: Bool
  ) async throws {
    if coordinator.isHandleClosed {
      try await coordinator.resumeFromBackground()
    }
    guard try await !coordinator.isDevicePendingApproval() else {
      throw AccountErasureRecoveryRequired()
    }
    do {
      if requirePeerErasureConfirmation {
        try await coordinator.deleteAccountDataForHostedAccount()
      } else {
        try await coordinator.deleteAccountData()
      }
    } catch CatbirdMLS.MlsError.InvalidState(let message) {
      if message.contains("PeerErasurePending") {
        throw HostedPeerErasureError.pending
      } else if message.contains("PeerErasureUnverified") {
        throw HostedPeerErasureError.unverified
      } else if message.localizedCaseInsensitiveContains("enroll") {
        throw AccountErasureRecoveryRequired()
      } else {
        throw CatbirdMLS.MlsError.InvalidState(message: message)
      }
    }
  }

  static func mintCapabilityWithApprovedDevice(
    _ coordinator: MLSClientCoordinator
  ) async throws -> LabyrinthErasureCapability {
    if coordinator.isHandleClosed {
      try await coordinator.resumeFromBackground()
    }
    guard try await !coordinator.isDevicePendingApproval() else {
      throw AccountErasureRecoveryRequired()
    }
    do {
      return try await coordinator.mintHostedAccountErasureCapability()
    } catch CatbirdMLS.MlsError.InvalidState(let message) {
      if message.localizedCaseInsensitiveContains("enroll") {
        throw AccountErasureRecoveryRequired()
      }
      throw CatbirdMLS.MlsError.InvalidState(message: message)
    }
  }
}
