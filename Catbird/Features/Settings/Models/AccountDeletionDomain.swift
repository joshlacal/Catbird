import Foundation

/// A local handoff to the provider's account settings, never a deletion request.
struct AccountDeletionTarget: Identifiable, Equatable {
  enum Purpose: Equatable {
    case manageAccount
    case eraseCatbirdData
    case deletionOptions
  }
  let id = UUID()
  let did: String
  let handle: String?
  let accountRevision: UInt64
  var purpose: Purpose = .deletionOptions
  var managementAction: AccountManagementPageResolver.Action = .general
}

struct AccountDeletionFlow {
  enum Phase: Equatable {
    case ready
    case opening(UUID)
    case opened
    case failed
    case unavailable
    case accountChanged
    case cancelled
  }

  struct OpeningAttempt {
    let id: UUID
    let url: URL
  }

  let target: AccountDeletionTarget
  private(set) var phase = Phase.ready
  /// The provider may receive a public login hint. No credential is passed.
  private(set) var destination: AccountManagementPageResolver.Destination?

  var isResolvingDestination: Bool { phase == .ready && destination == nil }

  var canOpen: Bool {
    guard destination != nil else { return false }
    switch phase {
    case .ready, .opened, .failed:
      return !target.did.isEmpty
    case .opening, .unavailable, .accountChanged, .cancelled:
      return false
    }
  }

  /// Verifies destination URL safety: HTTPS, valid host, no credentials/fragments,
  /// and only permits a scoped login_hint query parameter while rejecting sensitive tokens.
  static func isSafeDestinationURL(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty,
          components.user == nil, components.password == nil,
          components.fragment == nil else {
      return false
    }
    if let queryItems = components.queryItems {
      guard queryItems.count == 1,
            let item = queryItems.first,
            item.name == "login_hint",
            let value = item.value, !value.isEmpty else {
        return false
      }
    }
    return true
  }

  /// Verifies a resolved hosting PDS origin for direct non-OAuth deletion XRPC calls:
  /// strictly HTTPS, valid non-empty public host, and zero embedded credentials, query, or fragment.
  static func isSafeDirectPDSEndpoint(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty,
      !WebFetchURLPolicy.isBlockedHostName(host),
          components.user == nil, components.password == nil,
          components.query == nil,
          components.fragment == nil
    else {
      return false
    }
    return true
  }

  /// Late discovery cannot attach a destination to a changed or cancelled account context.
  mutating func resolveDestination(
    _ result: AccountManagementPageResolver.Destination?,
    currentDID: String,
    currentRevision: UInt64
  ) {
    accountDidChange(to: currentDID, revision: currentRevision)
    guard phase == .ready, destination == nil else { return }
    guard let result else {
      phase = .unavailable
      return
    }
    guard Self.isSafeDestinationURL(result.url) else {
      phase = .unavailable
      return
    }
    destination = result
  }

  mutating func prepareToOpen(currentDID: String, currentRevision: UInt64) -> OpeningAttempt? {
    accountDidChange(to: currentDID, revision: currentRevision)
    guard canOpen, let destination else { return nil }
    let attempt = OpeningAttempt(id: UUID(), url: destination.url)
    phase = .opening(attempt.id)
    return attempt
  }

  mutating func finishOpening(_ attemptID: UUID, accepted: Bool, currentDID: String, currentRevision: UInt64) {
    guard phase == .opening(attemptID) else { return }
    accountDidChange(to: currentDID, revision: currentRevision)
    guard phase == .opening(attemptID) else { return }
    // OS acceptance of a URL is not confirmation of provider account deletion.
    phase = accepted ? .opened : .failed
  }

  mutating func accountDidChange(to currentDID: String, revision: UInt64) {
    guard phase != .cancelled else { return }
    if target.did.isEmpty || currentDID != target.did || revision != target.accountRevision {
      phase = .accountChanged
      destination = nil
    }
  }

  mutating func cancel() {
    phase = .cancelled
  }
}

enum PDSDirectDeletionError: Error, UserFacingLocalizedError, Equatable, Sendable {
  case invalidPDSEndpoint
  case missingPassword
  case missingConfirmationToken
  case authFactorTokenRequired(message: String)
  case invalidCredentials(statusCode: Int, errorCode: String?, message: String?)
  case expiredToken(message: String?)
  case invalidToken(message: String?)
  case pdsRejected(statusCode: Int, errorCode: String?, message: String?)

