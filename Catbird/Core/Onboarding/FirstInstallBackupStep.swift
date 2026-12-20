//
//  FirstInstallBackupStep.swift
//  Catbird
//
//  Second page of the first-install setup sheet. Shown right after encrypted chat is turned on,
//  so a new device protects (or restores) the encrypted chat backup without hunting through
//  Settings → Account → Chat Backup & Recovery.
//

import CatbirdMLSCore
import OSLog
import SwiftUI

// MARK: - Step View

/// Backup page of `FirstInstallSetupSheet`. Reuses the Settings protect and restore sheets
/// for the follow-up screens so both paths share one implementation.
@MainActor
struct FirstInstallBackupStepView: View {
  /// Called when the person is done here, protected or not. Skipping leaves the backup
  /// unprotected, and Settings says so.
  let onFinish: @MainActor () -> Void

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme

  @State private var viewModel: BackupHubViewModel?
  @State private var route: FirstInstallBackupRoute
  @State private var childSheet: ChildSheet?
  @State private var startFreshPrompt: StartFreshBackupPrompt?
  @State private var successMessage: String?

  private let isPreview: Bool
  private let logger = Logger(subsystem: "blue.catbird", category: "FirstInstallSetup")

  enum ChildSheet: Identifiable, Equatable {
    case protect(ProtectBackupSheet.Step)
    case restore(RestoreBackupSheet.Step)

    var id: String {
      switch self {
      case .protect(let step): return "protect.\(step)"
      case .restore(let step): return "restore.\(step)"
      }
    }
  }

  init(onFinish: @escaping @MainActor () -> Void) {
    self.onFinish = onFinish
    self.isPreview = false
    _route = State(initialValue: .checking)
  }

  /// Fixed route over a preview view model, for offline catalog captures.
  init(
    previewViewModel: BackupHubViewModel,
    route: FirstInstallBackupRoute,
    onFinish: @escaping @MainActor () -> Void = {}
  ) {
    self.onFinish = onFinish
    self.isPreview = true
    _viewModel = State(initialValue: previewViewModel)
    _route = State(initialValue: route)
  }

