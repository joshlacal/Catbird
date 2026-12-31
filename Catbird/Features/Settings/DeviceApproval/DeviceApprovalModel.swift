import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird

// MARK: - Loading

extension DeviceSecurityRow {
  init(registered: RegisteredDeviceInfo) {
    self.init(
      deviceId: registered.deviceId,
      deviceName: registered.deviceName,
      status: registered.status,
      isCurrentDevice: registered.isCurrentDevice,
      unrecognized: registered.unrecognized,
      predatesThisDevice: registered.predatesThisDevice,
      admittedThisDevice: registered.admittedThisDevice
    )
  }

  init(approvalRow: OwnDeviceApprovalRow) {
    self.init(
      deviceId: approvalRow.deviceId,
      deviceName: approvalRow.deviceName,
      status: approvalRow.status.rawValue,
      isCurrentDevice: false,
      unrecognized: false
    )
  }
}

extension OwnDeviceApprovalRow {
  /// A row from the chat library's signed device list, or nil for a row the chat server
  /// didn't report (`pds_only`, `ds_unavailable`) or a status this screen doesn't know.
  init?(registered: RegisteredDeviceInfo) {
    guard let status = Status(rawValue: registered.status) else { return nil }
    self.init(
      deviceId: registered.deviceId,
      deviceName: registered.deviceName,
      status: status,
      createdAt: DeviceRowModel.parseISO8601(registered.createdAt),
      lastActiveAt: DeviceRowModel.parseISO8601(registered.lastActiveAt)
    )
  }
}

extension AppState {
  /// The account's own devices as the chat server lists them, read with this device's
  /// signature through the chat library. The chat server refuses an unsigned read of this
  /// list, so this is the list to trust. Nil when the list couldn't be read or held no row
  /// the chat server reported.
  @MainActor
  func signedOwnDeviceApprovalRows(coordinator: MLSClientCoordinator) async throws -> [OwnDeviceApprovalRow]? {
    let rows = try await coordinator.listDevices().compactMap(OwnDeviceApprovalRow.init(registered:))
    return rows.isEmpty ? nil : rows
  }

  /// The account's own devices from the unsigned `getOwnDevices` read, with this device's
  /// key count. Nil when the chat server didn't answer it.
  @MainActor
  func unsignedOwnDeviceApprovalRows(deviceId: String) async throws -> (rows: [OwnDeviceApprovalRow], keyPackages: Int?)? {
    guard let mlsClient = await getMLSAPIClient(),
          let output = try await mlsClient.getOwnDevices(actorDeviceId: deviceId)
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
    return (rows, current.map { $0.device.availablePackageCount })
  }

  /// Reads the account's own devices and works out where this device stands.
  ///
  /// Uses the stored device id only: an account with no stored id has no server row to
  /// read, and reading must never mint a new id. Prefers the signed list from an open chat
  /// library and falls back to the unsigned read.
  @MainActor
  func loadDeviceApprovalState(now: Date = Date()) async -> DeviceApprovalState? {
    guard isMLSRuntimeAllowed,
          let deviceId = Self.existingMLSDeviceID(for: userDID)
    else {
      return nil
    }
    var removed = false
    if let coordinator = mlsCoordinator {
      do {
        if let rows = try await signedOwnDeviceApprovalRows(coordinator: coordinator) {
          return DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: rows, now: now)
        }
      } catch {
        // The server refuses a removed device's signed read with `DeviceRevoked`. That
        // refusal is the answer; the unsigned read below may still name the row.
        removed = Self.isDeviceRevokedError(error)
      }
    }
    do {
      let unsigned = try await unsignedOwnDeviceApprovalRows(deviceId: deviceId)
      let rows = unsigned?.rows ?? []
      if let state = DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: rows, now: now) {
        return state
      }
    } catch {
      removed = removed || Self.isDeviceRevokedError(error)
    }
    return removed ? .revoked : nil
  }
}

// MARK: - Model

/// Drives the device-approval card: loads the state, approves a waiting sibling, and
/// finishes a pending device's self-approval once its hold is over.
@MainActor
@Observable
final class DeviceApprovalModel {
  /// A screen the card opens.
  enum Sheet: String, Identifiable, Sendable {
    case restore
    case devices
    var id: String { rawValue }
  }