  var errorDescription: String? {
    switch self {
    case .invalidPDSEndpoint:
      return String(localized: "Your hosting provider endpoint is invalid or insecure.", comment: "Account deletion error when PDS URL is invalid.")
    case .missingPassword:
      return String(localized: "Enter your account password to continue.", comment: "Account deletion validation error.")
    case .missingConfirmationToken:
      return String(localized: "Enter the confirmation code sent to your email.", comment: "Account deletion validation error.")
    case .authFactorTokenRequired:
      return String(localized: "Two-factor sign-in is enabled on your account. Check your email for a 2FA code, enter it above, and try again.", comment: "Account deletion error when 2FA code is required.")
    case .invalidCredentials(_, _, let message):
      if let message, !message.isEmpty {
        return String(localized: "Incorrect password or credentials (\(message)). If your hosting provider uses passwordless OAuth only, use the provider website option below.", comment: "Account deletion error when credentials fail — variable is the server message.")
      }
      return String(localized: "Incorrect account password. Verify your password or use the provider website option below if your provider uses passwordless sign-in.", comment: "Account deletion error when password is wrong.")
    case .expiredToken:
      return String(localized: "That confirmation code has expired. Request a new email confirmation code and try again.", comment: "Account deletion error when confirmation code expired.")
    case .invalidToken:
      return String(localized: "That confirmation code is invalid. Check the code from your email and try again.", comment: "Account deletion error when confirmation code is invalid.")
    case .pdsRejected(let statusCode, _, let message):
      if let message, !message.isEmpty {
        return String(localized: "Your hosting provider declined the deletion request (HTTP \(statusCode): \(message)).", comment: "Account deletion error — first variable is HTTP status code, second is server message.")
      }
      return String(localized: "Your hosting provider declined the deletion request (HTTP \(statusCode)).", comment: "Account deletion error — variable is HTTP status code.")
    }
  }
}

/// Normalization and client-side format validation for AT Protocol / Bluesky email deletion
/// confirmation codes (typically `XXXXX-XXXXX`).
enum AccountDeletionConfirmationCode {
  private static let dashCharacters: Set<Character> = ["-", "\u{2013}", "\u{2014}"]
  private static let expectedAlphanumericLength = 10

  /// Removes all internal and outer whitespace and dashes.
  static func strippedAlphanumerics(_ raw: String) -> String {
    String(
      raw.filter { char in
        !char.isWhitespace && !char.isNewline && !dashCharacters.contains(char)
      }
    )
  }

  /// Strips all internal and outer whitespace and dashes, and formats valid 10-character
  /// Bluesky codes into the canonical `XXXXX-XXXXX` wire format expected by the PDS.
  static func normalize(_ raw: String) -> String {
    let stripped = strippedAlphanumerics(raw)
    guard stripped.count == expectedAlphanumericLength,
          stripped.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
    else {
      return stripped
    }
    return "\(stripped.prefix(5))-\(stripped.suffix(5))"
  }

  /// Validates that the confirmation code contains only whitespace, dashes, and ASCII
  /// alphanumerics, and yields the expected 10-character Bluesky confirmation token length.
  static func isValid(_ raw: String) -> Bool {
    let containsOnlyAllowedCharacters = raw.allSatisfy { char in
      char.isWhitespace
        || char.isNewline
        || dashCharacters.contains(char)
        || (char.isASCII && (char.isLetter || char.isNumber))
    }
    guard containsOnlyAllowedCharacters else { return false }
    let stripped = strippedAlphanumerics(raw)
    return stripped.count == expectedAlphanumericLength
  }

  /// Validates and normalizes a user-supplied confirmation code before submission.
  static func validated(_ raw: String) throws -> String {
    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw PDSDirectDeletionError.missingConfirmationToken
    }
    guard isValid(raw) else {
      throw PDSDirectDeletionError.invalidToken(message: nil)
    }
    return normalize(raw)
  }
}

