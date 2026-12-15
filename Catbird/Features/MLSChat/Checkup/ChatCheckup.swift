import Foundation

// MARK: - Items

/// One thing Chat Checkup looks at, in the order it looks.
///
/// Each check depends on the ones above it: a device the server doesn't know can't be
/// approved, and an unapproved device has no backup or chats to look at yet.
enum ChatCheckupItem: String, CaseIterable, Identifiable, Sendable {
  case connection
  case permissions
  case identity
  case approval
  case devices
  case backup
  case keyPackages
  case conversations

  var id: String { rawValue }

  var title: String {
    switch self {
    case .connection:
      String(localized: "Server and sign-in", comment: "Chat Checkup step: reaching the account's server and the chat server")
    case .permissions:
      String(localized: "Permissions", comment: "Chat Checkup step: the account's server permissions for encrypted chat")
    case .identity:
      String(localized: "This device’s key", comment: "Chat Checkup step: this device's chat key matches the account")
    case .approval:
      String(localized: "Approval", comment: "Chat Checkup step: this device is approved for encrypted chat")
    case .devices:
      String(localized: "Your devices", comment: "Chat Checkup step: the account's other chat devices")
    case .backup:
      String(localized: "Backup", comment: "Chat Checkup step: the encrypted chat backup")
    case .keyPackages:
      String(localized: "Keys for new chats", comment: "Chat Checkup step: keys that let people add this device to new chats")
    case .conversations:
      String(localized: "Conversations", comment: "Chat Checkup step: every conversation is up to date")
    }
  }

  var systemImage: String {
    switch self {
    case .connection: "network"
    case .permissions: "lock.shield"
    case .identity: "key"
    case .approval: "checkmark.seal"
    case .devices: "laptopcomputer.and.iphone"
    case .backup: "externaldrive.badge.icloud"
    case .keyPackages: "person.badge.key"
    case .conversations: "bubble.left.and.bubble.right"
    }
  }
}

// MARK: - Actions

/// Something the person can do about a problem Chat Checkup found.
enum ChatCheckupAction: Equatable, Sendable, Identifiable {
  /// Turn encrypted chat on for this account.
  case turnOnChat
  /// Give the account's server the permissions encrypted chat needs.
  case allowAccess
  /// Erase this device's chat identity and set it up again. Always asks first.
  case resetThisDevice
  /// Open Backup & Recovery on its restore screen.
  case restoreBackup
  /// Open Backup & Recovery.
  case openBackup
  /// Open Devices.
  case openDevices
  /// Approve one of the account's devices that waits for this one.
  case approve(DeviceApprovalPeer)
  /// Run the checkup again.
  case checkAgain
  /// Begin signing out so a revoked device can sign back in cleanly.
  case signOut
  /// Open Account settings.
  case openAccountSettings

  var id: String {
    switch self {
    case .turnOnChat: "turnOnChat"
    case .allowAccess: "allowAccess"
    case .resetThisDevice: "resetThisDevice"
    case .restoreBackup: "restoreBackup"
    case .openBackup: "openBackup"
    case .openDevices: "openDevices"
    case .approve(let peer): "approve-\(peer.deviceId)"
    case .checkAgain: "checkAgain"
    case .signOut: "signOut"
    case .openAccountSettings: "openAccountSettings"
    }
  }

  var title: String {
    switch self {
    case .turnOnChat:
      String(localized: "Turn On Encrypted Chat", comment: "Chat Checkup button")
    case .allowAccess:
      String(localized: "Allow Access", comment: "Chat Checkup button that opens the server's permission page")
    case .resetThisDevice:
      String(localized: "Reset Chat on This Device", comment: "Chat Checkup button that resets this device's chat identity")
    case .restoreBackup:
      String(localized: "Restore Backup", comment: "Chat Checkup button")
    case .openBackup:
      String(localized: "Open Backup", comment: "Chat Checkup button")
    case .openDevices:
      String(localized: "Review Devices", comment: "Chat Checkup button")
    case .approve(let peer):
      String(localized: "Approve \(peer.displayName)", comment: "Chat Checkup button that approves another of the account's devices")
    case .checkAgain:
      String(localized: "Check Again", comment: "Chat Checkup button")
    case .signOut:
      String(localized: "Sign Out", comment: "Chat Checkup button to sign out a revoked device")
    case .openAccountSettings:
      String(localized: "Account Settings", comment: "Chat Checkup button to open Account settings")
    }
  }

