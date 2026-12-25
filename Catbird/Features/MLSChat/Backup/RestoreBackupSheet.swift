import CatbirdMLSCore
import SwiftUI

// MARK: - Screen 3: Restore Your Backup Sheet

@MainActor
struct RestoreBackupSheet: View {
  @Bindable var viewModel: BackupHubViewModel
  var initialStep: Step = .chooseMethod

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  enum Step: Equatable {
    case chooseMethod
    case enterCode
    case linkFromOtherDevice
    case restored(String)
    case startedFresh(String)
  }

  @State private var step: Step = .chooseMethod
  @State private var rawCodeInput: String = ""
  @State private var startFreshPrompt: StartFreshBackupPrompt?

  init(viewModel: BackupHubViewModel, initialStep: Step = .chooseMethod) {
    self.viewModel = viewModel
    self.initialStep = initialStep
    _step = State(initialValue: initialStep)
  }

  private var cleanedCode: String {
    RecoveryCodeFormatting.cleanInput(rawCodeInput)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          switch step {
          case .chooseMethod:
            chooseMethodContent
            CircleStoryDeviceChangeNotice()
          case .enterCode:
            enterCodeContent
          case .linkFromOtherDevice:
            LinkNewDeviceStepView(
              viewModel: viewModel,
              onCompleted: { message in
                step = .restored(message)
              }
            )
          case .restored(let message):
            restoredContent(message: message)
          case .startedFresh(let message):
            startedFreshContent(message: message)
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(navigationTitleText)
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          if step == .enterCode || step == .linkFromOtherDevice {
            Button(String(localized: "Back")) {
              viewModel.errorMessage = nil
              step = .chooseMethod
            }
          } else {
            Button(String(localized: "Cancel"), role: .cancel) {
              dismiss()
            }
          }
        }
      }
      .startFreshBackupConfirmation($startFreshPrompt) {
        if let outcome = await viewModel.startFreshBackup(appState: appState) {
          step = .startedFresh(outcome)
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
  }

  private var navigationTitleText: String {
    switch step {
    case .chooseMethod:
      return String(localized: "Restore Your Backup")
    case .enterCode:
      return String(localized: "Enter Recovery Code")
    case .linkFromOtherDevice:
      return String(localized: "Link from Another Device")
    case .restored:
      return String(localized: "Backup Restored")
    case .startedFresh:
      return String(localized: "Fresh Backup Ready")
    }
  }

  // MARK: - Step 1: Choose Method

  private var primaryMethod: BackupRecoveryMethodOrder.Method {
    if viewModel.hasIncompatibleExternalPasskeyOnly {
      return .recoveryCode
    }
    let hasCompatiblePasskey: Bool?
    if viewModel.compatiblePasskeyBundles != nil {
      hasCompatiblePasskey = viewModel.hasCompatiblePasskeyForThisApp
    } else {
      hasCompatiblePasskey = viewModel.hasPasskeyConfigured ? true : viewModel.serverHasPasskey
    }
    return BackupRecoveryMethodOrder.restorePrimary(
      accountHasPasskey: hasCompatiblePasskey,
      accountHasRecoveryCode: viewModel.hasRecoveryCodeConfigured
    )
  }

  /// Passkey restore. As the primary option it carries the recovery code as a quieter fallback.
  private func passkeyOption(isPrimary: Bool) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        Image(systemName: "faceid")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityHidden(true)

        Text("Unlock with Passkey")
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(.primary))
      }

      Text("Fastest option if you saved a passkey on another device.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      Button {
        Task { @MainActor in
          if let outcome = await viewModel.restoreWithPasskey(appState: appState) {
            step = .restored(outcome)
          }
        }
      } label: {
        Label(String(localized: "Unlock with Passkey"), systemImage: "person.badge.key.fill")
      }
      .buttonStyle(
        .catbird(
          isPrimary ? .primary : .tonal,
          size: .md,
          fullWidth: true,
          isLoading: viewModel.isWorking
        )
      )
      .disabled(viewModel.isWorking)
      .accessibilityIdentifier("labyrinth-restore-passkey-prf")

      if isPrimary {
        Button {
          showRecoveryCodeEntry()
        } label: {
          Label(String(localized: "Use Recovery Code Instead"), systemImage: "keyboard")
        }
        .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
        .disabled(viewModel.isWorking)
        .accessibilityIdentifier("labyrinth-restore-use-recovery-code")
      }
    }
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
  }

  private var recoveryCodeOption: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        Image(systemName: "key.fill")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityHidden(true)

        Text("Enter Recovery Code")
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(.primary))
      }

      Text("Type or paste your 40-character recovery code.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      Button {
        showRecoveryCodeEntry()
      } label: {
        Label(String(localized: "Use Recovery Code"), systemImage: "keyboard")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
      .disabled(viewModel.isWorking)
      .accessibilityIdentifier("labyrinth-restore-use-recovery-code")
    }
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
  }

  private func showRecoveryCodeEntry() {
    viewModel.errorMessage = nil
    step = .enterCode
  }

  private var chooseMethodContent: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      if let approvalCopy = viewModel.approvalCopy {
        CatbirdNotice(
          tone: .info,
          title: Text(approvalCopy.title),
          message: Text(approvalCopy.message)
        )
      }

      if let error = viewModel.errorMessage {
        CatbirdNotice(tone: .danger, message: Text(error))
      }
      if viewModel.isDeviceRemoved {
        removedDeviceLink
      }

      if viewModel.hasIncompatibleExternalPasskeyOnly {
        CatbirdNotice(
          tone: .info,
          title: Text(String(localized: "Passkey Created in Another App")),
          message: Text(
            String(
              localized:
                "Your backup passkey belongs to a different app domain and can’t be unlocked in Catbird. Link from another device with a QR code, or enter your 40-character recovery code instead."
            )
          )
        )
        .accessibilityIdentifier("partridge-restore-incompatible-passkey-notice")
        recoveryCodeOption
      } else {
        switch primaryMethod {
        case .passkey:
          passkeyOption(isPrimary: true)
        case .recoveryCode:
          recoveryCodeOption
          passkeyOption(isPrimary: false)
        }
      }

      // Link from Another Device
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          Image(systemName: "qrcode")
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)

          Text("Link from Another Device")
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
        }

        Text("Scan a QR code or enter a 6-digit code on a device you already use.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        Button {
          viewModel.errorMessage = nil
          step = .linkFromOtherDevice
        } label: {
          Label(String(localized: "Link from Another Device"), systemImage: "laptopcomputer.and.iphone")
        }
        .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
        .disabled(viewModel.isWorking)
      }
      .padding(Space.lg)
      .catbirdCard(.embed, radius: .lg)

      // Start Fresh (clear old backup chain when all recovery secrets are lost)
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          Image(systemName: "arrow.counterclockwise.circle")
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(catbirdTheme.semantic(.warning))
            .accessibilityHidden(true)

          Text("Lost Your Passkey and Recovery Code?")
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)
        }

        Text(
          "If you can’t access your passkey, recovery code, or another linked device, you can delete your old backup and start a brand-new one. Older backed-up chat history will be permanently lost."
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

        if viewModel.isPendingDeviceApproval {
          Text(
            "For your account’s safety, a new device that starts fresh joins your encrypted chats an hour later, and your other devices are alerted so they can remove it."
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .fixedSize(horizontal: false, vertical: true)
        }

        Button {
          viewModel.errorMessage = nil
          startFreshPrompt = StartFreshBackupPrompt(
            isPendingDeviceApproval: viewModel.isPendingDeviceApproval,
            approvalState: viewModel.approvalState
          )
        } label: {
          Label(String(localized: "Start Fresh"), systemImage: "trash.slash")
        }
        .buttonStyle(.catbird(.outline, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
        .disabled(viewModel.isWorking || viewModel.isDeviceIdentityMismatch)
        .accessibilityIdentifier("labyrinth-start-fresh-button")
      }
      .padding(Space.lg)
      .catbirdCard(.embed, radius: .lg)
    }
  }

  // MARK: - Step 2A: Enter Recovery Code

  private var enterCodeContent: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      Text("Enter your 40-character recovery code. Spaces are added automatically as you type or paste.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      if let error = viewModel.errorMessage {
        CatbirdNotice(tone: .danger, message: Text(error))
      }
      if viewModel.isDeviceRemoved {
        removedDeviceLink
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        BackupCodeTextField(
          text: Binding(
            get: { rawCodeInput },
            set: { newValue in
              rawCodeInput = RecoveryCodeFormatting.format10x4(newValue)
            }
          ),
          prompt: String(localized: "ABCD EFGH IJKL MNOP…"),
          label: String(localized: "40-character recovery code"),
          leadingSystemImage: "key.fill",
          isPassword: true,
          uppercase: true,
          isDisabled: viewModel.isWorking,
          submitLabel: .done,
          onSubmit: {
            if !cleanedCode.isEmpty && !viewModel.isWorking {
              submitRecoveryCode()
            }
          }
        )
        .accessibilityIdentifier("labyrinth-restore-code-input")

        HStack(spacing: Space.sm) {
          Text(String(localized: "\(cleanedCode.count) / 40 characters"))
            .appFont(AppTextRole.footnote.monospacedDigits())
            .foregroundStyle(
              cleanedCode.count == 40
                ? catbirdTheme.semantic(.success)
                : catbirdTheme.text(.secondary)
            )

          Spacer(minLength: Space.sm)

          Button {
            if let pasted = BackupClipboard.readString() {
              rawCodeInput = RecoveryCodeFormatting.format10x4(pasted)
            }
          } label: {
            Label(String(localized: "Paste"), systemImage: "doc.on.clipboard")
          }
          .buttonStyle(.catbird(.tonal, size: .sm))
          .disabled(viewModel.isWorking)
        }
      }

      Button {
        submitRecoveryCode()
      } label: {
        Label(String(localized: "Restore Backup"), systemImage: "arrow.counterclockwise.icloud.fill")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(viewModel.isWorking || cleanedCode.isEmpty)
      .accessibilityIdentifier("labyrinth-restore-from-code")
    }
  }

  private func submitRecoveryCode() {
    Task { @MainActor in
      if let outcome = await viewModel.restoreWithRecoveryCode(cleanedCode, appState: appState) {
        rawCodeInput = ""
        step = .restored(outcome)
      }
    }
  }

  // MARK: - Step 3: Restored Outcome

  private func restoredContent(message: String) -> some View {
    VStack(spacing: Space.xl) {
      VStack(spacing: Space.md) {
        Image(systemName: "checkmark.circle.fill")
          .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
          .foregroundStyle(catbirdTheme.semantic(.success))
          .accessibilityHidden(true)

        Text("Backup Restored")
          .appFont(AppTextRole.title2.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        Text(message)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, Space.lg)

      if viewModel.status?.recoveryMethodStale == true {
        CatbirdNotice(
          tone: .warning,
          message: Text(
            String(
              localized:
                "This recovery method is older than 180 days. It still works, but recreate it before your next update."
            )
          )
        )
        .accessibilityIdentifier("labyrinth-stale-recovery-warning")
      }

      if let exclusions = viewModel.status?.rotationExclusions, !exclusions.isEmpty {
        CatbirdNotice(
          tone: .warning,
          message: Text(
            String(
              localized:
                "Some older recovery methods were removed during a previous update. Review Recovery Methods to replace them."
            )
          )
        )
      }

      Button {
        dismiss()
      } label: {
        Text("Done")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }

  // MARK: - Step 3B: Started Fresh Outcome

  private func startedFreshContent(message: String) -> some View {
    VStack(spacing: Space.xl) {
      VStack(spacing: Space.md) {
        Image(systemName: "checkmark.shield.fill")
          .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
          .foregroundStyle(catbirdTheme.semantic(.success))
          .accessibilityHidden(true)

        Text("Fresh Backup Ready")
          .appFont(AppTextRole.title2.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        Text(message)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, Space.lg)

      Button {
        dismiss()
      } label: {
        Text("Done")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }

  /// Chat Checkup is where a removed device sets encrypted chat up again.
  private var removedDeviceLink: some View {
    NavigationLink {
      ChatCheckupView()
    } label: {
      Text("Open Chat Checkup")
    }
    .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
  }
}
