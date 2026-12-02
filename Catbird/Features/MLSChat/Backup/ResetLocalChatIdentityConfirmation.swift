import SwiftUI

/// What the reset confirmation has to tell the user, captured when the prompt is raised so the
/// Keychain is read once, not on every view update.
struct ResetLocalChatIdentityPrompt: Equatable {
  let unsavedRecoveryMaterial: AppState.UnsavedMLSRecoveryMaterial

  @MainActor
  init(appState: AppState) {
    unsavedRecoveryMaterial = appState.unsavedMLSRecoveryMaterial()
  }

  init(unsavedRecoveryMaterial: AppState.UnsavedMLSRecoveryMaterial) {
    self.unsavedRecoveryMaterial = unsavedRecoveryMaterial
  }

  var title: String {
    switch unsavedRecoveryMaterial {
    case .recoveryCode:
      String(localized: "Save your recovery code first")
    case .none, .unreadable:
      String(localized: "Reset local chat identity?")
    }
  }

  var message: String {
    switch unsavedRecoveryMaterial {
    case .none:
      String(
        localized: "This erases the encrypted chats, message history and keys stored on this device, then gives the device a new identity. Your chats return only if you restore an encrypted backup with a recovery code, a passkey or another linked device. This can't be undone."
      )
    case .recoveryCode:
      String(
        localized: "This device holds a recovery code you haven't confirmed saving. Resetting erases it, along with the chats, message history and keys stored here. Without that code you may not be able to restore your backup. This can't be undone."
      )
    case .unreadable:
      String(
        localized: "Catbird couldn't check this device for an unsaved recovery code, so resetting may erase one. It also erases the chats, message history and keys stored here. This can't be undone."
      )
    }
  }

  var destructiveTitle: String {
    switch unsavedRecoveryMaterial {
    case .none:
      String(localized: "Reset Local Chat Identity")
    case .recoveryCode:
      String(localized: "Erase Code and Reset")
    case .unreadable:
      String(localized: "Reset Anyway")
    }
  }

  /// The reset erases an unsaved code only when the user chose the button that says so.
  var discardsUnsavedRecoveryMaterial: Bool {
    unsavedRecoveryMaterial.blocksUnconfirmedReset
  }
}

extension View {
  /// The one confirmation for discarding this device's local chat identity. It states what is
  /// erased and, when a recovery code has not been saved, offers to copy it before anything
  /// destructive.
  func resetLocalChatIdentityConfirmation(
    _ prompt: Binding<ResetLocalChatIdentityPrompt?>,
    reset: @escaping @MainActor (_ discardingUnsavedRecoveryMaterial: Bool) async -> Void
  ) -> some View {
    confirmationDialog(
      prompt.wrappedValue?.title ?? "",
      isPresented: Binding(
        get: { prompt.wrappedValue != nil },
        set: { isPresented in
          if !isPresented { prompt.wrappedValue = nil }
        }
      ),
      titleVisibility: .visible,
      presenting: prompt.wrappedValue
    ) { presented in
      if case .recoveryCode(let code) = presented.unsavedRecoveryMaterial {
        Button(String(localized: "Copy Recovery Code")) {
          BackupClipboard.copy(code)
        }
      }
      Button(presented.destructiveTitle, role: .destructive) {
        Task { @MainActor in
          await reset(presented.discardsUnsavedRecoveryMaterial)
        }
      }
      Button(String(localized: "Cancel"), role: .cancel) {}
    } message: { presented in
      Text(presented.message)
    }
  }
}
