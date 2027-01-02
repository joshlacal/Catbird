import CatbirdMLSCore
import CatbirdShared
import Darwin
import Foundation
import Intents
import UserNotifications
import os

/// Memory-headroom gate for `NotificationServiceExtension` (`Workstream C P0-1`).
///
/// iOS terminates Notification Service Extensions with a Jetsam kill (`SIGKILL`) once dirty
/// memory exceeds ~24 MiB. Opening the SQLCipher-backed OpenMLS store, running AEAD and
/// key-schedule decryption, and servicing Swift/ObjC runtime and `Intents` allocations requires
/// safe headroom above the extension's baseline RSS. When remaining dirty memory reported by
/// `os_proc_available_memory()` is positive but below `minimumRequiredBytes`, the extension skips
/// Rust MLS decryption and delivers the standard generic wake notification so the main app
/// processes the message on launch.
///
/// When `os_proc_available_memory()` returns `0` (such as on iOS Simulator or macOS where no
/// mobile Jetsam dirty-memory limit applies), the gate fails open so simulator and unit-test
/// environments are never disrupted.
struct NSEMemoryHeadroomGate: Sendable {
  /// Result of sampling available dirty memory against the configured headroom floor.
  enum Decision: Sendable, Equatable {
    /// Remaining dirty memory meets or exceeds `minimumRequiredBytes`.
    case allow(availableBytes: Int, minimumRequiredBytes: Int)
    /// Available memory is unavailable (`<= 0`, e.g. iOS Simulator or macOS); fail open.
    case allowUnavailable(minimumRequiredBytes: Int)
    /// Remaining dirty memory is positive but below `minimumRequiredBytes`; defer decryption.
    case deferLowHeadroom(availableBytes: Int, minimumRequiredBytes: Int)

    /// Whether the extension may proceed with opening Rust SQLCipher/OpenMLS storage.
    var shouldAllowDecryption: Bool {
      switch self {
      case .allow, .allowUnavailable:
        return true
      case .deferLowHeadroom:
        return false
      }
    }
  }

  /// Conservative 6 MiB headroom floor beneath Apple's 24 MiB iOS NSE Jetsam cap.
  ///
  /// Reserves enough dirty-memory margin for SQLCipher page cache, OpenMLS decryption, and
  /// Swift/ObjC bridging overhead so tight-headroom wakes degrade cleanly instead of hitting
  /// Jetsam.
  static let defaultMinimumHeadroomBytes = 6 * 1024 * 1024

  /// Shared production gate querying `os_proc_available_memory()` with the 6 MiB floor.
  static let `default` = NSEMemoryHeadroomGate()

  private static let logger = Logger(subsystem: "blue.catbird", category: "NSEMemoryHeadroomGate")

  let minimumRequiredBytes: Int
  private let availableMemoryProvider: @Sendable () -> Int

  init(
    minimumRequiredBytes: Int = defaultMinimumHeadroomBytes,
    availableMemoryProvider: @escaping @Sendable () -> Int = systemAvailableMemoryBytes
  ) {
    self.minimumRequiredBytes = max(0, minimumRequiredBytes)
    self.availableMemoryProvider = availableMemoryProvider
  }

  /// Queries Darwin's `os_proc_available_memory()` on iOS, tvOS, and watchOS.
  ///
  /// Returns `0` on macOS (where `os_proc_available_memory()` is unavailable) and on iOS
  /// Simulator (where Darwin returns `0` because no mobile Jetsam limit is enforced).
  static func systemAvailableMemoryBytes() -> Int {
    #if os(iOS) || os(tvOS) || os(watchOS)
      return Int(os_proc_available_memory())
    #else
      return 0
    #endif
  }

