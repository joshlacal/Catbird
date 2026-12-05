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

    // This device's key and where it stands on the account's device list.
    currentItem = .identity
    let accountDID = appState.userDID
    let deviceId = AppState.existingMLSDeviceID(for: accountDID)
    var devices = await readOwnDevices(appState: appState, deviceId: deviceId)
    var approval = devices.flatMap { loaded in
      deviceId.flatMap { DeviceApprovalState.evaluate(currentDeviceId: $0, rows: loaded.rows) }
    }
    do {
      _ = try await coordinator.listDevices()
      if appState.mlsDeviceIdentityMismatch {
        appState.mlsDeviceIdentityMismatch = false
      }
    } catch {
      // A refused signed read alone is not a mismatch: an expired session, a replayed
      // request and a device awaiting approval are all refused the same way. It is one
      // only when the server's list holds this device.
      if AppState.isDeviceIdentityMismatchError(error)
        || (AppState.isUnenrolledSignerError(error) && approval != nil)
      {
        logger.error("Chat Checkup: signed device check found an identity mismatch: \(error.localizedDescription, privacy: .public)")
        appState.mlsDeviceIdentityMismatch = true
      }
    }
    snapshot.identityMismatch = appState.mlsDeviceIdentityMismatch
    if snapshot.identityMismatch { return snapshot }
    guard let deviceId, devices != nil else {
      snapshot.connection = .chatServerUnreachable
      return snapshot
    }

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
      devices = await readOwnDevices(appState: appState, deviceId: deviceId) ?? devices
      approval = devices.flatMap { DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: $0.rows) }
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

    // Old devices.
    currentItem = .devices
    snapshot.staleDevices = ChatCheckup.staleDevices(
      currentDeviceId: deviceId,
      rows: devices?.rows ?? [],
      now: Date()
    )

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

    // Keys for new chats. Coming back from the background is what makes the chat library
    // check its supply and make more.
    currentItem = .keyPackages
    var keyPackages = devices?.keyPackages
    if let before = keyPackages, before < ChatCheckup.lowKeyPackageCount {
      do {
        try await coordinator.resumeFromBackground()
      } catch {
        logger.error("Chat Checkup: refreshing keys failed: \(error.localizedDescription, privacy: .public)")
      }
      if let after = await readOwnDevices(appState: appState, deviceId: deviceId)?.keyPackages {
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

  /// Reads the account's devices from the chat server, or nil when it didn't answer.
  private func readOwnDevices(appState: AppState, deviceId: String?) async -> OwnDevices? {
    guard let deviceId,
          let mlsClient = await appState.getMLSAPIClient(),
          let output = try? await mlsClient.getOwnDevices(actorDeviceId: deviceId)
    else {
      return nil
    }
    let encoder = JSONEncoder()
    let rows = output.items.compactMap { item -> OwnDeviceApprovalRow? in
      guard let data = try? encoder.encode(item.device) else { return nil }
      return OwnDeviceApprovalRow(wireDeviceJSON: data)
    }
    let key = deviceId.lowercased()
    let current = output.items.first { $0.device.deviceId.lowercased() == key }
    return OwnDevices(rows: rows, keyPackages: current.map { $0.device.availablePackageCount })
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
