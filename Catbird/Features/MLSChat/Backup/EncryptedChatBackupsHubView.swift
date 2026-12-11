import CatbirdMLSCore
import OSLog
import SwiftUI

// MARK: - Platform Modifiers (zero inline #if inside SwiftUI modifier chains)

struct BackupInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

struct BackupCodeTextField: View {
  @Binding var text: String
  var prompt: String
  var label: String?
  var leadingSystemImage: String?
  var isNumeric: Bool = false
  /// Lets AutoFill offer a recovery code saved in Apple Passwords.
  var isPassword: Bool = false
  var uppercase: Bool = false
  var isDisabled: Bool = false
  var submitLabel: SubmitLabel = .done
  var onSubmit: (() -> Void)?

  var body: some View {
    #if os(iOS)
    CatbirdTextField(
      text: $text,
      prompt: prompt,
      label: label,
      leadingSystemImage: leadingSystemImage,
      isDisabled: isDisabled,
      autocorrectionDisabled: true,
      keyboardType: isNumeric ? .numberPad : .asciiCapable,
      textContentType: isPassword ? .password : nil,
      autocapitalization: uppercase ? .characters : .never,
      submitLabel: submitLabel,
      onSubmit: onSubmit
    )
    #else
    CatbirdTextField(
      text: $text,
      prompt: prompt,
      label: label,
      leadingSystemImage: leadingSystemImage,
      isDisabled: isDisabled,
      autocorrectionDisabled: true,
      submitLabel: submitLabel,
      onSubmit: onSubmit
    )
    #endif
  }
}

// MARK: - Shared 10x4 Monospace Recovery Code Grid

struct RecoveryCodeGridView: View {
  let code: String
  var accessibilityIdentifier: String = "labyrinth-generated-recovery-code"

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var groups: [String] {
    RecoveryCodeFormatting.format10x4Groups(code)
  }

  private var columns: [GridItem] {
    let minWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 112 : 68
    return [GridItem(.adaptive(minimum: minWidth), spacing: Space.sm)]
  }

  var body: some View {
    LazyVGrid(columns: columns, alignment: .leading, spacing: Space.sm) {
      ForEach(Array(groups.enumerated()), id: \.offset) { _, chunk in
        Text(verbatim: chunk)
          .appFont(AppTextRole.callout.monospaced().weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.sm)
          .padding(.horizontal, Space.xs)
          .background(catbirdTheme.surface(.elevated))
          .catbirdClip(.xs)
      }
    }
    .padding(Space.md)
    .catbirdCard(.embed, radius: .md)
    .textSelection(.enabled)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: RecoveryCodeFormatting.format10x4(code)))
    .accessibilityIdentifier(accessibilityIdentifier)
  }
}

// MARK: - Screen 1: Encrypted Chat Backups Hub

@MainActor
struct EncryptedChatBackupsHubView: View {
  @Bindable var viewModel: BackupHubViewModel
  var initialPresentation: BackupInitialPresentation = .hub

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var activeSheet: HubSheet?
  @State private var didApplyInitialPresentation = false
  @State private var resetIdentityPrompt: ResetLocalChatIdentityPrompt?

  private let logger = Logger(subsystem: "blue.catbird", category: "EncryptedChatBackupsHub")

  enum HubSheet: String, Identifiable, Sendable {
    case protect
    case restore
    case linkDevice
    /// Shows `viewModel.revocationReceipt`. The receipt stays the view model's: dismissing
    /// the sheet for any reason must not make the report or its replacement code disappear.
    case revocationReport
    var id: String { rawValue }
  }

  var body: some View {
    ScrollViewReader { proxy in
      form
        .onChange(of: viewModel.errorMessage) { _, message in
          if let message {
            logger.error("Encrypted chat backups action failed: \(message, privacy: .public)")
          }
          reveal(LabyrinthResultAnchor.error, when: message, with: proxy)
        }
        .onChange(of: viewModel.warningBanner) { _, message in
          reveal(LabyrinthResultAnchor.warning, when: message, with: proxy)
        }
        .onChange(of: viewModel.statusBanner) { _, message in
          reveal(LabyrinthResultAnchor.success, when: message, with: proxy)
        }
    }
  }