  /// Evaluates current dirty-memory headroom without caching the snapshot.
  ///
  /// Apple documents `os_proc_available_memory()` as an instantaneous snapshot that must not be
  /// cached because limits and footprints shift across calls.
  func evaluate() -> Decision {
    let availableBytes = availableMemoryProvider()
    guard availableBytes > 0 else {
      return .allowUnavailable(minimumRequiredBytes: minimumRequiredBytes)
    }
    if availableBytes < minimumRequiredBytes {
      return .deferLowHeadroom(
        availableBytes: availableBytes,
        minimumRequiredBytes: minimumRequiredBytes
      )
    }
    return .allow(
      availableBytes: availableBytes,
      minimumRequiredBytes: minimumRequiredBytes
    )
  }

  /// Evaluates headroom and logs a privacy-safe warning if MLS decryption must be deferred.
  ///
  /// Returns `true` when decryption may proceed, or `false` when the caller should emit the
  /// generic wake fallback without invoking Rust SQLCipher/MLS processing.
  func checkAndLogIfDeferred() -> Bool {
    switch evaluate() {
    case .allow, .allowUnavailable:
      return true
    case .deferLowHeadroom(let available, let threshold):
      Self.logger.warning(
        "NSE headroom low (\(available, privacy: .public)B < \(threshold, privacy: .public)B); deferring MLS decrypt"
      )
      return false
    }
  }
}

/// What the kernel charges this process for memory. The system's limit on the extension applies
/// to this figure, and the kernel keeps the peak for the life of the process, so one log line
/// per notification shows how close the extension came to being terminated.
struct NSEMemoryFootprint: Sendable, Equatable {
  /// Memory charged to the process now.
  let currentBytes: Int
  /// The most the process has been charged since it started.
  let peakBytes: Int

  private static let logger = Logger(subsystem: "blue.catbird", category: "NSEMemoryFootprint")

  /// Reads both figures from the kernel in one call. Returns `nil` if the kernel refuses.
  static func current() -> NSEMemoryFootprint? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
    )
    let status = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), words, &count)
      }
    }
    guard status == KERN_SUCCESS else { return nil }
    return NSEMemoryFootprint(
      currentBytes: Int(info.phys_footprint),
      peakBytes: Int(info.ledger_phys_footprint_peak)
    )
  }

  /// The figures as one log line. `remainingBytes` is what the system says is left before its
  /// limit, or `0` where it reports none (the simulator and macOS).
  func summary(remainingBytes: Int) -> String {
    let figures = "footprint \(currentBytes)B, peak \(peakBytes)B"
    guard remainingBytes > 0 else { return "\(figures), no limit reported" }
    return "\(figures), remaining \(remainingBytes)B, limit \(currentBytes + remainingBytes)B"
  }

  /// Writes the current figures to the device log, at a level the system stores.
  static func logCurrent() {
    guard let footprint = current() else { return }
    let summary = footprint.summary(
      remainingBytes: NSEMemoryHeadroomGate.systemAvailableMemoryBytes()
    )
    logger.notice("NSE memory at delivery: \(summary, privacy: .public)")
  }

  /// Wraps a notification delivery so memory is reported just before the content is handed to
  /// the system, which may suspend the extension as soon as it has the content.
  static func reporting(
    before handler: @escaping (UNNotificationContent) -> Void,
    report: @escaping @Sendable () -> Void = logCurrent
  ) -> (UNNotificationContent) -> Void {
    { content in
      report()
      handler(content)
    }
  }
}

extension NotificationService {
  typealias MLSPushProcessor =
    @Sendable (
      _ storageRoot: URL,
      _ wake: PushWakePayload,
      _ homeDsURL: URL?,
      _ ownPdsURL: URL?,
      _ actorDeviceId: String?
    ) -> NotificationPreview