  /// True for an action that erases something, which the screen styles as destructive.
  var isDestructive: Bool {
    if case .resetThisDevice = self { return true }
    return false
  }
}

// MARK: - Results

/// A problem only the person can fix.
struct ChatCheckupProblem: Equatable, Sendable {
  let title: String
  let message: String
  let actions: [ChatCheckupAction]
  /// True when nothing after this check can be looked at until it is fixed.
  let blocksLaterChecks: Bool
}

/// What one check found.
enum ChatCheckupResult: Equatable, Sendable {
  /// Nothing was wrong.
  case ok(String)
  /// Something was wrong and Chat Checkup fixed it.
  case fixed(String)
  /// Something is wrong and needs the person.
  case needsYou(ChatCheckupProblem)
  /// The check couldn't be done. Later checks still run.
  case couldntCheck(String)
  /// An earlier check found a problem that keeps this one from running.
  case notChecked

  var problem: ChatCheckupProblem? {
    if case .needsYou(let problem) = self { return problem }
    return nil
  }
}

struct ChatCheckupEntry: Equatable, Sendable, Identifiable {
  let item: ChatCheckupItem
  let result: ChatCheckupResult
  var id: String { item.rawValue }
}

/// Everything one run of Chat Checkup found, one entry per item, in order.
struct ChatCheckupReport: Equatable, Sendable {
  let entries: [ChatCheckupEntry]

  func result(for item: ChatCheckupItem) -> ChatCheckupResult? {
    entries.first { $0.item == item }?.result
  }

  /// The first problem that needs the person, which the screen puts at the top.
  var firstProblem: (item: ChatCheckupItem, problem: ChatCheckupProblem)? {
    for entry in entries {
      if let problem = entry.result.problem { return (entry.item, problem) }
    }
    return nil
  }

  var problemCount: Int {
    entries.filter { $0.result.problem != nil }.count
  }

  var fixedCount: Int {
    entries.filter {
      if case .fixed = $0.result { return true }
      return false
    }.count
  }

  /// True when every check ran and nothing needs the person.
  var isAllClear: Bool {
    entries.allSatisfy {
      switch $0.result {
      case .ok, .fixed: true
      case .needsYou, .couldntCheck, .notChecked: false
      }
    }
  }

  var headline: String {
    if isAllClear {
      return String(localized: "Encrypted chat is working", comment: "Chat Checkup headline when every check passed")
    }
    switch problemCount {
    case 0:
      return String(localized: "Some checks couldn’t run", comment: "Chat Checkup headline when nothing needs the person but a check couldn't run")
    case 1:
      return String(localized: "1 thing needs you", comment: "Chat Checkup headline with one problem")
    default:
      return String(localized: "\(problemCount) things need you", comment: "Chat Checkup headline with several problems")
    }
  }
}

// MARK: - Snapshot

/// What Chat Checkup read about this device, after it fixed what it could.
struct ChatCheckupSnapshot: Equatable, Sendable {
  enum Connection: Equatable, Sendable {
    case reachable
    /// Encrypted chat couldn't open on this device at all.
    case chatUnavailable
    /// The account's own server didn't answer.
    case accountServerUnreachable
    /// The account's server answered but the chat server didn't.
    case chatServerUnreachable
    /// The chat server answered but refused this device's signed requests.
    case deviceRefused
    /// The chat server does not recognize this device even after an automatic reconnect attempt.
    case deviceNotRegistered
    /// This device has no chat identity yet.
    case deviceNotSetUp
  }

  enum Permissions: Equatable, Sendable {
    case granted
    case missing
    case serverUnsupported
  }

