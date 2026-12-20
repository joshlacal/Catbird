import Foundation
import OSLog
import Security
import SwiftUI

// MARK: - Recovery Code in Apple Passwords

/// Saves an encrypted chat recovery code to Apple Passwords next to the account's backup
/// passkey, so the code is stored where AutoFill can offer it on the restore screen.
///
/// The entry lives under the passkey's relying party (`passkey.catbird.blue`, already in the
/// app's `webcredentials` associated domains) and uses the same account label as the passkey,
/// so Passwords shows one entry per account instead of a passkey and a loose code.
enum BackupPasswordsStore {
  enum SaveResult: Equatable, Sendable {
    case saved
    case declined
  }

  struct SaveError: LocalizedError, Sendable {
    let detail: String

    var errorDescription: String? {
      String(
        localized: "Catbird couldn't save the recovery code to Passwords. \(detail)",
        comment: "Error when saving the recovery code to Apple Passwords fails; the placeholder is the system's reason"
      )
    }
  }

  /// Apple Passwords accepts shared web credentials from iOS apps only.
  static var isAvailable: Bool {
    #if os(iOS)
      true
    #else
      false
    #endif
  }

  static func accountLabel(handle: String, accountDid: String) -> String {
    LabyrinthPasskeyPolicy.formattedDisplayName(handle: handle, accountDid: accountDid)
  }

  /// Asks the system to save the recovery code; the system shows its own confirmation.
  @MainActor
  static func save(recoveryCode: String, handle: String, accountDid: String) async throws -> SaveResult {
    #if os(iOS)
      let account = accountLabel(handle: handle, accountDid: accountDid)
      let password = RecoveryCodeFormatting.format10x4(recoveryCode)
      return try await withCheckedThrowingContinuation { continuation in
        SecAddSharedWebCredential(
          LabyrinthPasskeyPolicy.relyingParty as CFString,
          account as CFString,
          password as CFString
        ) { error in
          guard let error else {
            continuation.resume(returning: .saved)
            return
          }
          if CFErrorGetCode(error) == CFIndex(errSecUserCanceled) {
            continuation.resume(returning: .declined)
            return
          }
          let detail = CFErrorCopyDescription(error) as String
          continuation.resume(throwing: SaveError(detail: detail))
        }
      }
    #else
      return .declined
    #endif
  }
}

// MARK: - Save to Passwords Button

/// "Save to Passwords" for a freshly generated recovery code. Hidden where the platform can't
/// store shared web credentials.
struct SaveRecoveryCodeToPasswordsButton: View {
  let recoveryCode: String
  let handle: String
  let accountDid: String
  var size: CatbirdButtonSize = .md
  var onSaved: (() -> Void)?
  let onError: (String) -> Void

  @State private var isSaving = false
  @State private var saved = false

  var body: some View {
    if BackupPasswordsStore.isAvailable {
      Button {
        save()
      } label: {
        Label(
          saved ? String(localized: "Saved to Passwords") : String(localized: "Save to Passwords"),
          systemImage: saved ? "checkmark" : "key.viewfinder"
        )
      }
      .buttonStyle(.catbird(.tonal, size: size, fullWidth: true, isLoading: isSaving))
      .disabled(isSaving || accountDid.isEmpty)
      .accessibilityHint(Text("Stores this recovery code in Apple Passwords with your backup passkey"))
      .accessibilityIdentifier("labyrinth-save-recovery-code-to-passwords")
    }
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "BackupPasswordsStore")

  private func save() {
    isSaving = true
    Task { @MainActor in
      defer { isSaving = false }
      do {
        let result = try await BackupPasswordsStore.save(
          recoveryCode: recoveryCode,
          handle: handle,
          accountDid: accountDid
        )
        saved = result == .saved
        if saved {
          onSaved?()
        }
      } catch {
        Self.logger.error("Failed to save recovery code to Passwords: \(error.localizedDescription, privacy: .public)")
        if let message = UserFacingError.message(
          for: error,
          action: String(
            localized: "save the recovery code to Passwords",
            comment: "Error action when saving an encrypted chat recovery code to Apple Passwords fails"
          )
        ) {
          onError(message)
        }
      }
    }
  }
}