/// Classification of an account's Encrypted Chat enrollment status before destructive deletion.
enum AccountDeletionChatPreflightState: Equatable, Sendable {
  /// Verified no local MLS artifacts/enrollment and zero remote registered chat devices.
  case notEnrolled
  /// Account is enrolled in Encrypted Chat and this device is authorized for remote erasure.
  case approvedOnThisDevice
  /// Account has local MLS state or remote registered chat devices, but this device is not
  /// approved to perform remote encrypted chat erasure.
  case requiresDeviceApproval
  /// Remote chat device enrollment could not be verified (offline, server error, or missing session).
  /// Fail-closed: never treated as `notEnrolled`.
  case verificationUnavailable
}

/// Outcome of `HostedAccountDeletionSequence.run`.
enum HostedAccountDeletionOutcome: Equatable, Sendable {
  /// PDS account deletion, remote encrypted backup erasure (if applicable), and local cleanup all completed.
  case completed
  /// PDS account deletion and local cleanup completed, while remote encrypted backup erasure
  /// was persisted in the Keychain for automatic retry on next launch.
  case completedWithPendingRemoteErasure
}

/// Safe destructive ordering for hosted account deletion.
///
/// 1. Validates credentials (`authenticateHostedAccount`).
/// 2. When `requiresRemoteErasure` is true, obtains a short-lived, single-use Labyrinth erasure
///    capability while the OAuth session is live (`prepareRemoteErasure`) without destroying any
///    remote encrypted backups. Verified `notEnrolled` accounts pass `requiresRemoteErasure: false`
///    (or return `nil`) to skip remote Labyrinth erasure cleanly.
/// 3. Performs best-effort Circle cleanup (`eraseCircles`).
/// 4. Executes `com.atproto.server.deleteAccount` (`deleteHostedAccount`). If the PDS rejects the
///    confirmation code (`InvalidToken`, `ExpiredToken`) or fails transiently, revokes/discards any
///    unused capability and leaves all remote encrypted backups and local state intact.
/// 5. Immediately after PDS HTTP 2xx, if a capability was obtained, persists the erasure capability
///    in the Keychain (`persistPendingErasure`), redeems it (`eraseRemoteEncryptedData`), and purges
///    the receipt (`clearPendingErasure`) once every delivery service confirms erasure. If redemption
///    fails transiently, the receipt stays in the Keychain for retry on next launch.
/// 6. Erases remaining local Catbird data (`eraseRemainingLocalData`).
@MainActor
enum HostedAccountDeletionSequence {
  @discardableResult
  static func run<Session, Capability>(
    password: String,
    confirmationToken: String,
    requiresRemoteErasure: Bool = true,
    authenticateHostedAccount: () async throws -> Session,
    prepareRemoteErasure: () async throws -> Capability?,
    revokeRemoteErasure: (Capability) async -> Void = { _ in },
    eraseCircles: () async -> Void = {},
    deleteHostedAccount: (Session, String) async throws -> Void,
    persistPendingErasure: (Capability) throws -> Void = { _ in },
    eraseRemoteEncryptedData: (Capability) async throws -> Void,
    clearPendingErasure: (Capability) -> Void = { _ in },
    eraseRemainingLocalData: () async throws -> Void
  ) async throws -> HostedAccountDeletionOutcome {
    let normalizedToken = try AccountDeletionConfirmationCode.validated(confirmationToken)
    guard !password.isEmpty else {
      throw PDSDirectDeletionError.missingPassword
    }

    let session = try await authenticateHostedAccount()
    let capability: Capability? =
      if requiresRemoteErasure {
        try await prepareRemoteErasure()
      } else {
        nil
      }

    // Best effort: the PDS deletion below removes the same data.
    await eraseCircles()

    do {
      try await deleteHostedAccount(session, normalizedToken)
    } catch {
      if let capability {
        await revokeRemoteErasure(capability)
      }
      throw error
    }

    var remoteErasureConfirmed = true
    if let capability {
      try? persistPendingErasure(capability)

      do {
        try await eraseRemoteEncryptedData(capability)
        clearPendingErasure(capability)
      } catch {
        // PDS deletion already succeeded; retain the Keychain receipt for retry on next launch.
        remoteErasureConfirmed = false
      }
    }

    try await eraseRemainingLocalData()
    return remoteErasureConfirmed ? .completed : .completedWithPendingRemoteErasure
  }
}