  static func defaultAppGroupContainerURL() -> URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: Self.appGroupSuite
    )
  }

  static func defaultMLSPushProcessor(
    storageRoot: URL,
    wake: PushWakePayload,
    homeDsURL: URL?,
    ownPdsURL: URL?,
    actorDeviceId: String?
  ) -> NotificationPreview {
    MLSPushExtensionProcessor.process(
      storageRoot: storageRoot,
      accountDidHash: wake.recipientAccountHash,
      keystore: MLSPushReadKeyStore(storageRoot: storageRoot),
      transport: PetrelPlatformTransport(
        homeDsEndpoint: homeDsURL,
        ownPdsEndpoint: ownPdsURL,
        actorDeviceId: actorDeviceId
      ),
      wake: wake,
      postDarwinNotification: true
    )
  }

  func deliverEncryptedWakeNotification(
    base mutable: UNMutableNotificationContent,
    wake: PushWakePayload,
    wakeRecipient: String?,
    appGroupRoot: URL,
    contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    // Gate before opening Rust SQLCipher / OpenMLS storage to stay safely inside Apple's 24 MiB
    // NSE Jetsam ceiling; low-headroom wakes fall back cleanly to the generic wake notification,
    // or to the quiet group-change notification for a wake that carries no message.
    guard memoryHeadroomGate.checkAndLogIfDeferred() else {
      contentHandler(
        Self.isControlOnlyWake(wake)
          ? Self.controlTransitionNotification(wake: wake)
          : Self.genericChatNotification(base: mutable, wake: wake)
      )
      return
    }

    let homeDsURL =
      appGroupDefaults?
      .string(forKey: "mlsHomeDsEndpoint_\(wake.recipientAccountHash)")
      .flatMap(URL.init(string:)) ?? URL(string: "https://chat.catbird.blue")
    let ownPdsURL = appGroupDefaults?
      .string(forKey: "mlsPdsEndpoint_\(wake.recipientAccountHash)")
      .flatMap(URL.init(string:))
    let actorDeviceId = appGroupDefaults?
      .string(forKey: "mlsDeviceId_\(wake.recipientAccountHash)")

    let preview = mlsPushProcessor(
      appGroupRoot,
      wake,
      homeDsURL,
      ownPdsURL,
      actorDeviceId
    )

    Task {
      let notification = await Self.enrichDecryptedPreview(
        base: mutable,
        preview: preview,
        wake: wake,
        wakeRecipient: wakeRecipient,
        appGroupRoot: appGroupRoot
      )
      contentHandler(notification)
    }
  }

  private static func enrichDecryptedPreview(
    base mutable: UNMutableNotificationContent,
    preview: NotificationPreview,
    wake: PushWakePayload,
    wakeRecipient: String?,
    appGroupRoot: URL
  ) async -> UNNotificationContent {
    let recipientAccountHash = ChatAvatarFiles.normalizedAccountHash(wake.recipientAccountHash)
    let cachedSenderName = await Self.cachedSenderName(
      for: preview,
      recipientAccountDID: wakeRecipient
    )
    let senderAvatar = Self.savedSenderAvatar(
      for: preview,
      recipientAccountHash: recipientAccountHash,
      container: appGroupRoot
    )
    if Self.presentsAsIncomingMessage(
      preview: preview,
      wake: wake,
      recipientAccountDID: wakeRecipient
    ) {
      let interaction = Self.incomingMessageInteraction(
        intent: Self.incomingMessageIntent(
          preview: preview,
          senderName: Self.senderName(preview: preview, cachedSenderName: cachedSenderName),
          senderAvatar: senderAvatar,
          channel: ChannelPushNameCache.name(
            conversationID: wake.conversationId, accountDID: wakeRecipient)
        ),
        recipientAccountHash: recipientAccountHash
      )
      if interaction.groupIdentifier != nil {
        try? await interaction.donate()
      }
    }
    return Self.buildCommunicationNotification(
      base: mutable,
      preview: preview,
      wake: wake,
      recipientAccountDID: wakeRecipient,
      cachedSenderName: cachedSenderName,
      senderAvatar: senderAvatar
    )
  }
}
