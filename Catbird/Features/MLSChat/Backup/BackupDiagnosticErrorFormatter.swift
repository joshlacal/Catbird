import Foundation

/// Plain-language presentation of an encrypted-backup failure, with an optional raw technical
/// string kept strictly for collapsed diagnostic details.
struct FormattedBackupDiagnosticError: Equatable, Sendable {
  let summary: String
  let technicalDetail: String?
}

/// Translates raw Rust/UniFFI backup error descriptions (`Internal(message: ...)`,
/// `InvalidInput(message: ...)`, `OperationNotSupported(message: ...)`, etc.) into clear,
/// user-readable copy while preserving the raw string for collapsible diagnostics.
enum BackupDiagnosticErrorFormatter {
  private static let missingAtprotoKemTokens = [
    "labyrinthmissingatprotokem",
    "native_space_writer_missing_atproto_kem",
    "missing_atproto_kem",
    "missing #atproto_kem",
  ]

  private static let internalOnlyTokens = [
    "space 0:",
    "no error name",
    "native_space_",
    "rusqlite",
    "sqlcipher",
    "uniffi",
    "mlserror",
    "ownermailbox",
    "purgemailbox",
    "deletespace",
    "createspace",
    "storage backend error",
  ]

  private static let rustVariantPrefixes = [
    "CatbirdMLS.MlsError.",
    "MlsError.",
    "Internal",
    "InvalidInput",
    "InvalidState",
    "OperationNotSupported",
    "StorageError",
    "NetworkError",
    "Cryptography",
    "ApiError",
    "SyncIncomplete",
  ]

  private static let leadingDiagnosticPrefixes = [
    "operation not supported:",
    "internal error:",
    "invalid input:",
    "invalid state:",
    "api error:",
    "storage backend error:",
    "labyrinth:",
    "labyrinthmissingatprotokem:",
  ]

  static func isMissingAtprotoKem(_ raw: String?) -> Bool {
    guard let raw, !raw.isEmpty else { return false }
    let lower = raw.lowercased()
    return missingAtprotoKemTokens.contains { lower.contains($0) }
  }

  static func isMissingAtprotoKem(_ error: Error) -> Bool {
    isMissingAtprotoKem("\(String(describing: error)) \(error.localizedDescription)")
  }

  static func format(
    error: Error,
    approvalState: DeviceApprovalState? = nil,
    isPendingDeviceApproval: Bool = false
  ) -> FormattedBackupDiagnosticError {
    let raw = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
    let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    if let refusal = BackupHubViewModel.backupRefusalMessage(
      for: error,
      approvalState: approvalState,
      isPendingDeviceApproval: isPendingDeviceApproval
    ) {
      return FormattedBackupDiagnosticError(
        summary: refusal,
        technicalDetail: technicalDetail(from: raw, summary: refusal)
      )
    }
    let combined = raw == localized ? raw : "\(raw) \(localized)"
    return formatInternal(raw: raw, fallbackText: localized, combinedLower: combined.lowercased())
  }

  static func format(
    rawMessage: String,
    establishedMailbox: String? = nil,
    accountDID: String? = nil
  ) -> FormattedBackupDiagnosticError {
    let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    // The mailbox URI in status is cached. Only identify a possible cutover
    // when the current operation also failed to find the mailbox or epoch.
    if let accountDID, !accountDID.isEmpty,
      establishedMailbox == "at:space/\(accountDID)/blue.catbird.labyrinth.mailbox/self",
      ["labyrinth: not found: space", "labyrinth: not found: epoch"].contains(where: trimmed.lowercased().contains)
    {
      return FormattedBackupDiagnosticError(
        summary: String(
          localized:
            "Catbird couldn’t find the matching backup on your server. This device remembers an earlier mailbox. Keep this device signed in and contact support before starting over. A fresh backup would erase your existing backup."
        ),
        technicalDetail: trimmed
      )
    }
    return formatInternal(raw: trimmed, fallbackText: trimmed, combinedLower: trimmed.lowercased())
  }

