import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// View for creating a new named Circle Space.
struct CreateCircleView: View {
  var onCreated: ((CircleSummary) -> Void)?

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  @State private var viewModel: CircleManagementViewModel?
  @State private var name: String = ""
  @State private var selectedMembers: [AppBskyActorDefs.ProfileViewBasic] = []
  @State private var showingMemberPicker = false
  @State private var showingBackupSetup = false
  @State private var showingDiscardConfirmation = false
  @State private var isSubmitting = false
  private var authCoordinator: CircleAppViewAuthCoordinator { .shared }

  private var activeViewModel: CircleManagementViewModel? {
    guard let model = viewModel, model.userDID == appState.userDID else { return nil }
    return model
  }

  private var hasUnsavedChanges: Bool {
    guard activeViewModel?.state != .complete, activeViewModel?.hasCreatedSpace != true else {
      return false
    }
    return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !selectedMembers.isEmpty
  }

  var body: some View {
    NavigationStack {
      Form {
        NewCirclePreviewCard(
          name: name,
          isEncrypted: activeViewModel?.createEncrypted ?? false,
          selectedMembers: selectedMembers
        )

        NewCircleFields(name: $name, selectedMembers: $selectedMembers) { showingMemberPicker = true }

        if let model = activeViewModel, let availability = model.encryptionAvailability {
          CreateCircleEncryptionSection(
            model: model,
            availability: availability,
            supportsImages: appState.circleSupportsImages,
            onSetupBackups: { showingBackupSetup = true },
            onCheckMembers: { retryMemberCheck(model) }
          )
        }

        NewCirclePrivacySection()

        if let model = activeViewModel {
          CreateCircleStatusSection(
            model: model,
            isSubmitting: isSubmitting,
            onRetryActivation: retryActivation
          )
        }
      }
      .disabled(isSubmitting)
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle("New Circle")
      .platformInlineNavigationTitle()
      .interactiveDismissDisabled(isSubmitting || hasUnsavedChanges)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            if hasUnsavedChanges {
              showingDiscardConfirmation = true
            } else {
              dismiss()
            }
          }
          .disabled(isSubmitting)
          .accessibilityLabel("Cancel creating circle")
        }

        ToolbarItem(placement: .confirmationAction) {
          confirmationToolbarContent
        }
      }
      .confirmationDialog(
        "Discard New Circle?",
        isPresented: $showingDiscardConfirmation,
        titleVisibility: .visible
      ) {
        Button("Discard", role: .destructive) {
          dismiss()
        }
        Button("Keep Editing", role: .cancel) {}
      } message: {
        Text("Your Circle name and selected members won't be saved.")
      }
      .sheet(isPresented: $showingMemberPicker) {
        CircleMemberPickerView(
          selection: $selectedMembers,
          disclosure: CircleManagementCopy.addMemberDisclosure
        )
      }
      .circleBackupSetupSheet(isPresented: $showingBackupSetup) {
        Task {
          if let model = activeViewModel { await previewMembers(model) }
        }
      }
      .task(id: appState.userDID) {
        await resetAndLoadAccount()
      }
      .task(id: "\(appState.userDID):\(selectedMembers.map { $0.did.didString() }.joined(separator: ","))") {
        await refreshMemberPreview()
      }
    }
  }
}

extension CreateCircleView {
  @ViewBuilder
  private var confirmationToolbarContent: some View {
    if isSubmitting || activeViewModel?.state == .submitting {
      ProgressView()
    } else if activeViewModel?.canRetryActivation == true || activeViewModel?.hasCreatedSpace == true {
      Button("Retry") {
        retryActivation()
      }
      .appFont(AppTextRole.body.weight(.semibold))
      .accessibilityLabel("Retry Activation")
    } else {
      Button("Create") {
        createCircle()
      }
      .appFont(AppTextRole.body.weight(.semibold))
      .disabled(!isFormValid || isSubmitting || activeViewModel?.encryptionAvailability == nil)
      .accessibilityLabel("Create Circle")
      .accessibilityHint("Validates name and member DIDs, then creates the Circle")
    }
  }

