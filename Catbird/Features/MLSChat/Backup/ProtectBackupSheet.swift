import CatbirdMLSCore
import SwiftUI

// MARK: - Screen 2: Protect Your Backup Sheet

@MainActor
struct ProtectBackupSheet: View {
  @Bindable var viewModel: BackupHubViewModel
  var onOpenRestore: () -> Void
  var initialStep: Step = .chooseMethod

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  enum Step: Equatable {
    case chooseMethod
    case passkeyDone
    case recoveryCodeDisplay(AppState.PendingMLSRecoveryCodeReceipt)
  }

  @State private var step: Step = .chooseMethod
  @State private var showingReplaceCodeConfirmation = false
  @State private var copiedFeedback = false

  init(
    viewModel: BackupHubViewModel,
    onOpenRestore: @escaping () -> Void,
    initialStep: Step = .chooseMethod
  ) {
    self.viewModel = viewModel
    self.onOpenRestore = onOpenRestore
    self.initialStep = initialStep
    _step = State(initialValue: initialStep)
  }

  private var isDismissLocked: Bool {
    if case .recoveryCodeDisplay = step { return true }
    return false
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          switch step {
          case .chooseMethod:
            chooseMethodContent
          case .passkeyDone:
            passkeyDoneContent
          case .recoveryCodeDisplay(let receipt):
            recoveryCodeDisplayContent(receipt: receipt)
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(navigationTitleText)
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        if !isDismissLocked {
          ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel"), role: .cancel) {
              dismiss()
            }
          }
        }
      }
      .confirmationDialog(
        String(localized: "A passkey is already linked to this backup"),
        isPresented: $viewModel.isConfirmingAdditionalPasskey,
        titleVisibility: .visible
      ) {
        Button(String(localized: "Add Another Passkey")) {
          startPasskeyEnrollment(allowingAdditional: true)
        }
        Button(String(localized: "Cancel"), role: .cancel) {}
      } message: {
        Text("Adding another creates a second passkey. It does not replace the one you already have.")
      }
      .confirmationDialog(
        String(localized: "Replace existing recovery code?"),
        isPresented: $showingReplaceCodeConfirmation,
        titleVisibility: .visible
      ) {
        Button(String(localized: "Create New Recovery Code"), role: .destructive) {
          startRecoveryCodeGeneration()
        }
        Button(String(localized: "Cancel"), role: .cancel) {}
      } message: {
        Text(BackupCopy.replaceRecoveryCodeConfirm)
      }
    }
    .interactiveDismissDisabled(isDismissLocked)
    .catbirdSheetChrome(detents: [.large])
  }

  private var navigationTitleText: String {
    switch step {
    case .chooseMethod:
      return String(localized: "Protect Your Backup")
    case .passkeyDone:
      return String(localized: "Passkey Added")
    case .recoveryCodeDisplay:
      return String(localized: "Save Recovery Code")
    }
  }

  // MARK: - Step 1: Choose Method

  private var chooseMethodContent: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      VStack(spacing: Space.sm) {
        Image(systemName: "checkmark.shield.fill")
          .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
          .foregroundStyle(catbirdTheme.semantic(.encryptionShield))
          .accessibilityHidden(true)

        Text("Protect your encrypted chats")
          .appFont(AppTextRole.title2.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .multilineTextAlignment(.center)

        Text("Choose how you'll unlock your chats if you get a new device or reinstall Catbird.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.sm)

      if viewModel.needsRestoreFirst || viewModel.needsRestoreAfterPasskeyPreflight {
        CatbirdNotice(
          tone: .warning,
          title: Text(String(localized: "Restore Before Protecting")),
          message: Text(BackupCopy.protectionUnavailable),
          actionTitle: Text(String(localized: "Restore Backup"))
        ) {
          dismiss()
          onOpenRestore()
        }
      }

      if let error = viewModel.errorMessage {
        CatbirdNotice(tone: .danger, message: Text(error))
      }

      if viewModel.isStatusUnavailable {
        CatbirdNotice(
          tone: .warning,
          message: Text(
            String(
              localized: "Catbird couldn’t check your backup status. Close this screen and try again before adding a passkey or recovery code."
            )
          )
        )
      } else if viewModel.hasUnacknowledgedRecoveryAttention {
        CatbirdNotice(
          tone: .warning,
          message: Text(
            String(
              localized: "Finish confirming your pending recovery update before adding a new passkey or recovery code."
            )
          )
        )
      }

      // Card 1: Passkey (Recommended)
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          Image(systemName: "person.badge.key.fill")
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)

          Text("Passkey")
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))

          Spacer(minLength: Space.xs)

          CatbirdBadge("Recommended", tone: .accent)
        }

        Text("Synced securely with iCloud Keychain or your password manager. Unlock your backup quickly with Face ID or Touch ID.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        Button {
          startPasskeyEnrollment(allowingAdditional: false)
        } label: {
          Label(String(localized: "Set Up Passkey"), systemImage: "faceid")
        }
        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
        .disabled(setupButtonsDisabled)
        .accessibilityIdentifier("labyrinth-register-passkey-prf")
      }
      .padding(Space.lg)
      .catbirdCard(.embed, radius: .lg)

      // Card 2: Recovery Code
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          Image(systemName: "key.fill")
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)

          Text("Recovery Code")
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
        }

        Text("A 40-character code you can save in a password manager or print and store safely offline.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        Button {
          if viewModel.hasRecoveryCodeConfigured {
            showingReplaceCodeConfirmation = true
          } else {
            startRecoveryCodeGeneration()
          }
        } label: {
          Label(String(localized: "Create Recovery Code"), systemImage: "doc.text.fill")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
        .disabled(setupButtonsDisabled)
        .accessibilityIdentifier("labyrinth-generate-recovery-code")
      }
      .padding(Space.lg)
      .catbirdCard(.embed, radius: .lg)
    }
  }

  private var setupButtonsDisabled: Bool {
    viewModel.isWorking
      || viewModel.needsRestoreFirst
      || viewModel.needsRestoreAfterPasskeyPreflight
      || viewModel.isStatusUnavailable
      || viewModel.hasUnacknowledgedRecoveryAttention
      || viewModel.isDeviceIdentityMismatch
  }

  // MARK: - Step 2A: Passkey Done

  private var passkeyDoneContent: some View {
    let accountLabel = viewModel.accountDisplayLabel(appState: appState)
    return VStack(spacing: Space.xl) {
      VStack(spacing: Space.md) {
        Image(systemName: "checkmark.circle.fill")
          .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
          .foregroundStyle(catbirdTheme.semantic(.success))
          .accessibilityHidden(true)

        Text("Passkey Added")
          .appFont(AppTextRole.title2.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        Text(
          accountLabel.isEmpty
            ? String(localized: "Your encrypted chat backup is now protected with a passkey.")
            : String(localized: "Your backup is now protected with a passkey for \(accountLabel).")
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, Space.lg)

      if let error = viewModel.errorMessage {
        if !viewModel.hasRecoveryCodeConfigured {
          CatbirdNotice(
            tone: .danger,
            title: Text(String(localized: "Couldn’t Create Recovery Code")),
            message: Text(error),
            actionTitle: Text(String(localized: "Try Again"))
          ) {
            startRecoveryCodeGeneration()
          }
          .accessibilityIdentifier("labyrinth-passkey-done-recovery-code-error")
        } else {
          CatbirdNotice(tone: .danger, message: Text(error))
            .accessibilityIdentifier("labyrinth-passkey-done-error")
        }
      }

      VStack(spacing: Space.md) {
        if !viewModel.hasRecoveryCodeConfigured {
          Button {
            startRecoveryCodeGeneration()
          } label: {
            Label(String(localized: "Also Save a Recovery Code"), systemImage: "key.fill")
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
          .disabled(viewModel.isWorking)
          .accessibilityIdentifier("labyrinth-passkey-done-add-recovery-code")
        }

        Button {
          dismiss()
        } label: {
          Text("Done")
        }
        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
      }
    }
  }

  // MARK: - Step 2B: Recovery Code Display (Non-Dismissible Until Acknowledged)

  private func recoveryCodeDisplayContent(
    receipt: AppState.PendingMLSRecoveryCodeReceipt
  ) -> some View {
    let accountDid = viewModel.coordinator?.accountDid ?? ""
    let handle = viewModel.accountHandleOnly(appState: appState)
    let fileText = RecoveryCodeFormatting.recoveryFileText(
      code: receipt.recoveryCode,
      handle: handle,
      accountDid: accountDid
    )
    let shareFile = BackupRecoveryCodeFile(
      filename: "catbird-recovery-code.txt",
      text: fileText
    )

    return VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .warning,
        title: Text(String(localized: "Save this 40-character recovery code")),
        message: Text(
          String(
            localized: "You won't be able to view this code again after closing. Keep it in a password manager or printed copy."
          )
        )
      )

      if let error = viewModel.errorMessage {
        CatbirdNotice(tone: .danger, message: Text(error))
      }

      RecoveryCodeGridView(
        code: receipt.recoveryCode,
        accessibilityIdentifier: "labyrinth-generated-recovery-code"
      )

      SaveRecoveryCodeToPasswordsButton(
        recoveryCode: receipt.recoveryCode,
        handle: handle,
        accountDid: accountDid,
        onError: { viewModel.errorMessage = $0 }
      )

      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) {
          Button {
            BackupClipboard.copy(RecoveryCodeFormatting.format10x4(receipt.recoveryCode))
            copiedFeedback = true
          } label: {
            Label(
              copiedFeedback ? String(localized: "Copied") : String(localized: "Copy Code"),
              systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
            )
            .fixedSize(horizontal: true, vertical: false)
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))

          ShareLink(
            item: shareFile,
            preview: SharePreview(
              String(localized: "Catbird Recovery Code"),
              image: Image(systemName: "key.fill")
            )
          ) {
            Label(String(localized: "Save / Print .txt"), systemImage: "square.and.arrow.up")
              .fixedSize(horizontal: true, vertical: false)
          }
          .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
        }

        VStack(spacing: Space.sm) {
          Button {
            BackupClipboard.copy(RecoveryCodeFormatting.format10x4(receipt.recoveryCode))
            copiedFeedback = true
          } label: {
            Label(
              copiedFeedback ? String(localized: "Copied") : String(localized: "Copy Code"),
              systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
            )
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))

          ShareLink(
            item: shareFile,
            preview: SharePreview(
              String(localized: "Catbird Recovery Code"),
              image: Image(systemName: "key.fill")
            )
          ) {
            Label(String(localized: "Save / Print .txt"), systemImage: "square.and.arrow.up")
          }
          .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
        }
      }

      if receipt.requiresDeviceSafetyConfirmation {
        Toggle(
          String(localized: "I removed or secured every device I no longer control"),
          isOn: $viewModel.confirmedRevokedDeviceSecured
        )
        .appFont(AppTextRole.footnote)
        .padding(Space.md)
        .catbirdCard(.embed, radius: .md)
        .accessibilityIdentifier("labyrinth-confirm-revoked-device-secured")
      }

      Button {
        Task { @MainActor in
          let ok = await viewModel.acknowledgeGeneratedRecoveryCode(appState: appState)
          if ok {
            dismiss()
          }
        }
      } label: {
        Label(String(localized: "I Saved This Recovery Code"), systemImage: "checkmark.shield.fill")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(
        viewModel.isWorking
          || (receipt.requiresDeviceSafetyConfirmation && !viewModel.confirmedRevokedDeviceSecured)
      )
      .accessibilityIdentifier("labyrinth-acknowledge-generated-recovery-code")
    }
  }

  // MARK: - Actions

  private func startPasskeyEnrollment(allowingAdditional: Bool) {
    guard !viewModel.isWorking else { return }
    Task { @MainActor in
      guard let outcome = await viewModel.enrollPasskey(
        appState: appState,
        allowingAdditional: allowingAdditional
      ) else {
        return
      }
      if case .registered = outcome {
        step = .passkeyDone
      }
    }
  }

  private func startRecoveryCodeGeneration() {
    guard !viewModel.isWorking else { return }
    Task { @MainActor in
      if let receipt = await viewModel.generateRecoveryCode(appState: appState) {
        copiedFeedback = false
        step = .recoveryCodeDisplay(receipt)
      }
    }
  }
}