  var chatEnabled: Bool
  var connection: Connection = .reachable
  var permissions: Permissions = .granted
  var identityMismatch = false
  /// Where this device stands on the account's device list. Nil when the list doesn't hold it.
  var approval: DeviceApprovalState?
  /// A backup restore on this device waits to publish, which is what approves it.
  var restoreQueued = false
  /// The account's other approved devices that haven't been used in a long time.
  var staleDevices: [DeviceApprovalPeer] = []
  /// Sibling devices flagged unrecognized by the chat library or key/witness cross-check.
  var unrecognizedDevices: [DeviceApprovalPeer] = []
  /// Sibling devices present only on the account's PDS without a matching chat server entry.
  var pdsOnlyDevices: [DeviceApprovalPeer] = []
  /// Sibling devices observed on the public firehose witness but hidden by the account's PDS.
  var witnessAnomalyDevices: [DeviceApprovalPeer] = []
  var backup: BackupHealthState?
  /// What Backup & Recovery says about `backup`.
  var backupMessage: String?
  /// The latest backup change still hasn't reached the account's server.
  var backupPublicationStalled = false
  /// How many keys this device has on the chat server for people to add it to new chats.
  var keyPackages: Int?
  /// Conversations the last sync couldn't update.
  var unsyncedConversations = 0
  /// What Chat Checkup fixed while it looked, by item.
  var fixes: [ChatCheckupItem: String] = [:]
}

// MARK: - Evaluation

enum ChatCheckup {
  /// Fewer keys than this and the chat library makes more (`KEY_PACKAGE_LOW_THRESHOLD`).
  static let lowKeyPackageCount = 10
  /// An approved device not used for this long is offered for removal.
  static let staleDeviceInterval: TimeInterval = 30 * 24 * 3600

  /// The account's other approved devices last used before `staleDeviceInterval`.
  static func staleDevices(
    currentDeviceId: String,
    rows: [OwnDeviceApprovalRow],
    now: Date
  ) -> [DeviceApprovalPeer] {
    let currentKey = currentDeviceId.lowercased()
    return rows
      .filter { $0.deviceId.lowercased() != currentKey && !$0.isFederatedGroupDevice && $0.isApproved }
      .filter { row in
        guard let lastUsed = row.lastActiveAt ?? row.createdAt else { return false }
        return now.timeIntervalSince(lastUsed) > staleDeviceInterval
      }
      .sorted { ($0.lastActiveAt ?? $0.createdAt ?? .distantPast) < ($1.lastActiveAt ?? $1.createdAt ?? .distantPast) }
      .map(DeviceApprovalPeer.init)
  }

  static func evaluate(
    _ snapshot: ChatCheckupSnapshot,
    now: Date = Date(),
    locale: Locale = .current,
    timeZone: TimeZone = .current
  ) -> ChatCheckupReport {
    var entries: [ChatCheckupEntry] = []
    var blocked = false
    for item in ChatCheckupItem.allCases {
      guard !blocked else {
        entries.append(ChatCheckupEntry(item: item, result: .notChecked))
        continue
      }
      let result = check(item, snapshot, now: now, locale: locale, timeZone: timeZone)
      if result.problem?.blocksLaterChecks == true {
        blocked = true
      }
      entries.append(ChatCheckupEntry(item: item, result: result))
    }
    return ChatCheckupReport(entries: entries)
  }

  private static func passed(_ item: ChatCheckupItem, _ snapshot: ChatCheckupSnapshot, _ message: String) -> ChatCheckupResult {
    if let fix = snapshot.fixes[item] { return .fixed(fix) }
    return .ok(message)
  }

  private static func check(
    _ item: ChatCheckupItem,
    _ snapshot: ChatCheckupSnapshot,
    now: Date,
    locale: Locale,
    timeZone: TimeZone
  ) -> ChatCheckupResult {
    switch item {
    case .connection: connection(snapshot)
    case .permissions: permissions(snapshot)
    case .identity: identity(snapshot)
    case .approval: approval(snapshot, now: now, locale: locale, timeZone: timeZone)
    case .devices: devices(snapshot)
    case .backup: backup(snapshot)
    case .keyPackages: keyPackages(snapshot)
    case .conversations: conversations(snapshot)
    }
  }