  private func reveal(_ anchor: String, when message: String?, with proxy: ScrollViewProxy) {
    guard message != nil else { return }
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      proxy.scrollTo(anchor, anchor: .top)
    }
  }

  private var form: some View {
    Form {
      topBannersSection
      heroStatusSection

      if viewModel.hasActiveCoordinator {
        managementSection
        restoreSection
      }
    }
    .navigationTitle(String(localized: "Encrypted Chat Backups"))
    .modifier(BackupInlineTitleModifier())
    .task(id: viewModel.coordinator?.accountDidHash) {
      await viewModel.refreshStatus(appState: appState)
      applyInitialPresentationIfNeeded()
    }
    .refreshable {
      await viewModel.refreshStatus(appState: appState)
    }
    .overlay(alignment: .bottom) {
      workingPill
    }
    .catbirdAnimation(Motion.enter, value: viewModel.isWorking)
    .onChange(of: appState?.pendingMLSDeviceRevocationReceipt) { _, _ in
      viewModel.scheduleCoalescedRecoveryMaterialRefresh(appState: appState)
    }
    .onChange(of: appState?.pendingMLSRecoveryCodeReceipt) { _, _ in
      viewModel.scheduleCoalescedRecoveryMaterialRefresh(appState: appState)
    }
    .onChange(of: appState?.pendingMLSPasskeyRekeyReceipt) { _, _ in
      viewModel.scheduleCoalescedRecoveryMaterialRefresh(appState: appState)
    }
    .onChange(of: viewModel.coordinator?.changeRevision) { _, _ in
      if case .labyrinthStatusChanged = viewModel.coordinator?.lastChangeEvent {
        viewModel.scheduleCoalescedRecoveryMaterialRefresh(appState: appState)
      }
    }
    .onDisappear {
      viewModel.cancelPendingTasks()
    }
    .sheet(item: $activeSheet) { sheet in
      switch sheet {
      case .protect:
        ProtectBackupSheet(
          viewModel: viewModel,
          onOpenRestore: { activeSheet = .restore }
        )
      case .restore:
        RestoreBackupSheet(viewModel: viewModel)
      case .linkDevice:
        LinkDeviceWizardSheet(viewModel: viewModel)
      case .revocationReport:
        if let receipt = viewModel.revocationReceipt {
          DeviceRevocationReceiptSheet(receipt: receipt) {
            await viewModel.acknowledgeDeviceRevocationReceipt(receipt, appState: appState)
          }
        }
      }
    }
    .onChange(of: viewModel.revocationReceipt, initial: true) { _, receipt in
      if receipt != nil {
        activeSheet = .revocationReport
      } else if activeSheet == .revocationReport {
        activeSheet = nil
      }
    }
    .resetLocalChatIdentityConfirmation($resetIdentityPrompt) { discardingUnsavedRecoveryMaterial in
      await viewModel.resetLocalChatIdentity(
        appState: appState,
        discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
      )
    }
    .accessibilityIdentifier("labyrinth-settings-and-restore-view")
  }

  private func applyInitialPresentationIfNeeded() {
    guard !didApplyInitialPresentation else { return }
    didApplyInitialPresentation = true
    switch initialPresentation {
    case .hub:
      break
    case .restore:
      activeSheet = .restore
    case .protect:
      activeSheet = .protect
    case .linkDevice:
      activeSheet = .linkDevice
    }
  }

  // MARK: - Top Outcome & Pending Approval Banners

  @ViewBuilder
  private var topBannersSection: some View {
    if viewModel.isPendingDeviceApproval && viewModel.healthState != .deviceIdentityMismatch {
      Section {
        CatbirdNotice(
          tone: .warning,
          title: viewModel.approvalCopy.map { Text($0.title) },
          message: Text(
            viewModel.approvalCopy?.message
              ?? String(
                localized: "This device is waiting for approval. Approve it from another approved device in Authorized Devices, restore your backup, or link it with a 6-digit code."
              )
          )
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
      }
      .accessibilityIdentifier("labyrinth-device-pending-approval-banner")
    }

    if let warningBanner = viewModel.warningBanner {
      Section {
        CatbirdNotice(tone: .warning, message: Text(warningBanner))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
          .accessibilityElement(children: .combine)
          .accessibilityLabel(String(localized: "Recovery warning: \(warningBanner)"))
          .accessibilityIdentifier("labyrinth-warning-status")
          .id(LabyrinthResultAnchor.warning)
      }
    }

    if let statusBanner = viewModel.statusBanner {
      Section {
        CatbirdNotice(tone: .success, message: Text(statusBanner))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
          .accessibilityElement(children: .combine)
          .accessibilityLabel(String(localized: "Success: \(statusBanner)"))
          .accessibilityIdentifier("labyrinth-success-status")
          .id(LabyrinthResultAnchor.success)
      }
    }

    if let errorMessage = viewModel.errorMessage {
      Section {
        CatbirdNotice(tone: .danger, message: Text(errorMessage))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
          .accessibilityElement(children: .combine)
          .accessibilityLabel(String(localized: "Error: \(errorMessage)"))
          .accessibilityIdentifier("labyrinth-error-status")
          .id(LabyrinthResultAnchor.error)
      }
    }
  }

  // MARK: - Hero Status Card (Single persistent cell so conditional subviews never linger in UICollectionView reuse pool)

  private var heroStatusSection: some View {
    Section {
      VStack(alignment: .leading, spacing: Space.md) {
        if !viewModel.hasLoadedInitialStatus && viewModel.hasActiveCoordinator {
          HStack(spacing: Space.md) {
            ProgressView()
            Text("Checking encrypted backup status…")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
          .padding(.vertical, Space.md)
        } else {
          heroCardContent

          if let recoveryReceipt = viewModel.recoveryCodeReceipt {
            CatbirdHairline()
            inlinePendingRecoveryCodeContent(receipt: recoveryReceipt)
          } else if case .attentionRequired(.passkeyRekey) = viewModel.healthState {
            CatbirdHairline()
            inlinePasskeyRekeyConfirmationContent
          }
        }
      }
      .padding(.vertical, Space.xs)
    }
  }

  private var heroIconColor: Color {
    switch viewModel.healthState {
    case .healthy:
      return catbirdTheme.semantic(.encryptionShield)
    default:
      return viewModel.healthState.tone.color(in: catbirdTheme)
    }
  }

  private var heroCardContent: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: Space.sm) {
          HStack(alignment: .center, spacing: Space.sm) {
            Image(systemName: viewModel.healthState.symbolName)
              .catbirdSymbol(.prominent, weight: .semibold, renderingMode: .hierarchical)
              .foregroundStyle(heroIconColor)
              .accessibilityHidden(true)

            Spacer(minLength: Space.xs)

            if viewModel.healthState.showsNotReadyBadge {
              CatbirdBadge("Not Ready", tone: .warning)
                .fixedSize(horizontal: true, vertical: false)
            }
          }

          Text(viewModel.healthState.headline)
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)

          heroSubtitleAndAccount
        }
      } else {
        HStack(alignment: .top, spacing: Space.md) {
          Image(systemName: viewModel.healthState.symbolName)
            .catbirdSymbol(.prominent, weight: .semibold, renderingMode: .hierarchical)
            .foregroundStyle(heroIconColor)
            .accessibilityHidden(true)

          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
              Text(viewModel.healthState.headline)
                .appFont(AppTextRole.headline)
                .foregroundStyle(catbirdTheme.text(.primary))
                .fixedSize(horizontal: false, vertical: true)

              Spacer(minLength: Space.xs)

              if viewModel.healthState.showsNotReadyBadge {
                CatbirdBadge("Not Ready", tone: .warning)
                  .fixedSize(horizontal: true, vertical: false)
              }
            }

            heroSubtitleAndAccount
          }
        }
      }

      heroPrimaryAction
    }
  }

  @ViewBuilder
  private var heroSubtitleAndAccount: some View {
    Text(viewModel.heroSubtitle)
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)

    let accountText = viewModel.accountDisplayLabel(appState: appState)
    if !accountText.isEmpty {
      Text(verbatim: accountText)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.tertiary))
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityIdentifier("labyrinth-account")
    }
  }

  @ViewBuilder
  private var heroPrimaryAction: some View {
    switch viewModel.healthState {
    case .unavailable, .off:
      EmptyView()

    case .deviceIdentityMismatch:
      Button {
        resetIdentityPrompt = appState.map(ResetLocalChatIdentityPrompt.init(appState:))
          ?? ResetLocalChatIdentityPrompt(unsavedRecoveryMaterial: .none)
      } label: {
        Label(String(localized: "Reset Local Chat Identity"), systemImage: "arrow.triangle.2.circlepath")
      }
      .buttonStyle(.catbird(.destructive, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(viewModel.isWorking)

    case .needsRestore:
      Button {
        activeSheet = .restore
      } label: {
        Label(String(localized: "Restore Backup"), systemImage: "arrow.counterclockwise.icloud.fill")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
      .disabled(viewModel.isWorking)

    case .awaitingApprovalUnlock:
      Button {
        Task { @MainActor in
          _ = await viewModel.runBackUpNow(appState: appState)
          await viewModel.refreshStatus(appState: appState)
        }
      } label: {
        Label(String(localized: "Check Again"), systemImage: "arrow.clockwise")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(viewModel.isWorking)

    case .attentionRequired(let reason):
      switch reason {
      case .revocationReceipt:
        Button {
          activeSheet = .revocationReport
        } label: {
          Label(String(localized: "Review Revocation Report"), systemImage: "doc.text.magnifyingglass")
        }
        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
        .disabled(viewModel.isWorking)

      case .recoveryCodeReceipt, .passkeyRekey:
        // Action lives directly in the inline confirmation card immediately below.
        EmptyView()

      case .missingRecoveryMaterial:
        Button {
          Task { @MainActor in
            _ = await viewModel.generateRecoveryCode(appState: appState)
          }
        } label: {
          Label(String(localized: "Create New Recovery Code"), systemImage: "key.fill")
        }
        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
        .disabled(viewModel.isWorking)
      }

    case .statusUnavailable:
      Button {
        Task { @MainActor in
          await viewModel.refreshStatus(appState: appState)
          await viewModel.refreshRecoveryMaterial(appState: appState)
        }
      } label: {
        Label(String(localized: "Try Again"), systemImage: "arrow.clockwise")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(viewModel.isWorking)
      .accessibilityIdentifier("labyrinth-status-unavailable-retry")

    case .backupUnsupportedOnServer:
      Button {
        Task { @MainActor in
          await viewModel.refreshStatus(appState: appState)
        }
      } label: {
        Label(String(localized: "Check Again"), systemImage: "arrow.clockwise")
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(viewModel.isWorking)
      .accessibilityIdentifier("labyrinth-backup-unsupported-recheck")

    case .settingUp, .needsProtection:
      Button {
        activeSheet = .protect
      } label: {
        Label(String(localized: "Protect Your Backup"), systemImage: "checkmark.shield.fill")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
      .disabled(viewModel.isWorking)

    case .refreshRecommended:
      NavigationLink {
        RecoveryMethodsView(
          viewModel: viewModel,
          onOpenProtect: { activeSheet = .protect }
        )
      } label: {
        Text("Review Recovery Methods")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.accentText)
      }

    case .healthy:
      if viewModel.hasPasskeyConfigured && !viewModel.hasRecoveryCodeConfigured {
        Button {
          activeSheet = .protect
        } label: {
          Label(String(localized: "Add a Recovery Code"), systemImage: "key.fill")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(viewModel.isWorking)
      } else {
        Button {
          activeSheet = .linkDevice
        } label: {
          Label(String(localized: "Link Another Device"), systemImage: "qrcode")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(viewModel.isWorking)
      }
    }
  }

  // MARK: - Inline Pending Recovery Code Card (ONLY when recoveryCodeReceipt != nil)

  private func inlinePendingRecoveryCodeContent(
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

    return VStack(alignment: .leading, spacing: Space.md) {
      Text("Save this 40-character recovery code")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.primary))

      Text("Store this code in a password manager or printed copy. You won't be able to view it again after confirming.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      RecoveryCodeGridView(
        code: receipt.recoveryCode,
        accessibilityIdentifier: "labyrinth-generated-recovery-code"
      )

      SaveRecoveryCodeToPasswordsButton(
        recoveryCode: receipt.recoveryCode,
        handle: handle,
        accountDid: accountDid,
        size: .sm,
        onError: { viewModel.errorMessage = $0 }
      )

      if dynamicTypeSize.isAccessibilitySize {
        VStack(spacing: Space.sm) {
          inlineRecoveryCodeActions(receipt: receipt, shareFile: shareFile)
        }
      } else {
        HStack(spacing: Space.sm) {
          inlineRecoveryCodeActions(receipt: receipt, shareFile: shareFile)
        }
      }

      if receipt.requiresDeviceSafetyConfirmation {
        Toggle(
          String(localized: "I removed or secured every device I no longer control"),
          isOn: $viewModel.confirmedRevokedDeviceSecured
        )
        .appFont(AppTextRole.footnote)
        .accessibilityIdentifier("labyrinth-confirm-revoked-device-secured")
      }

      Button {
        Task { @MainActor in
          await viewModel.acknowledgeGeneratedRecoveryCode(appState: appState)
        }
      } label: {
        Label(String(localized: "I Saved This Recovery Code"), systemImage: "checkmark.shield.fill")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(
        viewModel.isWorking
          || (receipt.requiresDeviceSafetyConfirmation && !viewModel.confirmedRevokedDeviceSecured)
      )
      .accessibilityIdentifier("labyrinth-acknowledge-generated-recovery-code")
    }
  }

  @ViewBuilder
  private func inlineRecoveryCodeActions(
    receipt: AppState.PendingMLSRecoveryCodeReceipt,
    shareFile: BackupRecoveryCodeFile
  ) -> some View {
    Button {
      BackupClipboard.copy(RecoveryCodeFormatting.format10x4(receipt.recoveryCode))
      viewModel.statusBanner = String(localized: "Recovery code copied to clipboard.")
    } label: {
      Label(String(localized: "Copy Code"), systemImage: "doc.on.doc")
        .labelStyle(.titleAndIcon)
    }
    .buttonStyle(.catbird(.tonal, size: .sm, fullWidth: true))

    ShareLink(
      item: shareFile,
      preview: SharePreview(
        String(localized: "Catbird Recovery Code"),
        image: Image(systemName: "key.fill")
      )
    ) {
      Label(String(localized: "Save .txt"), systemImage: "square.and.arrow.up")
        .labelStyle(.titleAndIcon)
    }
    .buttonStyle(.catbird(.outline, size: .sm, fullWidth: true))
  }

  // MARK: - Inline Passkey Update Confirmation Card (Option 2A)

  private var inlinePasskeyRekeyConfirmationContent: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text("Confirm Passkey Update")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.primary))

      Text(BackupCopy.passkeyRekeyAttentionSubtitle)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      Toggle(
        String(localized: "I removed or secured every device I no longer control"),
        isOn: $viewModel.confirmedPasskeyRekeyDeviceSecured
      )
      .appFont(AppTextRole.footnote)
      .accessibilityIdentifier("labyrinth-confirm-revoked-device-secured")

      Button {
        Task { @MainActor in
          let ok = await viewModel.acknowledgePasskeyRekey(appState: appState)
          if ok && !viewModel.hasPasskeyConfigured {
            activeSheet = .protect
          }
        }
      } label: {
        Label(String(localized: "Confirm & Continue"), systemImage: "checkmark.shield.fill")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(viewModel.isWorking || !viewModel.confirmedPasskeyRekeyDeviceSecured)
      .accessibilityIdentifier("labyrinth-acknowledge-passkey-rekey")
    }
  }

  // MARK: - Calm 4-Row Management Section

  private var recoveryMethodsRowBadge: (title: String, tone: CatbirdTone)? {
    switch viewModel.healthState {
    case .attentionRequired:
      return (String(localized: "Action Needed"), .warning)
    case .refreshRecommended:
      return (String(localized: "Update"), .warning)
    case .needsProtection:
      return (String(localized: "Add"), .warning)
    case .healthy:
      return (String(localized: "Protected"), .success)
    default:
      return nil
    }
  }

  private var managementSection: some View {
    Section(String(localized: "Management")) {
      NavigationLink {
        RecoveryMethodsView(
          viewModel: viewModel,
          onOpenProtect: { activeSheet = .protect }
        )
      } label: {
        hubNavigationRow(
          title: String(localized: "Recovery Methods"),
          systemImage: "key.fill",
          badge: recoveryMethodsRowBadge
        )
      }

      Button {
        activeSheet = .linkDevice
      } label: {
        let waitingCount = viewModel.pendingOtcSessions.count
        hubNavigationRow(
          title: String(localized: "Link Another Device"),
          systemImage: "qrcode",
          badge: waitingCount > 0
            ? (String(localized: "\(waitingCount) waiting"), .info)
            : nil,
          showsDisclosure: true
        )
      }
      .foregroundStyle(catbirdTheme.text(.primary))
      .disabled(viewModel.isWorking || viewModel.isDeviceIdentityMismatch)

      NavigationLink {
        DeviceManagementView()
      } label: {
        let count = viewModel.activeDeviceCount
        hubNavigationRow(
          title: String(localized: "Authorized Devices"),
          systemImage: "laptopcomputer.and.iphone",
          badge: count > 0
            ? (String(localized: "\(count) active"), .neutral)
            : nil
        )
      }

      NavigationLink {
        BackupAdvancedDiagnosticsView(
          viewModel: viewModel,
          onOpenManualPairing: { activeSheet = .linkDevice }
        )
      } label: {
        hubNavigationRow(
          title: String(localized: "Advanced & Diagnostics"),
          systemImage: "slider.horizontal.3",
          badge: viewModel.hasAdvancedBadgeAlert
            ? (
              viewModel.pendingQueueCount > 0
                ? String(localized: "\(viewModel.pendingQueueCount) queued")
                : String(localized: "Check"),
              .warning
            )
            : nil
        )
      }
    }
  }

  private var restoreSection: some View {
    Section(String(localized: "Restore")) {
      Button {
        activeSheet = .restore
      } label: {
        hubNavigationRow(
          title: String(localized: "Restore from Backup"),
          systemImage: "arrow.counterclockwise.icloud",
          badge: nil,
          showsDisclosure: true
        )
      }
      .foregroundStyle(catbirdTheme.text(.primary))
      .disabled(viewModel.isWorking || viewModel.isDeviceIdentityMismatch)
    }
  }

  private func hubNavigationRow(
    title: String,
    systemImage: String,
    badge: (title: String, tone: CatbirdTone)?,
    showsDisclosure: Bool = false
  ) -> some View {
    HStack(spacing: Space.md) {
      Image(systemName: systemImage)
        .catbirdSymbol(.row)
        .foregroundStyle(catbirdTheme.accentText)
        .frame(width: IconSize.lg)
        .accessibilityHidden(true)

      Text(title)
        .appFont(AppTextRole.body)
        .foregroundStyle(catbirdTheme.text(.primary))

      Spacer(minLength: Space.sm)

      if let badge {
        CatbirdBadge(Text(badge.title), tone: badge.tone)
      }

      if showsDisclosure {
        Image(systemName: "chevron.right")
          .catbirdSymbol(.compact)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .accessibilityHidden(true)
      }
    }
    .frame(minHeight: ControlHeight.minHitTarget)
  }

  // MARK: - Floating Liquid Glass Working Pill

  @ViewBuilder
  private var workingPill: some View {
    if viewModel.isWorking {
      HStack(spacing: Space.sm) {
        ProgressView()
        Text(viewModel.workingMessage)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.primary))
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.sm)
      .catbirdGlass(.regular, in: Radius.capsule)
      .padding(.bottom, Space.md)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("labyrinth-working-indicator")
      .transition(.opacity)
    }
  }
}