  var body: some View {
    ScrollView {
      VStack(spacing: Space.xxl) {
        FirstInstallBackupHeader(route: route)
        content
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.xxl)
      .padding(.bottom, Space.xxl)
    }
    .scrollIndicators(.hidden)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      FirstInstallBackupFooter(route: route, isWorking: isWorking, actions: footerActions)
    }
    .catbirdAnimation(MotionIntent.enter, value: route)
    .task {
      guard !isPreview, viewModel == nil else { return }
      await loadAndResolve()
    }
    .sheet(item: $childSheet, onDismiss: handleChildSheetDismissed) { sheet in
      childSheetContent(sheet)
    }
    .startFreshBackupConfirmation($startFreshPrompt) {
      await startFresh()
    }
    .accessibilityIdentifier("firstInstallSetup.backup")
  }

  // MARK: Content

  @ViewBuilder
  private var content: some View {
    VStack(spacing: Space.lg) {
      if let successMessage {
        CatbirdNotice(tone: .success, message: Text(successMessage))
      }
      if let error = viewModel?.errorMessage {
        CatbirdNotice(tone: .danger, message: Text(error))
          .accessibilityIdentifier("firstInstallSetup.backup.error")
      }

      switch route {
      case .checking:
        BirdSpinner(size: AvatarSize.xxl)
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.x3l)
      case .protect:
        FirstInstallBackupMethodsCard(rows: [.passkey, .recoveryCode])
      case .existingBackup:
        FirstInstallBackupMethodsCard(rows: [.restore, .startFresh])
      case .pendingDevice:
        if let approvalCopy = viewModel?.approvalCopy {
          CatbirdNotice(
            tone: .info,
            title: Text(approvalCopy.title),
            message: Text(approvalCopy.message)
          )
        }
        FirstInstallBackupMethodsCard(rows: [.linkDevice, .restore])
      case .protected:
        EmptyView()
      case .unavailable(let message):
        CatbirdNotice(tone: .warning, message: Text(message))
          .accessibilityIdentifier("firstInstallSetup.backup.unavailable")
      }
    }
  }

  private var isWorking: Bool {
    viewModel?.isWorking == true
  }

  @ViewBuilder
  private func childSheetContent(_ sheet: ChildSheet) -> some View {
    if let viewModel {
      switch sheet {
      case .protect(let step):
        ProtectBackupSheet(
          viewModel: viewModel,
          onOpenRestore: { childSheet = .restore(.chooseMethod) },
          initialStep: step
        )
      case .restore(let step):
        RestoreBackupSheet(viewModel: viewModel, initialStep: step)
      }
    }
  }

  private var footerActions: FirstInstallBackupFooter.Actions {
    FirstInstallBackupFooter.Actions(
      setUpPasskey: setUpPasskey,
      createRecoveryCode: createRecoveryCode,
      restore: { childSheet = .restore(.chooseMethod) },
      linkDevice: { childSheet = .restore(.linkFromOtherDevice) },
      startFresh: confirmStartFresh,
      finish: onFinish
    )
  }

  // MARK: Actions

  private func loadAndResolve() async {
    let coordinator = await appState?.getOrOpenMLSCoordinator()
    let model = viewModel ?? BackupHubViewModel(coordinator: coordinator)
    viewModel = model
    await resolveRoute(using: model)
  }

  /// Reads the backup state again and picks the page. The account's older backup history is
  /// checked directly, so the page offers restore before a passkey attempt would fail on it.
  private func resolveRoute(using model: BackupHubViewModel) async {
    await model.refreshStatus(appState: appState)
    var requiresRecovery: Bool?
    if let coordinator = model.coordinator {
      do {
        requiresRecovery = try await coordinator.labyrinthRecoveryPresence().requiresRecovery
      } catch {
        logger.error(
          "First-install backup: recovery presence check failed: \(error.localizedDescription, privacy: .public)"
        )
      }
    }
    route = FirstInstallBackupRoute.resolve(
      hasCoordinator: model.hasActiveCoordinator,
      health: model.healthState,
      isPendingDeviceApproval: model.isPendingDeviceApproval,
      requiresRecovery: requiresRecovery
    )
    logger.info("First-install backup route: \(String(describing: route), privacy: .public)")
  }

  private func setUpPasskey() {
    guard let viewModel, !viewModel.isWorking else { return }
    successMessage = nil
    Task { @MainActor in
      let outcome = await viewModel.enrollPasskey(appState: appState)
      switch outcome {
      case .registered:
        childSheet = .protect(.passkeyDone)
      case .confirmationRequiredExistingPasskey:
        // A passkey already protects this backup.
        viewModel.isConfirmingAdditionalPasskey = false
        route = .protected
      case .needsRestoreFirst, .none:
        // An older backup turned up while preparing; offer restore instead of failing.
        guard !isPreview, viewModel.errorMessage != nil || outcome != nil else { return }
        let error = viewModel.errorMessage
        await resolveRoute(using: viewModel)
        if route == .protect {
          viewModel.errorMessage = error
        }
      }
    }
  }

  private func createRecoveryCode() {
    guard let viewModel, !viewModel.isWorking else { return }
    successMessage = nil
    Task { @MainActor in
      if let receipt = await viewModel.generateRecoveryCode(appState: appState) {
        childSheet = .protect(.recoveryCodeDisplay(receipt))
      } else if !isPreview, viewModel.errorMessage != nil {
        let error = viewModel.errorMessage
        await resolveRoute(using: viewModel)
        if route == .protect {
          viewModel.errorMessage = error
        }
      }
    }
  }

  private func confirmStartFresh() {
    guard let viewModel else { return }
    startFreshPrompt = StartFreshBackupPrompt(
      isPendingDeviceApproval: viewModel.isPendingDeviceApproval,
      approvalState: viewModel.approvalState
    )
  }

  private func startFresh() async {
    guard let viewModel else { return }
    guard let message = await viewModel.startFreshBackup(appState: appState) else { return }
    successMessage = message
    await resolveRoute(using: viewModel)
    if route == .existingBackup {
      // The old history is gone; whatever presence still reports, protect the new backup.
      route = .protect
    }
  }

  private func handleChildSheetDismissed() {
    guard let viewModel, !isPreview else { return }
    Task { @MainActor in
      let errorBeforeRefresh = viewModel.errorMessage
      await resolveRoute(using: viewModel)
      if route != .protected, viewModel.errorMessage == nil {
        viewModel.errorMessage = errorBeforeRefresh
      }
    }
  }
}