  private(set) var state: DeviceApprovalState?
  /// Persistent non-dismissible security alert whenever any sibling is unrecognized,
  /// `pds_only`, `witness_only`, or `pending_approval`.
  private(set) var securityAlert: DeviceSecurityAlert?
  /// Devices this device added to the account's encrypted chats on the strength of the
  /// recovery code alone, not yet acknowledged by the person.
  private(set) var recoveryAddedDeviceIds: [String] = []
  var presentedSheet: Sheet?
  let signOutPreflight = SignOutPreflightCoordinator()
  private(set) var restoreQueued = false
  private(set) var isWorking = false
  private(set) var failure: DeviceApprovalFailure?
  @ObservationIgnored var customApproverForTesting: (@MainActor (_ targetDeviceId: String) async throws -> Void)?

  private let logger = Logger(subsystem: "blue.catbird", category: "DeviceApproval")

  init(
    initialState: DeviceApprovalState? = nil,
    initialSecurityAlert: DeviceSecurityAlert? = nil
  ) {
    self.state = initialState
    self.securityAlert = initialSecurityAlert
  }

  var copy: DeviceApprovalCopy? {
    guard let state else { return nil }
    return DeviceApprovalCopy.make(for: state, restoreQueued: restoreQueued)
  }

  /// True when either the persistent device security banner or the device approval card
  /// should be shown at the top of Messages.
  var hasVisibleBanner: Bool {
    securityAlert != nil || copy != nil || !recoveryAddedDeviceIds.isEmpty
  }

  /// Hides the recovery-code notice once the person opened Devices or dismissed it.
  func acknowledgeRecoveryAddedDevices(accountDID: String) {
    RecoveryDeviceNoticeStore().acknowledge(accountDID: accountDID)
    recoveryAddedDeviceIds = []
  }

  /// Restarts the self-approval wait whenever the due date or the queued restore changes.
  func selfApprovalKey(accountDID: String) -> String {
    let due = state?.selfApprovalDate?.timeIntervalSince1970 ?? 0
    return "\(accountDID)|\(restoreQueued)|\(due)"
  }

  func refresh(appState: AppState, now: Date = Date()) async {
    guard appState.isMLSRuntimeAllowed,
      let deviceId = AppState.existingMLSDeviceID(for: appState.userDID)
    else {
      state = nil
      securityAlert = nil
      restoreQueued = false
      recoveryAddedDeviceIds = []
      return
    }
    recoveryAddedDeviceIds = RecoveryDeviceNoticeStore().pendingDeviceIds(accountDID: appState.userDID)

    let snapshot: (state: DeviceApprovalState?, alert: DeviceSecurityAlert?)
    var queued = false
    if let coordinator = await appState.getOrOpenMLSCoordinator() {
      snapshot = await loadSignedSnapshot(
        coordinator: coordinator,
        appState: appState,
        deviceId: deviceId,
        now: now
      )
      if let loaded = snapshot.state, loaded.isPending,
        let status = try? await coordinator.labyrinthStatus()
      {
        queued = status.pendingDirectoryEpoch != nil
      }
    } else {
      snapshot = await loadUnsignedSnapshot(appState: appState, deviceId: deviceId, now: now)
    }

    // Set together so the view never sees a transient gap that restarts self-approval tasks.
    state = snapshot.state
    securityAlert = snapshot.alert
    restoreQueued = queued
  }

