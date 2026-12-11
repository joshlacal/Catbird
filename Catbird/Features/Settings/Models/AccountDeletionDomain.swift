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
  /// The destination never carries account or session details.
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
  /// strictly HTTPS, valid non-empty host, and zero embedded credentials, query, or fragment.
  static func isSafeDirectPDSEndpoint(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty,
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

enum PDSDirectDeletionError: Error, LocalizedError, Equatable, Sendable {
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

/// Normalization and format validation for Bluesky / AT Protocol email deletion confirmation codes.
///
/// Bluesky PDS instances issue 10-character alphanumeric confirmation codes formatted as `XXXXX-XXXXX`.
enum AccountDeletionConfirmationCode {
  enum ValidationResult: Equatable, Sendable {
    case valid(normalized: String, compact: String)
    case empty
    case malformed
  }

  private static let dashCharacters: Set<Unicode.Scalar> = [
    Unicode.Scalar(0x2D),   // '-' HYPHEN-MINUS
    Unicode.Scalar(0x2013), // '–' EN DASH
    Unicode.Scalar(0x2014), // '—' EM DASH
  ]

  /// Removes all leading, trailing, and internal whitespace characters.
  static func stripWhitespace(_ raw: String) -> String {
    String(raw.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
  }

  /// Removes all whitespace and dash characters (`-`, `–`, `—`) from a confirmation code.
  static func stripWhitespaceAndDashes(_ raw: String) -> String {
    String(
      raw.unicodeScalars.filter { scalar in
        !CharacterSet.whitespacesAndNewlines.contains(scalar) && !dashCharacters.contains(scalar)
      }
    )
  }

  /// Normalizes a confirmation code by stripping all internal and outer whitespace and,
  /// when the stripped alphanumeric core matches the 10-character Bluesky format,
  /// formatting it canonically as `XXXXX-XXXXX`.
  static func normalize(_ raw: String) -> String {
    let compact = stripWhitespaceAndDashes(raw)
    guard !compact.isEmpty else { return "" }
    if compact.count == 10 && compact.unicodeScalars.allSatisfy(isASCIIAlphanumeric) {
      let splitIndex = compact.index(compact.startIndex, offsetBy: 5)
      return "\(compact[..<splitIndex])-\(compact[splitIndex...])"
    }
    return stripWhitespace(raw)
  }

  /// Validates that the confirmation code matches Bluesky's expected 10-character alphanumeric
  /// (`XXXXX-XXXXX`) format after stripping spaces and dashes.
  static func validate(_ raw: String) -> ValidationResult {
    let compact = stripWhitespaceAndDashes(raw)
    guard !compact.isEmpty else { return .empty }
    guard compact.count == 10, compact.unicodeScalars.allSatisfy(isASCIIAlphanumeric) else {
      return .malformed
    }
    let splitIndex = compact.index(compact.startIndex, offsetBy: 5)
    let normalized = "\(compact[..<splitIndex])-\(compact[splitIndex...])"
    return .valid(normalized: normalized, compact: compact)
  }

  /// Returns `true` when `raw` is a valid Bluesky deletion confirmation code.
  static func isValid(_ raw: String) -> Bool {
    if case .valid = validate(raw) {
      return true
    }
    return false
  }

  private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (v >= 0x30 && v <= 0x39)
      || (v >= 0x41 && v <= 0x5A)
      || (v >= 0x61 && v <= 0x7A)
  }
}

/// Retained for source compatibility with callers that explicitly pass consent.
enum HostedAccountDeletionRemoteErasureConsent: Sendable {
  case explicitlyConfirmed
}

/// Safe destructive sequencing for hosted account deletion.
///
/// 1. Validates credentials and obtains a short-lived, single-use erasure capability while the
///    account's OAuth session is still live, without modifying any remote or local chat data.
/// 2. Best-effort clears Circles while the session is live.
/// 3. Calls `com.atproto.server.deleteAccount` on the PDS first. If the PDS rejects the code
///    (`InvalidToken`, `ExpiredToken`) or fails with a network error, the unused erasure
///    capability is revoked/discarded and all encrypted chat backups remain intact.
/// 4. Only after HTTP 2xx from `deleteHostedAccount`, persists the erasure capability receipt,
///    redeems it to erase remote encrypted backups, clears the receipt on confirmation (or
///    leaves it persisted in Keychain for next-launch retry), and wipes remaining local data.
@MainActor
enum HostedAccountDeletionSequence {
  static func run<Session, Capability>(
    password: String,
    confirmationToken: String,
    remoteErasureConsent: HostedAccountDeletionRemoteErasureConsent = .explicitlyConfirmed,
    authenticateHostedAccount: () async throws -> Session,
    prepareRemoteErasureCapability: () async throws -> Capability,
    revokeRemoteErasureCapability: (Capability) async -> Void = { _ in },
    eraseCircles: () async -> Void = {},
    deleteHostedAccount: (Session, String) async throws -> Void,
    persistPendingErasureCapability: (Capability) async throws -> Void = { _ in },
    eraseRemoteEncryptedData: (Capability) async throws -> Void,
    clearPendingErasureCapability: (Capability) async -> Void = { _ in },
    eraseRemainingLocalData: () async throws -> Void
  ) async throws {
    let normalizedToken = AccountDeletionConfirmationCode.normalize(confirmationToken)
    guard !normalizedToken.isEmpty else {
      throw PDSDirectDeletionError.missingConfirmationToken
    }
    guard !password.isEmpty else {
      throw PDSDirectDeletionError.missingPassword
    }
    switch remoteErasureConsent {
    case .explicitlyConfirmed:
      break
    }

    let session = try await authenticateHostedAccount()
    let capability = try await prepareRemoteErasureCapability()
    // Best effort: the PDS deletion below removes the same data.
    await eraseCircles()

    do {
      try await deleteHostedAccount(session, normalizedToken)
    } catch {
      await revokeRemoteErasureCapability(capability)
      throw error
    }

    // PDS confirmed permanent deletion (HTTP 2xx). Persist the capability before redeeming so
    // any connectivity loss or pending peer confirmation is safely retried on next launch.
    try await persistPendingErasureCapability(capability)
    do {
      try await eraseRemoteEncryptedData(capability)
      await clearPendingErasureCapability(capability)
    } catch {
      // Leave capability persisted in Keychain for next-launch retry.
    }
    try await eraseRemainingLocalData()
  }

  /// Convenience overload for callers that do not pass an explicit capability object.
  static func run<Session>(
    password: String,
    confirmationToken: String,
    remoteErasureConsent: HostedAccountDeletionRemoteErasureConsent = .explicitlyConfirmed,
    authenticateHostedAccount: () async throws -> Session,
    eraseCircles: () async -> Void = {},
    eraseRemoteEncryptedData: () async throws -> Void,
    deleteHostedAccount: (Session, String) async throws -> Void,
    eraseRemainingLocalData: () async throws -> Void
  ) async throws {
    try await run(
      password: password,
      confirmationToken: confirmationToken,
      remoteErasureConsent: remoteErasureConsent,
      authenticateHostedAccount: authenticateHostedAccount,
      prepareRemoteErasureCapability: { () },
      revokeRemoteErasureCapability: { _ in },
      eraseCircles: eraseCircles,
      deleteHostedAccount: deleteHostedAccount,
      persistPendingErasureCapability: { _ in },
      eraseRemoteEncryptedData: { _ in try await eraseRemoteEncryptedData() },
      clearPendingErasureCapability: { _ in },
      eraseRemainingLocalData: eraseRemainingLocalData
    )
  }
}