  private var isFormValid: Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return (1...64).contains(trimmed.count)
  }

  private func resetAndLoadAccount() async {
    let currentDID = appState.userDID
    if viewModel?.userDID != currentDID {
      viewModel = nil
      selectedMembers = []
      showingMemberPicker = false
      showingBackupSetup = false
      showingDiscardConfirmation = false
      isSubmitting = false
    }
    guard !currentDID.isEmpty else { return }
    if viewModel == nil {
      let model = CircleManagementViewModel(
        service: appState.circleService,
        userDID: currentDID
      )
      viewModel = model
      await previewMembers(model)
    }
  }

  private func refreshMemberPreview() async {
    // Spec §9: shows whether this Circle will be encrypted and which picked
    // members an encrypted create would leave out, before Create.
    let currentDID = appState.userDID
    guard !currentDID.isEmpty else { return }
    if viewModel?.userDID != currentDID {
      viewModel = CircleManagementViewModel(
        service: appState.circleService,
        userDID: currentDID
      )
    }
    guard let model = activeViewModel else { return }
    for profile in selectedMembers {
      model.knownHandles[profile.did.didString()] = "\(profile.handle)"
    }
    await previewMembers(model)
  }

  private func previewMembers(_ model: CircleManagementViewModel) async {
    await model.prepareCreate(memberDIDs: selectedMembers.map(\.did)) {
      let granted = await appState.hasEncryptedCirclePermissions()
      return granted && activeViewModel === model && appStateManager.lifecycle.userDID == model.userDID
    }
  }

  private func ensureCirclePermission(_ model: CircleManagementViewModel, encrypted: Bool) async throws {
    try await CircleEnablement.ensurePermission(
      encrypted: encrypted, accountDID: model.userDID, appState: appState,
      manager: appStateManager, using: webAuthenticationSession
    )
  }

  private func retryMemberCheck(_ model: CircleManagementViewModel) {
    guard !isSubmitting, activeViewModel === model else { return }
    isSubmitting = true
    Task {
      defer { isSubmitting = false }
      do {
        try await ensureCirclePermission(model, encrypted: true)
        model.state = .idle
        await model.prepareCreate(memberDIDs: selectedMembers.map(\.did), checkOwnerOnly: true)
      } catch is CancellationError, GatewayPermissionError.cancelled, GatewayPermissionError.stateChanged {
        // Keep the current selection for another attempt.
      } catch {
        if let message = UserFacingError.message(for: error, action: String(localized: "check Circle members")) {
          model.state = .failed(message: message)
        }
      }
    }
  }

  /// Ensures standalone AppView OAuth consent is granted for the active account before Space creation or activation.
  @MainActor
  private func ensureAppViewConsent() async throws {
    let currentDID = appState.userDID
    guard !currentDID.isEmpty,
          appStateManager.lifecycle.userDID == currentDID,
          let did = try? DID(didString: currentDID)
    else {
      throw GatewayPermissionError.stateChanged
    }
    try await authCoordinator.ensureAuthorization(did: did, using: webAuthenticationSession)
    guard appState.userDID == currentDID,
          appStateManager.lifecycle.userDID == currentDID
    else {
      throw GatewayPermissionError.stateChanged
    }
  }

  private func createCircle() {
    guard let model = viewModel, model.userDID == appState.userDID else { return }
    guard !isSubmitting, model.state != .submitting else { return }
    if model.canRetryActivation || model.hasCreatedSpace {
      retryActivation()
      return
    }
    guard isFormValid else { return }

    let memberDIDs = selectedMembers.map(\.did)
    isSubmitting = true

    Task {
      defer { isSubmitting = false }
      await performCreateCircle(model: model, memberDIDs: memberDIDs)
    }
  }

  private func performCreateCircle(model: CircleManagementViewModel, memberDIDs: [DID]) async {
    do {
      if appState.isMLSRuntimeAllowed, model.encryptionAvailability == .noEncryptionContext {
        guard await appState.getOrOpenMLSCoordinator() != nil else {
          throw CircleError.invalidParameter(CircleManagementCopy.encryptionCheckFailed)
        }
      }
      guard activeViewModel === model else { throw GatewayPermissionError.stateChanged }
      let created = try await model.createCircle(
        name: name, memberDIDs: memberDIDs,
        authorize: { encrypted in
          try await ensureCirclePermission(model, encrypted: encrypted)
        },
        authorizeActivation: {
          guard activeViewModel === model else { throw GatewayPermissionError.stateChanged }
          try await ensureAppViewConsent()
        }
      )
      if model.state == .complete {
        dismiss()
        onCreated?(created)
        return
      }
      try await reauthorizeAndRetryActivationIfNeeded(model: model)
    } catch is CancellationError, GatewayPermissionError.cancelled {
      if !model.hasCreatedSpace && !model.canRetryActivation {
        model.state = .idle
      }
    } catch {
      reportCreateFailure(error, for: model)
    }
  }

  private func reauthorizeAndRetryActivationIfNeeded(model: CircleManagementViewModel) async throws {
    guard activeViewModel === model,
          model.canRetryActivation,
          authCoordinator.needsAuthorization(for: model.userDID)
    else {
      return
    }
    try await ensureAppViewConsent()
    guard model.userDID == appStateManager.lifecycle.userDID else {
      throw GatewayPermissionError.stateChanged
    }
    try await model.retryActivation()
    if model.state == .complete {
      let activated = model.circle
      dismiss()
      onCreated?(activated)
    }
  }

  private func reportCreateFailure(_ error: Error, for model: CircleManagementViewModel) {
    Logger(subsystem: "blue.catbird", category: "CreateCircle")
      .error("Failed to create Circle: \(error.localizedDescription, privacy: .public)")
    let action = model.hasCreatedSpace
      ? String(localized: "activate this Circle", comment: "Action phrase when activating a newly created Circle fails")
      : String(localized: "create this Circle", comment: "Action phrase when creating a Circle fails")
    if let message = (error as? CircleError)?.userFacingMessage(action: action)
      ?? UserFacingError.message(for: error, action: action)
    {
      model.state = model.hasCreatedSpace
        ? .activationFailed(message: message)
        : .failed(message: message)
    }
  }

  private func retryActivation() {
    guard let model = viewModel, model.userDID == appState.userDID else { return }
    guard model.canRetryActivation || model.hasCreatedSpace else { return }
    guard !isSubmitting, model.state != .submitting else { return }

    isSubmitting = true

    Task {
      defer { isSubmitting = false }
      var startedRetry = false
      do {
        try await ensureCirclePermission(model, encrypted: model.circle.isEncrypted)
        try await ensureAppViewConsent()
        guard model.userDID == appStateManager.lifecycle.userDID else {
          throw GatewayPermissionError.stateChanged
        }
        startedRetry = true
        try await model.retryActivation()
        if model.state == .complete {
          let created = model.circle
          dismiss()
          onCreated?(created)
        }
      } catch is CancellationError, GatewayPermissionError.cancelled {
        // User dismissed the consent sheet; preserve partial state (.activationFailed)
      } catch {
        if !startedRetry {
          Logger(subsystem: "blue.catbird", category: "CreateCircle")
            .error("Failed to authorize Circle activation retry: \(error.localizedDescription, privacy: .public)")
          let action = String(localized: "activate this Circle", comment: "Action phrase when retrying Circle activation fails")
          if let message = (error as? CircleError)?.userFacingMessage(action: action)
            ?? UserFacingError.message(for: error, action: action)
          {
            model.state = .activationFailed(message: message)
          }
        }
      }
    }
  }
}
