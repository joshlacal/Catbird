import CatbirdMLSCore

@MainActor
protocol BackupMetadataReading {
  func listPasskeyBundles(forRpId rpId: String) async throws -> [PasskeyBundleView]
  func listPendingLabyrinthQueue(conversationId: String?, limit: UInt32) async throws -> [QueuedLabyrinthArchivePayload]
  func listRecoveryMethods() async throws -> [LabyrinthRecoveryMethodInfo]
  func listPendingOtcSessions() async throws -> [PendingOtcSessionInfo]
}

extension MLSClientCoordinator: BackupMetadataReading {}

extension BackupHubViewModel {
  enum RefreshScope {
    case hub
    case chatCheckup
  }

  /// Chat Checkup needs verified recovery methods for health and staleness, but never
  /// uses the passkey picker, backup queue badge or pending pairing invitations.
  func refreshMetadata(
    using reader: any BackupMetadataReading,
    scope: RefreshScope,
    expectedRefreshRevision revision: UInt64
  ) async {
    guard !Task.isCancelled, revision == statusRefreshRevision, !isDeviceIdentityMismatch, let status else { return }
    var retryBundles = false
    if scope == .hub {
      // A passkey can restore an archive that isn't established locally yet. Load the
      // relying-party list once per refresh, retrying only if the first read failed.
      retryBundles = !(await refreshCompatiblePasskeyBundles(coordinator: reader, expectedRefreshRevision: revision))
      guard !Task.isCancelled, revision == statusRefreshRevision else { return }
    }
    guard status.archiveEstablished else { return }
    if scope == .hub, let queue = try? await reader.listPendingLabyrinthQueue(conversationId: nil, limit: 100) {
      guard !Task.isCancelled, revision == statusRefreshRevision else { return }
      pendingQueueCount = queue.count
    }

    guard !Task.isCancelled, revision == statusRefreshRevision, !hasUnacknowledgedRecoveryAttention else { return }
    await refreshRecoveryMethods(using: reader, revision: revision, refreshBundles: retryBundles)
    guard !Task.isCancelled, revision == statusRefreshRevision else { return }

    if scope == .hub, !isPendingDeviceApproval, let sessions = try? await reader.listPendingOtcSessions() {
      guard !Task.isCancelled, revision == statusRefreshRevision else { return }
      pendingOtcSessions = sessions
    }
  }

  @discardableResult
  func refreshCompatiblePasskeyBundles(
    coordinator: any BackupMetadataReading,
    expectedRefreshRevision: UInt64? = nil
  ) async -> Bool {
    let revision = expectedRefreshRevision ?? statusRefreshRevision
    guard !Task.isCancelled, revision == statusRefreshRevision,
      let bundles = try? await coordinator.listPasskeyBundles(
        forRpId: LabyrinthPasskeyPolicy.relyingParty
      ),
      !Task.isCancelled, revision == statusRefreshRevision
    else { return false }
    compatiblePasskeyBundles = bundles
    return true
  }

  func refreshRecoveryMethods() async {
    guard let coordinator else { return }
    await refreshRecoveryMethods(using: coordinator, revision: statusRefreshRevision, refreshBundles: true)
  }

  private func refreshRecoveryMethods(
    using reader: any BackupMetadataReading,
    revision: UInt64,
    refreshBundles: Bool
  ) async {
    guard !Task.isCancelled, revision == statusRefreshRevision,
      let methods = try? await reader.listRecoveryMethods(),
      !Task.isCancelled, revision == statusRefreshRevision
    else { return }
    recoveryMethods = methods
    serverHasPasskey = LabyrinthPasskeyPolicy.hasUsablePasskey(
      methods.map { ($0.mechanism, $0.revoked) }
    )
    if refreshBundles {
      await refreshCompatiblePasskeyBundles(coordinator: reader, expectedRefreshRevision: revision)
    }
  }
}