  private static func formatInternal(
    raw: String,
    fallbackText: String,
    combinedLower: String
  ) -> FormattedBackupDiagnosticError {
    if let known = knownSummary(forLowercased: combinedLower) {
      return FormattedBackupDiagnosticError(
        summary: known,
        technicalDetail: technicalDetail(from: raw, summary: known)
      )
    }

    let unwrapped = unwrapRustEnumMessage(from: raw)
    let cleaned = stripDiagnosticPrefixes(from: unwrapped.isEmpty ? fallbackText : unwrapped)
    let cleanedLower = cleaned.lowercased()

    if cleaned.isEmpty
      || internalOnlyTokens.contains(where: { cleanedLower.contains($0) })
      || looksLikeRawRustDebug(cleaned)
    {
      let generic = String(
        localized: "Encrypted backup couldn’t finish right now. Try again in a moment.",
        comment: "Fallback plain-language error when an encrypted backup operation fails with an internal engine error"
      )
      return FormattedBackupDiagnosticError(
        summary: generic,
        technicalDetail: technicalDetail(from: raw, summary: generic)
      )
    }

    let polished = sentenceCased(cleaned)
    return FormattedBackupDiagnosticError(
      summary: polished,
      technicalDetail: technicalDetail(from: raw, summary: polished)
    )
  }

  static func unreadableSessionSummary(forLowercased lower: String) -> String? {
    if lower.contains("malformed input: state truncated") || lower.contains("malformed input: ambiguous v4 state") {
      return String(
        localized:
          "Catbird couldn’t read the backup information on this device. Check for an app update before trying again. Starting a fresh backup would erase your existing backup.",
        comment: "The local encrypted backup session could not be decoded. Starting over is destructive."
      )
    }
    return nil
  }

  private static func knownSummary(forLowercased lower: String) -> String? {
    if let summary = unreadableSessionSummary(forLowercased: lower) { return summary }
    if missingAtprotoKemTokens.contains(where: { lower.contains($0) }) {
      return String(
        localized: "Encrypted chat backups aren’t supported on this account’s server yet because it doesn’t publish an account encryption key (#atproto_kem).",
        comment: "Plain-language backup error when the account's DID document lacks #atproto_kem"
      )
    }
    if lower.contains("labyrinth: recovery code is invalid") {
      return String(
        localized:
          "That recovery code doesn’t open your current backup. Check it for typos. If you started a fresh backup after saving this code, it belongs to the old backup and won’t work anymore.",
        comment:
          "The entered recovery code matches no recovery method in the current backup. A typo and a code from a deleted backup look the same."
      )
    }
    if lower.contains("already has history") || lower.contains("restore it with a passkey") {
      return String(
        localized: "This account already has an encrypted backup. Restore it with a passkey, another device, or a recovery code before backing up from this device.",
        comment: "Plain-language backup error when a fresh device attempts to initialize a backup while server history already exists"
      )
    }
    if lower.contains("chat device directory omits or revokes a live shared mls group leaf")
      || (lower.contains("sender archive prerequisite") && lower.contains("mls group leaf"))
      || lower.contains("omitted_from_ds")
      || lower.contains("revoked_on_ds_without_pds_revocation")
      || lower.contains("omitted_from_pds")
    {
      return String(
        localized: "Backup paused because another participant’s device directory doesn’t match an existing encrypted group on this device. Open Technical Details for diagnostics, or try backing up again after their devices sync.",
        comment: "Plain-language backup error when a peer's live MLS group leaf does not match the chat device directory"
      )
    }
    if lower.contains("ratelimited") || lower.contains("rate limited") || lower.contains("http 429") {
      return String(
        localized: "The server is temporarily rate-limiting backup requests. Catbird will retry automatically in a moment.",
        comment: "Plain-language backup error when the server rate-limits backup requests"
      )
    }
    if lower.contains("spacealreadyexists") {
      return String(
        localized: "Encrypted backup storage is already set up on your server. Try refreshing backup status.",
        comment: "Plain-language backup error when the server reports the backup Space already exists"
      )
    }
    if lower.contains("stalecoordinates") {
      return String(
        localized: "This conversation updated while syncing. Try again in a moment.",
        comment: "Plain-language diagnostic error when MLS conversation coordinates are stale"
      )
    }
    if lower.contains("devicenotregistered") {
      return String(
        localized: "The chat server doesn’t recognize this device right now. Open Chat Checkup to reconnect.",
        comment: "Plain-language backup error when the current device is not registered with the chat server"
      )
    }
    if lower.contains("mls device signer is not enrolled") {
      return String(
        localized: "This device isn’t enrolled for encrypted chats yet. Open Encrypted Chats or sign in again, then retry.",
        comment: "Plain-language backup error when the local MLS device signer has not been enrolled yet"
      )
    }
    if lower.contains("devicerevoked") || lower.contains("devicetombstoned") {
      return String(
        localized: "This device was removed from encrypted chat. Open Chat Checkup to set it up again.",
        comment: "Plain-language backup error when the current device was revoked"
      )
    }
    if lower.contains("devicependingapproval") || lower.contains("pendingdeviceaccess") {
      return String(
        localized: "This device is still waiting to be approved before it can update your backup.",
        comment: "Plain-language backup error when the current device is pending approval"
      )
    }
    if lower.contains("store refused access") || lower.contains("notauthorized") || lower.contains("not authorized") || lower.contains("forbidden") {
      return String(
        localized: "Your server didn’t accept this backup request. Check your device status and try again.",
        comment: "Plain-language backup error when the server refuses authorization"
      )
    }
    if lower.contains("contextclosed") || lower.contains("contextnotinitialized") || lower.contains("invalidcontext") {
      return String(
        localized: "Encrypted chat isn’t ready on this device yet. Try again in a moment.",
        comment: "Plain-language backup error when the local encrypted chat engine is unavailable"
      )
    }
    if lower.contains("timed out") || lower.contains("nsurlerrordomain") || lower.contains("offline") || lower.contains("network connection") {
      return String(
        localized: "Couldn’t reach your server. Check your connection and try again.",
        comment: "Plain-language backup error when a network or timeout failure occurs"
      )
    }
    return nil
  }