  private static func connection(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupResult {
    guard snapshot.chatEnabled else {
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "Encrypted chat is off", comment: "Chat Checkup problem"),
        message: String(localized: "Turn it on to check the rest. Your Bluesky messages work either way.", comment: "Chat Checkup problem"),
        actions: [.turnOnChat],
        blocksLaterChecks: true
      ))
    }
    switch snapshot.connection {
    case .reachable:
      return passed(.connection, snapshot, String(localized: "Catbird reached your account’s server.", comment: "Chat Checkup result"))
    case .chatUnavailable:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "Encrypted chat couldn’t start on this device", comment: "Chat Checkup problem"),
        message: String(localized: "Close Catbird, open it again, then check again.", comment: "Chat Checkup problem"),
        actions: [.checkAgain],
        blocksLaterChecks: true
      ))
    case .accountServerUnreachable:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "Couldn’t reach your account’s server", comment: "Chat Checkup problem"),
        message: String(localized: "Check your connection and try again.", comment: "Chat Checkup problem"),
        actions: [.checkAgain],
        blocksLaterChecks: true
      ))
    case .chatServerUnreachable:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "Couldn’t reach the chat server", comment: "Chat Checkup problem"),
        message: String(localized: "Check your connection and try again. If it keeps happening, the chat server may be down for a while.", comment: "Chat Checkup problem"),
        actions: [.checkAgain],
        blocksLaterChecks: true
      ))
    case .deviceRefused:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "The chat server didn’t accept this device", comment: "Chat Checkup problem"),
        message: String(localized: "It answered, but refused this device’s sign-in. Check that this device is still listed in Devices, then check again.", comment: "Chat Checkup problem"),
        actions: [.openDevices, .checkAgain],
        blocksLaterChecks: true
      ))
    case .deviceNotRegistered:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "This device isn’t registered with the chat server", comment: "Chat Checkup problem"),
        message: String(localized: "The chat server doesn’t recognize this device right now. Catbird tried to reconnect automatically and couldn’t. Check again in a moment, or reset encrypted chat on this device to start fresh.", comment: "Chat Checkup problem"),
        actions: [.checkAgain, .resetThisDevice],
        blocksLaterChecks: true
      ))
    case .deviceNotSetUp:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "This device isn’t set up for encrypted chat yet", comment: "Chat Checkup problem"),
        message: String(localized: "Close Catbird, open it again, then check again. Catbird sets this device up when it starts.", comment: "Chat Checkup problem"),
        actions: [.checkAgain],
        blocksLaterChecks: true
      ))
    }
  }

  private static func permissions(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupResult {
    switch snapshot.permissions {
    case .granted:
      return passed(.permissions, snapshot, String(localized: "Catbird has the permissions encrypted chat needs.", comment: "Chat Checkup result"))
    case .missing:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "Allow encrypted chat", comment: "Chat Checkup problem"),
        message: String(localized: "Catbird needs your permission to keep your encrypted chats and their backup on your account’s server. You’ll confirm on your server’s page.", comment: "Chat Checkup problem"),
        actions: [.allowAccess],
        blocksLaterChecks: true
      ))
    case .serverUnsupported:
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "Your account’s server doesn’t support encrypted chat yet", comment: "Chat Checkup problem"),
        message: String(localized: "Your Bluesky messages still work as usual.", comment: "Chat Checkup problem"),
        actions: [.checkAgain],
        blocksLaterChecks: true
      ))
    }
  }

  private static func identity(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupResult {
    if snapshot.identityMismatch {
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "This device’s key doesn’t match your account", comment: "Chat Checkup problem"),
        message: String(localized: "Your account has a different key for this device, so it can’t read or send encrypted chats. Resetting sets chat up again here. Then restore your backup or approve this device from another one.", comment: "Chat Checkup problem"),
        actions: [.resetThisDevice],
        blocksLaterChecks: true
      ))
    }
    if snapshot.approval == .revoked {
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "This device was removed from encrypted chat", comment: "Chat Checkup problem"),
        message: String(localized: "Resetting sets chat up again here as a new device. Then restore your backup or approve it from another device.", comment: "Chat Checkup problem"),
        actions: [.resetThisDevice],
        blocksLaterChecks: true
      ))
    }
    return passed(.identity, snapshot, String(localized: "This device’s key matches your account.", comment: "Chat Checkup result"))
  }

  private static func approval(
    _ snapshot: ChatCheckupSnapshot,
    now: Date,
    locale: Locale,
    timeZone: TimeZone
  ) -> ChatCheckupResult {
    guard let state = snapshot.approval else {
      return .couldntCheck(String(localized: "Your account’s device list doesn’t show this device yet.", comment: "Chat Checkup result"))
    }
    guard let copy = DeviceApprovalCopy.make(
      for: state,
      restoreQueued: snapshot.restoreQueued,
      now: now,
      locale: locale,
      timeZone: timeZone
    ) else {
      return passed(.approval, snapshot, String(localized: "This device is approved.", comment: "Chat Checkup result"))
    }
    let actions = [copy.primary, copy.secondary].compactMap { $0 }.map { action(for: $0) }
    return .needsYou(ChatCheckupProblem(
      title: copy.title,
      message: copy.message,
      actions: actions.contains(.checkAgain) || !state.isPending ? actions : actions + [.checkAgain],
      blocksLaterChecks: state.isPending
    ))
  }

  private static func action(for approvalAction: DeviceApprovalCopy.Action) -> ChatCheckupAction {
    switch approvalAction {
    case .restoreBackup: .restoreBackup
    case .approve(let peer): .approve(peer)
    case .reviewDevices: .openDevices
    case .checkAgain: .checkAgain
    case .signOut: .signOut
    case .openAccountSettings: .openAccountSettings
    }
  }

  private static func devices(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupResult {
    if !snapshot.witnessAnomalyDevices.isEmpty {
      return witnessAnomalyDevicesResult(count: snapshot.witnessAnomalyDevices.count)
    }
    if !snapshot.unrecognizedDevices.isEmpty || !snapshot.pdsOnlyDevices.isEmpty {
      let flagged = snapshot.unrecognizedDevices.isEmpty ? snapshot.pdsOnlyDevices : snapshot.unrecognizedDevices
      return unrecognizedDevicesResult(flagged: flagged)
    }
    guard let first = snapshot.staleDevices.first else {
      return passed(
        .devices, snapshot,
        String(localized: "No old devices are left on your account.", comment: "Chat Checkup result"))
    }
    let title =
      snapshot.staleDevices.count == 1
      ? String(localized: "\(first.displayName) hasn’t been used in over a month", comment: "Chat Checkup problem")
      : String(
        localized: "\(snapshot.staleDevices.count) devices haven’t been used in over a month",
        comment: "Chat Checkup problem")
    return .needsYou(
      ChatCheckupProblem(
        title: title,
        message: String(
          localized: "Remove any you don’t use anymore, so only your current devices can read your chats.",
          comment: "Chat Checkup problem"),
        actions: [.openDevices],
        blocksLaterChecks: false
      ))
  }

  private static func witnessAnomalyDevicesResult(count: Int) -> ChatCheckupResult {
    let title =
      count == 1
      ? String(
        localized: "Firehose witness detected a hidden device",
        comment: "Chat Checkup witness split-view anomaly title"
      )
      : String(
        localized: "Firehose witness detected \(count) hidden devices",
        comment: "Chat Checkup witness split-view anomaly title"
      )
    return .needsYou(
      ChatCheckupProblem(
        title: title,
        message: String(
          localized:
            "The public firehose witness saw an active device that your account server did not list. Open Devices and remove any device you don’t recognize immediately.",
          comment: "Chat Checkup witness split-view anomaly message"
        ),
        actions: [.openDevices],
        blocksLaterChecks: false
      )
    )
  }

  private static func unrecognizedDevicesResult(flagged: [DeviceApprovalPeer]) -> ChatCheckupResult {
    let first = flagged[0]
    let title =
      flagged.count == 1
      ? String(
        localized: "\(first.displayName) is unrecognized",
        comment: "Chat Checkup unrecognized device title"
      )
      : String(
        localized: "\(flagged.count) unrecognized devices on your account",
        comment: "Chat Checkup unrecognized devices title"
      )
    return .needsYou(
      ChatCheckupProblem(
        title: title,
        message: String(
          localized:
            "Review your devices and remove any you don’t recognize so only your devices can read your encrypted chats.",
          comment: "Chat Checkup unrecognized device message"
        ),
        actions: [.openDevices],
        blocksLaterChecks: false
      )
    )
  }

  private static func backup(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupResult {
    guard let state = snapshot.backup else {
      return .couldntCheck(String(localized: "Catbird couldn’t read this device’s backup status.", comment: "Chat Checkup result"))
    }
    let message = snapshot.backupMessage ?? state.headline
    switch state {
    case .healthy, .settingUp:
      if snapshot.backupPublicationStalled {
        return .needsYou(ChatCheckupProblem(
          title: String(localized: "Your latest backup change hasn’t reached your server", comment: "Chat Checkup problem"),
          message: String(localized: "Catbird sent it again and your server still didn’t take it. Check again in a few minutes.", comment: "Chat Checkup problem"),
          actions: [.checkAgain, .openBackup],
          blocksLaterChecks: false
        ))
      }
      return passed(.backup, snapshot, message)
    case .needsRestore:
      return .needsYou(ChatCheckupProblem(
        title: state.headline,
        message: message,
        actions: [.restoreBackup],
        blocksLaterChecks: false
      ))
    case .refreshRecommended, .needsProtection, .attentionRequired, .off, .statusUnavailable, .awaitingApprovalUnlock, .backupUnsupportedOnServer:
      return .needsYou(ChatCheckupProblem(
        title: state.headline,
        message: message,
        actions: [.openBackup],
        blocksLaterChecks: false
      ))
    case .deviceIdentityMismatch:
      return .needsYou(ChatCheckupProblem(
        title: state.headline,
        message: message,
        actions: [.resetThisDevice],
        blocksLaterChecks: false
      ))
    case .unavailable:
      return .couldntCheck(message)
    }
  }

  private static func keyPackages(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupResult {
    guard let count = snapshot.keyPackages else {
      return .couldntCheck(String(localized: "Catbird couldn’t read how many keys this device has for new chats.", comment: "Chat Checkup result"))
    }
    if count == 0 {
      return .needsYou(ChatCheckupProblem(
        title: String(localized: "This device has no keys for new chats", comment: "Chat Checkup problem"),
        message: String(localized: "People can’t add this device to new chats until it has some. Catbird asked for more. Check again in a minute.", comment: "Chat Checkup problem"),
        actions: [.checkAgain],
        blocksLaterChecks: false
      ))
    }
    if count < lowKeyPackageCount {
      return passed(.keyPackages, snapshot, String(localized: "\(count) keys are ready for new chats, and Catbird is making more.", comment: "Chat Checkup result"))
    }
    return passed(.keyPackages, snapshot, String(localized: "\(count) keys are ready for new chats.", comment: "Chat Checkup result"))
  }

  private static func conversations(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupResult {
    let count = snapshot.unsyncedConversations
    guard count > 0 else {
      return passed(.conversations, snapshot, String(localized: "All your encrypted conversations are up to date.", comment: "Chat Checkup result"))
    }
    let title = count == 1
      ? String(localized: "1 conversation couldn’t update", comment: "Chat Checkup problem")
      : String(localized: "\(count) conversations couldn’t update", comment: "Chat Checkup problem")
    return .needsYou(ChatCheckupProblem(
      title: title,
      message: String(localized: "Catbird tried again and it still didn’t go through. Its newest messages may be missing until it does. Check again in a few minutes.", comment: "Chat Checkup problem"),
      actions: [.checkAgain],
      blocksLaterChecks: false
    ))
  }
}
