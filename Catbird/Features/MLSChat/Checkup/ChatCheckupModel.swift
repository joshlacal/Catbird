import CatbirdMLSCore
import Foundation
import OSLog

// MARK: - Chat Checkup Model

/// Runs Chat Checkup: reads where this device stands, fixes what can be fixed without the
/// person (retries, refreshes, a queued restore whose wait is over), then reads again and
/// turns what it found into a `ChatCheckupReport`.
///
/// Nothing here erases, removes a device or signs in on its own. Those wait for the
/// person's tap on the screen.
@MainActor
@Observable
final class ChatCheckupModel {
  enum Phase: Equatable, Sendable {
    case idle
    case running
    case finished
  }

  private(set) var phase: Phase = .idle
  private(set) var report: ChatCheckupReport?
  /// The check being run now, for the progress line.
  private(set) var currentItem: ChatCheckupItem?
  /// What went wrong with the last action the person tapped, if anything.
  private(set) var actionFailure: String?
  private(set) var isActing = false

  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "ChatCheckup")

  init() {}

  // MARK: Running

  func run(appState: AppState) async {
    guard phase != .running else { return }
    phase = .running
    defer {
      currentItem = nil
      phase = .finished
    }
    let snapshot = await gather(appState: appState)
    report = ChatCheckup.evaluate(snapshot)
    logger.info("Chat Checkup finished: \(self.report?.problemCount ?? 0, privacy: .public) problems, \(self.report?.fixedCount ?? 0, privacy: .public) fixed")
  }

  private func gather(appState: AppState) async -> ChatCheckupSnapshot {
    var snapshot = ChatCheckupSnapshot(chatEnabled: appState.isMLSRuntimeAllowed)
    guard snapshot.chatEnabled else { return snapshot }

    // Server and permissions. `initializeMLS` asks the account's server which permissions
    // this session holds, enrolls this device when it can and syncs every conversation.
    currentItem = .connection
    var accountServerAnswered = true
    do {
      try await appState.initializeMLS()
    } catch {
      accountServerAnswered = false
      logger.error("Chat Checkup: starting encrypted chat failed: \(error.localizedDescription, privacy: .public)")
    }
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
      snapshot.connection = .chatUnavailable
      return snapshot
    }
    guard accountServerAnswered, let eligibility = appState.spacesEligibility else {
      snapshot.connection = .accountServerUnreachable
      return snapshot
    }
    currentItem = .permissions
    switch eligibility.reason {
    case .available:
      snapshot.permissions = eligibility.eligible ? .granted : .serverUnsupported
    case .pdsDoesNotSupportSpaces:
      snapshot.permissions = .serverUnsupported
    case .missingOAuthScopes:
      snapshot.permissions = .missing
    }
    guard snapshot.permissions == .granted else { return snapshot }

    // This device's key and where it stands on the account's device list. The signed list
    // from the chat library is the one to trust: the chat server refuses unsigned reads of
    // it. The unsigned read still gives this device's key count where it is answered.
    currentItem = .identity
    let accountDID = appState.userDID
    guard let deviceId = AppState.existingMLSDeviceID(for: accountDID) else {
      snapshot.connection = .deviceNotSetUp
      return snapshot
    }
    var signedRegistered: [RegisteredDeviceInfo]?
    var signedRows: [OwnDeviceApprovalRow]?
    var signedError: Error?
    do {
      let registered = try await coordinator.listDevices()
      signedRegistered = registered
      let mapped = registered.compactMap(OwnDeviceApprovalRow.init(registered:))
      signedRows = mapped.isEmpty ? nil : mapped
      if appState.mlsDeviceIdentityMismatch {
        appState.mlsDeviceIdentityMismatch = false
      }
    } catch {
      signedError = error
      logger.error("Chat Checkup: signed device list failed: \(String(describing: error), privacy: .public)")
    }
    if let initialError = signedError, AppState.isDeviceNotRegisteredError(initialError) {
      let outcome = await appState.attemptUnregisteredMLSDeviceReenrollment(using: coordinator, force: true)
      switch outcome {
      case .reenrolled:
        do {
          let registered = try await coordinator.listDevices()
          signedRegistered = registered
          let mapped = registered.compactMap(OwnDeviceApprovalRow.init(registered:))
          signedRows = mapped.isEmpty ? nil : mapped
          signedError = nil
          if appState.mlsDeviceIdentityMismatch {
            appState.mlsDeviceIdentityMismatch = false
          }
          snapshot.fixes[.connection] = String(
            localized: "Catbird reconnected this device to the chat server.",
            comment: "Chat Checkup fix"
          )
        } catch {
          signedError = error
          logger.error("Chat Checkup: signed device list still failed after re-enrollment: \(String(describing: error), privacy: .public)")
        }
      case .revoked:
        snapshot.approval = .revoked
        return snapshot
      case .identityMismatch:
        snapshot.identityMismatch = true
        return snapshot
      case .skipped, .failed:
        break
      }
    }
    let unsigned = await readUnsignedDevices(appState: appState, deviceId: deviceId)
    if let signedError {
      // A refused signed read alone is not a mismatch: an expired session and a replayed
      // request are refused the same way. It is one only when the SDK proves it, or the
      // server's list holds this device while refusing its signature.
      let listsThisDevice = unsigned?.rows.contains { $0.deviceId.lowercased() == deviceId.lowercased() } == true
      if AppState.isDeviceIdentityMismatchError(signedError)
        || (AppState.isUnenrolledSignerError(signedError) && listsThisDevice)
      {
        appState.mlsDeviceIdentityMismatch = true
      }
    }
    snapshot.identityMismatch = appState.mlsDeviceIdentityMismatch
    if snapshot.identityMismatch { return snapshot }
    if let signedError, Self.isRevokedDeviceError(signedError) {
      snapshot.approval = .revoked
      return snapshot
    }
    if let signedError, AppState.isDeviceNotRegisteredError(signedError) {
      snapshot.connection = .deviceNotRegistered
      return snapshot
    }
    var devices: OwnDevices
    if let signedRows {
      devices = OwnDevices(rows: signedRows, keyPackages: unsigned?.keyPackages)
    } else if let unsigned {
      devices = unsigned
    } else {
      if let signedError, AppState.isSignedDeviceReadAuthError(signedError) {
        snapshot.connection = .deviceRefused
      } else {
        snapshot.connection = .chatServerUnreachable
      }
      return snapshot
    }
    var approval = DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: devices.rows)

    // Approval. A restore waiting to publish is what approves a pending device; publish it
    // again now, which goes through once the server's wait is over or at once when the
    // restore proved this device with a recovery code or passkey.
    currentItem = .approval
    if let state = approval, state.isPending,
       (try? await coordinator.labyrinthStatus())?.pendingDirectoryEpoch != nil
    {
      do {
        _ = try await coordinator.flushLabyrinthQueue()
      } catch {
        logger.error("Chat Checkup: publishing the queued restore failed: \(error.localizedDescription, privacy: .public)")
      }
      devices = await readDevicesAgain(appState: appState, coordinator: coordinator, deviceId: deviceId) ?? devices
      approval = DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: devices.rows)
      if let approval, !approval.isPending, approval != .revoked {
        snapshot.fixes[.approval] = String(localized: "Your restored backup finished approving this device.", comment: "Chat Checkup fix")
      }
    }
    snapshot.approval = approval
    if let approval, approval.isPending {
      snapshot.restoreQueued = (try? await coordinator.labyrinthStatus())?.pendingDirectoryEpoch != nil
      return snapshot
    }
    if approval == .revoked { return snapshot }

    // Old, unrecognized, PDS-only, and witness-anomaly devices.
    currentItem = .devices
    snapshot.staleDevices = ChatCheckup.staleDevices(
      currentDeviceId: deviceId,
      rows: devices.rows,
      now: Date()
    )
    if let signedRegistered {
      let currentKey = deviceId.lowercased()
      let otherRegistered = signedRegistered.filter {
        !$0.isCurrentDevice
          && $0.deviceId.lowercased() != currentKey
          && $0.deviceName != "federated-group-device"
          && $0.status != "revoked"
      }
      func peer(from reg: RegisteredDeviceInfo) -> DeviceApprovalPeer {
        let row = DeviceSecurityRow(registered: reg)
        return DeviceApprovalPeer(
          deviceId: reg.deviceId,
          displayName: row.displayName,
          name: reg.deviceName,
          addedAt: DeviceRowModel.parseISO8601(reg.createdAt),
          lastActiveAt: DeviceRowModel.parseISO8601(reg.lastActiveAt)
        )
      }
      snapshot.witnessAnomalyDevices = otherRegistered
        .filter { $0.status == "witness_only" }
        .map(peer(from:))
      snapshot.pdsOnlyDevices = otherRegistered
        .filter { $0.status == "pds_only" }
        .map(peer(from:))
      snapshot.unrecognizedDevices = otherRegistered
        .filter { $0.unrecognized && $0.status != "witness_only" }
        .map(peer(from:))
    }

    // Backup. A change that hasn't reached the account's server is sent again.
    currentItem = .backup
    let backup = BackupHubViewModel(coordinator: coordinator, currentDeviceId: deviceId)
    await backup.refreshStatus(appState: appState)
    if backup.status?.directoryPublicationStalled == true || backup.status?.pendingDirectoryEpoch != nil {
      do {
        _ = try await coordinator.flushLabyrinthQueue()
      } catch {
        logger.error("Chat Checkup: sending the backup change again failed: \(error.localizedDescription, privacy: .public)")
      }
      await backup.refreshStatus(appState: appState)
      if backup.status != nil,
         backup.status?.directoryPublicationStalled != true,
         backup.status?.pendingDirectoryEpoch == nil
      {
        snapshot.fixes[.backup] = String(localized: "Catbird sent your latest backup change to your server.", comment: "Chat Checkup fix")
      }
    }
    snapshot.backup = backup.healthState
    snapshot.backupMessage = backup.heroSubtitle
    snapshot.backupPublicationStalled = backup.status?.directoryPublicationStalled == true

    // Keys for new chats. Top up server-side key packages whenever inventory is below threshold.
    currentItem = .keyPackages
    var keyPackages = await signedKeyPackageCount(coordinator: coordinator) ?? devices.keyPackages
    if let before = keyPackages, before < ChatCheckup.lowKeyPackageCount {
      do {
        try await coordinator.resumeFromBackground()
        _ = try await coordinator.ensureKeyPackagesReplenishedIfNeeded(
          lowWaterThreshold: UInt64(ChatCheckup.lowKeyPackageCount),
          targetCount: MLSKeyPackageReplenishmentPolicy.defaultTargetCount,
          force: true
        )
      } catch {
        logger.error("Chat Checkup: refreshing keys failed: \(error.localizedDescription, privacy: .public)")
      }
      let signedAfter = await signedKeyPackageCount(coordinator: coordinator)
      let unsignedAfter = signedAfter == nil
        ? await readUnsignedDevices(appState: appState, deviceId: deviceId)?.keyPackages
        : nil
      if let after = signedAfter ?? unsignedAfter {
        keyPackages = after
        if after > before {
          snapshot.fixes[.keyPackages] = String(localized: "Catbird made more keys for new chats. \(after) are ready.", comment: "Chat Checkup fix")
        }
      }
    }
    snapshot.keyPackages = keyPackages

    // Conversations. `initializeMLS` just synced; try once more for any it couldn't update.
    currentItem = .conversations
    let unsyncedBefore = appState.mlsSyncIncompleteConversationIDs.count
    if unsyncedBefore > 0 {
      await appState.reloadMLSConversations()
      let unsyncedAfter = appState.mlsSyncIncompleteConversationIDs.count
      if unsyncedAfter == 0 {
        snapshot.fixes[.conversations] = unsyncedBefore == 1
          ? String(localized: "Catbird updated the conversation that was behind.", comment: "Chat Checkup fix")
          : String(localized: "Catbird updated the \(unsyncedBefore) conversations that were behind.", comment: "Chat Checkup fix")
      }
    }
    snapshot.unsyncedConversations = appState.mlsSyncIncompleteConversationIDs.count
    return snapshot
  }

  private struct OwnDevices {
    let rows: [OwnDeviceApprovalRow]
    /// This device's key count on the chat server, when the list holds this device.
    let keyPackages: Int?
  }

  /// This device's key count from the chat library's signed inventory read, or nil when that
  /// read failed and the unsigned device list has to stand in.
  private func signedKeyPackageCount(coordinator: MLSClientCoordinator) async -> Int? {
    do {
      return Int(clamping: try await coordinator.availableKeyPackageCount())
    } catch {
      logger.error("Chat Checkup: signed key count read failed: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  /// The unsigned `getOwnDevices` read, or nil when the chat server didn't answer it.
  private func readUnsignedDevices(appState: AppState, deviceId: String) async -> OwnDevices? {
    do {
      guard let read = try await appState.unsignedOwnDeviceApprovalRows(deviceId: deviceId) else { return nil }
      return OwnDevices(rows: read.rows, keyPackages: read.keyPackages)
    } catch {
      logger.error("Chat Checkup: unsigned device list failed: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  /// Reads the device list again after a fix, signed first.
  private func readDevicesAgain(
    appState: AppState,
    coordinator: MLSClientCoordinator,
    deviceId: String
  ) async -> OwnDevices? {
    let unsigned = await readUnsignedDevices(appState: appState, deviceId: deviceId)
    if let rows = try? await appState.signedOwnDeviceApprovalRows(coordinator: coordinator) {
      return OwnDevices(rows: rows, keyPackages: unsigned?.keyPackages)
    }
    return unsigned
  }

  /// The chat server said this device was removed from the account.
  nonisolated static func isRevokedDeviceError(_ error: Error) -> Bool {
    "\(String(describing: error)) \(error.localizedDescription)".contains("DeviceRevoked")
  }

  // MARK: Actions

  /// Turns encrypted chat on, then checks again.
  func turnOnChat(appState: AppState) async {
    await act(appState: appState) {
      try await appState.optInToMLSChat()
      return nil
    }
  }

  /// Asks the account's server for the permissions encrypted chat needs, then checks again.
  func allowAccess(
    appState: AppState,
    present: @escaping @MainActor (URL) async throws -> URL
  ) async {
    await act(appState: appState) {
      await appState.reauthorizeSpacesForMLS(present: present)?.message
    }
  }

  /// Approves one of the account's devices from this one, then checks again.
  func approve(_ peer: DeviceApprovalPeer, appState: AppState) async {
    await act(appState: appState) {
      guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
        return DeviceApprovalFailure.notReady.message
      }
      do {
        try await coordinator.approveDevice(targetDeviceId: peer.deviceId)
        return nil
      } catch {
        return DeviceApprovalFailure(error: error, deviceName: peer.displayName).message
      }
    }
  }

  /// Resets this device's chat identity after the person confirmed it, then checks again.
  func resetThisDevice(appState: AppState, discardingUnsavedRecoveryMaterial: Bool) async {
    await act(appState: appState) {
      let didReset = await appState.resetLocalChatIdentity(
        discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
      )
      guard didReset else {
        return String(
          localized: "Nothing was erased. A recovery code on this device hasn’t been saved yet. Save it in Backup, then try again.",
          comment: "Chat Checkup: reset refused because of an unsaved recovery code"
        )
      }
      return nil
    }
  }

  /// Runs `body`, keeps what it says went wrong, then checks again.
  private func act(appState: AppState, _ body: () async throws -> String?) async {
    guard !isActing, phase != .running else { return }
    isActing = true
    actionFailure = nil
    do {
      actionFailure = try await body()
    } catch {
      logger.error("Chat Checkup action failed: \(error.localizedDescription, privacy: .public)")
      actionFailure = ChatFailureMessage.text(for: error, context: .startEncryptedChat)
    }
    isActing = false
    await run(appState: appState)
  }
}