  private func loadSignedSnapshot(
    coordinator: MLSClientCoordinator,
    appState: AppState,
    deviceId: String,
    now: Date
  ) async -> (state: DeviceApprovalState?, alert: DeviceSecurityAlert?) {
    do {
      // Single signed `listDevices()` pass computes approval state, witness/ghost-device
      // security alerts, AND verifies signer identity.
      let registeredDevices = try await coordinator.listDevices()
      if appState.mlsDeviceIdentityMismatch {
        appState.mlsDeviceIdentityMismatch = false
      }
      var loadedAlert = DeviceSecurityAlert.evaluate(
        currentDeviceId: deviceId,
        rows: registeredDevices.map(DeviceSecurityRow.init(registered:))
      )
      let rows = registeredDevices.compactMap(OwnDeviceApprovalRow.init(registered:))
      if !rows.isEmpty {
        return (DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: rows, now: now), loadedAlert)
      }
      let fallback = await loadUnsignedSnapshot(appState: appState, deviceId: deviceId, now: now)
      if loadedAlert == nil {
        loadedAlert = fallback.alert
      }
      return (fallback.state, loadedAlert)
    } catch {
      let fallback = await loadUnsignedSnapshot(appState: appState, deviceId: deviceId, now: now)
      // `fallback.state` is non-nil only when the server's device list holds this device.
      let currentDeviceKnownOnServer = fallback.state != nil
      // A refused signed read alone is not a mismatch: an expired session, a replayed
      // request and a device awaiting approval are all refused the same way.
      if AppState.isDeviceIdentityMismatchError(error)
        || (AppState.isUnenrolledSignerError(error) && currentDeviceKnownOnServer)
      {
        logger.error("Signed device check detected identity mismatch: \(error.localizedDescription, privacy: .public)")
        appState.mlsDeviceIdentityMismatch = true
      }
      return fallback
    }
  }

  private func loadUnsignedSnapshot(
    appState: AppState,
    deviceId: String,
    now: Date
  ) async -> (state: DeviceApprovalState?, alert: DeviceSecurityAlert?) {
    guard let unsigned = try? await appState.unsignedOwnDeviceApprovalRows(deviceId: deviceId) else {
      return (nil, nil)
    }
    let loaded = DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: unsigned.rows, now: now)
    let alert = DeviceSecurityAlert.evaluate(
      currentDeviceId: deviceId,
      rows: unsigned.rows.map(DeviceSecurityRow.init(approvalRow:))
    )
    return (loaded, alert)
  }

  /// When the last automatic publish of the queued restore ran. Automatic tries wait
  /// `autoRetryInterval` between them; Check Again doesn't.
  @ObservationIgnored private var lastAutoFlush: Date?
  @ObservationIgnored private let autoRetryInterval: TimeInterval = 30

  /// Publishes the queued restore again, then reads the state again. A restore made with the
  /// recovery code or passkey proves this device, so the server approves it at once and the
  /// wait banner goes away. A restore with nothing to chain to still waits for the server's
  /// hold, and the publish is just refused again until then.
  ///
  /// - Parameter force: true for the person's own Check Again, which skips the spacing
  ///   between automatic tries.
  func finishQueuedRestore(appState: AppState, force: Bool = false, now: Date = Date()) async {
    guard restoreQueued, let state, state.isPending else { return }
    if !force, let last = lastAutoFlush, now.timeIntervalSince(last) < autoRetryInterval {
      return
    }
    lastAutoFlush = now
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else { return }
    do {
      _ = try await coordinator.flushLabyrinthQueue()
    } catch {
      logger.error("Queued restore publish failed: \(error.localizedDescription, privacy: .public)")
    }
    await refresh(appState: appState)
  }

  /// Publishes a queued restore at once, and if the server still holds it, tries again when
  /// the hold ends. Returns at once when nothing is queued. Cancelled with the view that runs it.
  func waitForSelfApproval(appState: AppState) async {
    guard restoreQueued else { return }
    await finishQueuedRestore(appState: appState)
    guard restoreQueued, let due = state?.selfApprovalDate else { return }
    let delay = due.timeIntervalSinceNow
    if delay > 0 {
      // A minute of slack covers the server's clock running a little behind this one.
      let seconds = min(delay + 60, 7 * 24 * 3600)
      do {
        try await Task.sleep(for: .seconds(seconds))
      } catch {
        return
      }
    }
    await finishQueuedRestore(appState: appState, force: true)
  }

  func approve(_ peer: DeviceApprovalPeer, appState: AppState) async {
    guard !isWorking else { return }
    isWorking = true
    failure = nil
    defer { isWorking = false }
    if let customApprover = customApproverForTesting {
      do {
        try await customApprover(peer.deviceId)
      } catch {
        logger.error(
          "Approving \(String(peer.deviceId.prefix(8)), privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
        )
        failure = DeviceApprovalFailure(error: error, deviceName: peer.displayName)
      }
      await refresh(appState: appState)
      return
    }
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
      failure = .notReady
      return
    }
    do {
      try await coordinator.approveDevice(targetDeviceId: peer.deviceId)
    } catch {
      logger.error("Approving \(String(peer.deviceId.prefix(8)), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      failure = DeviceApprovalFailure(error: error, deviceName: peer.displayName)
    }
    await refresh(appState: appState)
  }
}