  /// Extracts the inner string from UniFFI / Rust Debug output such as
  /// `Internal(message: "...")` or `CatbirdMLS.MlsError.InvalidInput(message: "...")`.
  static func unwrapRustEnumMessage(from raw: String) -> String {
    var current = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !current.isEmpty else { return "" }

    for _ in 0..<3 {
      let stripped = stripSingleRustWrapper(current)
      if stripped == current { break }
      current = stripped
    }
    return current
  }

  private static func stripSingleRustWrapper(_ input: String) -> String {
    var candidate = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if candidate.hasPrefix("CatbirdMLS.MlsError.") {
      candidate = String(candidate.dropFirst("CatbirdMLS.MlsError.".count))
    } else if candidate.hasPrefix("MlsError.") {
      candidate = String(candidate.dropFirst("MlsError.".count))
    }

    guard let openParen = candidate.firstIndex(of: "("),
          candidate.hasSuffix(")")
    else {
      return input
    }
    let variantName = String(candidate[..<openParen])
    guard variantName.first?.isUppercase == true,
          variantName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
    else {
      return input
    }

    var inner = String(candidate[candidate.index(after: openParen)..<candidate.index(before: candidate.endIndex)])
      .trimmingCharacters(in: .whitespacesAndNewlines)

    for label in ["message:", "reason:", "error:"] {
      if inner.lowercased().hasPrefix(label) {
        inner = String(inner.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        break
      }
    }

    if inner.hasPrefix("\""), inner.hasSuffix("\""), inner.count >= 2 {
      inner = String(inner.dropFirst().dropLast())
        .replacingOccurrences(of: "\\\"", with: "\"")
        .replacingOccurrences(of: "\\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return inner
  }

  private static func stripDiagnosticPrefixes(from input: String) -> String {
    var current = input.trimmingCharacters(in: .whitespacesAndNewlines)
    var changed = true
    while changed {
      changed = false
      let lower = current.lowercased()
      for prefix in leadingDiagnosticPrefixes where lower.hasPrefix(prefix) {
        current = String(current.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        changed = true
        break
      }
    }
    return current
  }

  private static func looksLikeRawRustDebug(_ text: String) -> Bool {
    if text.contains("(message:") || text.contains("(reason:") {
      return true
    }
    for prefix in rustVariantPrefixes where text.hasPrefix("\(prefix)(") {
      return true
    }
    return false
  }

  private static func sentenceCased(_ text: String) -> String {
    guard let first = text.first else { return text }
    var result = first.isLowercase ? first.uppercased() + text.dropFirst() : text
    if let last = result.last, !".!?".contains(last) {
      result.append(".")
    }
    return result
  }

  private static func technicalDetail(from raw: String, summary: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != summary else { return nil }
    return trimmed
  }
}
