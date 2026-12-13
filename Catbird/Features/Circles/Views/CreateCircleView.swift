import OSLog
import SwiftUI
import Petrel
import PetrelCatbird

/// View for creating a new named Circle Space.
struct CreateCircleView: View {
  var onCreated: ((CircleSummary) -> Void)? = nil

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
        Section {
          CatbirdNotice(
            tone: .info,
            title: Text("Private feed for close friends"),
            message: Text("Only people you add can read or reply to posts in this Circle — separate from public Lists and encrypted group chats.")
          )
        }

        Section("Circle Name") {
          TextField("e.g. Close Friends, Family", text: $name)
            .accessibilityLabel("Circle name")
            .accessibilityHint("Name must be between 1 and 64 characters")

          Text(
            "\(name.trimmingCharacters(in: .whitespacesAndNewlines).count)/64 characters",
            comment: "Character count indicator for Circle name out of 64 maximum characters — %1$lld is the current character count."
          )
            .appFont(AppTextRole.caption2)
            .foregroundStyle(name.trimmingCharacters(in: .whitespacesAndNewlines).count > 64 ? .red : .secondary)
        }

        Section {
          ForEach(selectedMembers, id: \.did) { profile in
            let targetName = profile.displayName ?? "@\(profile.handle)"
            HStack(spacing: 12) {
              AsyncProfileImage(url: URL(string: profile.avatar?.uriString() ?? ""), size: 36)
              VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: profile.displayName ?? "@\(profile.handle)")
                  .appFont(AppTextRole.subheadline).fontWeight(.medium)
                  .lineLimit(1)
                Text(verbatim: "@\(profile.handle)")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer()
              CatbirdIconButton(
                systemImage: "minus",
                label: Text(
                  "Remove \(targetName)",
                  comment: "Accessibility label for button to remove an initial member while creating a Circle — %1$@ is their display name or @handle."
                ),
                kind: .destructive,
                size: .sm
              ) {
                selectedMembers.removeAll { $0.did.didString() == profile.did.didString() }
              }
            }
          }

          Button {
            showingMemberPicker = true
          } label: {
            Label("Add Members", systemImage: "person.badge.plus")
          }
          .disabled(selectedMembers.count >= 150)
          .accessibilityLabel("Add Members")
          .accessibilityHint("Search for people to add to this Circle")
        } header: {
          Text(
            "Initial Members (\(selectedMembers.count)/150)",
            comment: "Section header showing initial Circle members out of maximum 150 — %1$lld is the selected member count."
          )
        } footer: {
          Text("You can also add members after the Circle is created.")
        }

        if let vm = activeViewModel, let availability = vm.encryptionAvailability {
          if availability == .checkFailed {
            Section {
              Label(CircleManagementCopy.encryptionCheckFailed, systemImage: "exclamationmark.triangle")
                .appFont(AppTextRole.caption)
                .foregroundStyle(catbirdTheme.text(.secondary))
            }
          } else if !vm.createEncrypted {
            Section {
              VStack(alignment: .leading, spacing: Space.sm) {
                Text(CircleManagementCopy.availabilityHint(for: availability, flow: .create))
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(catbirdTheme.text(.secondary))

                if availability == .notEnrolled {
                  Button(CircleManagementCopy.setupEncryptedBackupsCTA) {
                    showingBackupSetup = true
                  }
                  .buttonStyle(.catbird(.tonal, size: .sm))
                  .accessibilityIdentifier("createCircle.setupEncryptedBackups")
                }
              }
            } header: {
              Text("Encryption")
            }
          } else {
            Section {
              VStack(alignment: .leading, spacing: Space.xs) {
                CatbirdBadge("End-to-end encrypted", systemImage: "lock.fill", tone: .success)
                Text(
                  appState.circleSupportsImages
                    ? String(localized: "Posts and media in this Circle are encrypted so only members' devices can read them.")
                    : String(localized: "Posts in this Circle are encrypted so only members' devices can read them.")
                )
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(catbirdTheme.text(.secondary))
              }

              if let failure = vm.createEligibilityFailure {
                VStack(alignment: .leading, spacing: Space.sm) {
                  CatbirdNotice(
                    tone: .warning,
                    message: Text(
                      vm.createEligibilityDetail
                        ?? CircleManagementCopy.eligibilityFailure(failure, flow: .create)
                    )
                  )
                  HStack(spacing: Space.sm) {
                    Button("Try Again") {
                      Task { await vm.prepareCreate(memberDIDs: selectedMembers.map(\.did)) }
                    }
                    .buttonStyle(.catbird(.tonal, size: .sm))

                    if vm.createEligibilityDetail != nil {
                      Button(CircleManagementCopy.setupEncryptedBackupsCTA) {
                        showingBackupSetup = true
                      }
                      .buttonStyle(.catbird(.outline, size: .sm))
                    }
                  }
                }
              }

              ForEach(vm.createIneligible, id: \.did) { entry in
                Label(vm.ineligibleMessage(for: entry.did), systemImage: "lock.slash")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(catbirdTheme.text(.secondary))
              }
            } header: {
              Text("Encryption")
            }
          }
        }

        Section {
          Label {
            Text(CircleManagementCopy.addMemberDisclosure)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.text(.secondary))
          } icon: {
            Image(systemName: "clock.arrow.circlepath")
              .foregroundStyle(catbirdTheme.accentChrome)
          }
          .accessibilityLabel("Membership history disclosure")
        } header: {
          Text("Privacy & Permissions")
        } footer: {
          Text("When you tap Create, Catbird may open a brief browser prompt to approve Circle permissions for your account before activating the Circle.")
        }

        if let vm = activeViewModel {
          switch vm.state {
          case .submitting:
            Section {
              HStack {
                ProgressView()
                  .padding(.trailing, 8)
                Group {
                  if vm.hasCreatedSpace {
                    Text("Activating Circle...", comment: "Progress message while activating a newly created Circle with the AppView.")
                  } else {
                    Text("Creating Circle...", comment: "Progress message while creating a new Circle Space on the user's PDS.")
                  }
                }
                  .appFont(AppTextRole.subheadline)
                  .foregroundStyle(.secondary)
              }
            }
          case .failed(let message), .upgradeIncomplete(let message):
            Section {
              Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .appFont(AppTextRole.subheadline)
            }
          case .activationFailed(let message):
            Section {
              VStack(alignment: .leading, spacing: 8) {
                Label("Circle created, but AppView activation failed", systemImage: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
                  .appFont(AppTextRole.subheadline).fontWeight(.semibold)
                Text(message)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(.secondary)
                Button("Retry Activation") {
                  retryActivation()
                }
                .buttonStyle(.catbird(.tonal, size: .md))
                .disabled(isSubmitting)
                .accessibilityLabel("Retry Circle activation")
              }
            }
          case .complete:
            Section {
              Label("Circle Created Successfully", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .appFont(AppTextRole.subheadline).fontWeight(.semibold)
            }
          case .idle:
            if isSubmitting {
              Section {
                HStack {
                  ProgressView()
                    .padding(.trailing, 8)
                  Text("Authorizing...")
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
        }
      }
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle("New Circle")
      .modifier(CreateCircleInlineTitleModifier())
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
          if isSubmitting || activeViewModel?.state == .submitting {
            ProgressView()
          } else if activeViewModel?.canRetryActivation == true || activeViewModel?.hasCreatedSpace == true {
            Button("Retry") {
              retryActivation()
            }
            .fontWeight(.semibold)
            .accessibilityLabel("Retry Activation")
          } else {
            Button("Create") {
              createCircle()
            }
            .fontWeight(.semibold)
            .disabled(!isFormValid || isSubmitting || activeViewModel?.state == .submitting)
            .accessibilityLabel("Create Circle")
            .accessibilityHint("Validates name and member DIDs, then creates the Circle")
          }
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
      .sheet(isPresented: $showingBackupSetup, onDismiss: {
        Task {
            await activeViewModel?.prepareCreate(memberDIDs: selectedMembers.map(\.did))
        }
      }) {
        NavigationStack {
          LabyrinthSettingsAndRestoreView(
            coordinator: appState.mlsCoordinator,
            currentDeviceId: appState.resolvedMLSDeviceID()
          )
          .id(appState.mlsCoordinator?.accountDidHash)
          .task {
            if appState.mlsCoordinator == nil, appState.isMLSRuntimeAllowed {
              _ = await appState.getOrOpenMLSCoordinator()
            }
          }
          .catbirdSheetToolbar(cancelTitle: "Done", onCancel: {
            showingBackupSetup = false
          })
        }
        .environment(appState)
        .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      }
      .task(id: appState.userDID) {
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
          await model.prepareCreate(memberDIDs: selectedMembers.map(\.did))
        }
      }
      .task(id: "\(appState.userDID):\(selectedMembers.map { $0.did.didString() }.joined(separator: ","))") {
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
        guard let vm = activeViewModel else { return }
        for profile in selectedMembers {
          vm.knownHandles[profile.did.didString()] = "\(profile.handle)"
        }
        await vm.prepareCreate(memberDIDs: selectedMembers.map(\.did))
      }
    }
  }

  private var isFormValid: Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return (1...64).contains(trimmed.count)
  }

  /// Ensures the Circle Space scope is granted, presenting the gateway's
  /// consent page if the session lacks it. Creating a Space requires
  /// `manage=create` on `space:blue.catbird.circle`, which is not part of the
  /// initial sign-in grant.
  @MainActor
  private func ensureCirclePermission(_ permission: GatewayPermission) async throws {
    let expectedDID = appState.userDID
    try await appStateManager.authentication.ensureGatewayPermission(permission) { authURL in
      try await webAuthenticationSession.authenticateCatbird(
        using: authURL,
        callbackRoute: .permissionCallback,
        preferredBrowserSession: .shared
      )
    }
    guard appState.userDID == expectedDID,
          appStateManager.lifecycle.userDID == expectedDID else {
      throw GatewayPermissionError.stateChanged
    }
  }

  /// Ensures standalone AppView OAuth consent is granted for the active account before Space creation or activation.
  @MainActor
  private func ensureAppViewConsent() async throws {
    let currentDID = appState.userDID
    guard !currentDID.isEmpty,
          appStateManager.lifecycle.userDID == currentDID,
          let did = try? DID(didString: currentDID) else {
      throw GatewayPermissionError.stateChanged
    }
    try await authCoordinator.ensureAuthorization(did: did, using: webAuthenticationSession)
    guard appState.userDID == currentDID,
          appStateManager.lifecycle.userDID == currentDID else {
      throw GatewayPermissionError.stateChanged
    }
  }

  private func createCircle() {
    guard let vm = viewModel, vm.userDID == appState.userDID else { return }
    guard !isSubmitting, vm.state != .submitting else { return }
    if vm.canRetryActivation || vm.hasCreatedSpace {
      retryActivation()
      return
    }
    guard isFormValid else { return }

    let memberDIDs = selectedMembers.map(\.did)
    isSubmitting = true

    Task {
      defer { isSubmitting = false }
      do {
        // An encrypted create (spec §9) needs the encrypted Space type's scope.
        try await ensureCirclePermission(vm.createEncrypted ? .circleEncryptedSpaces : .circleSpaces)
        try await ensureAppViewConsent()
        guard vm.userDID == appStateManager.lifecycle.userDID else {
          throw GatewayPermissionError.stateChanged
        }
        let created = try await vm.createCircle(name: name, memberDIDs: memberDIDs)
        if vm.state == .complete {
          dismiss()
          onCreated?(created)
          return
        }
        // If AppView refused activation because its cached OAuth session expired,
        // automatically re-authorize once and retry activation in the same flow.
        if vm.canRetryActivation, authCoordinator.needsAuthorization(for: appState.userDID) {
          try await ensureAppViewConsent()
          guard vm.userDID == appStateManager.lifecycle.userDID else {
            throw GatewayPermissionError.stateChanged
          }
          try await vm.retryActivation()
          if vm.state == .complete {
            let activated = vm.circle
            dismiss()
            onCreated?(activated)
          }
        }
      } catch is CancellationError, GatewayPermissionError.cancelled {
        // User dismissed the consent sheet; preserve form in idle state unless Space was created
        if !vm.hasCreatedSpace && !vm.canRetryActivation {
          vm.state = .idle
        }
      } catch {
        Logger(subsystem: "blue.catbird", category: "CreateCircle")
          .error("Failed to create Circle: \(error.localizedDescription, privacy: .public)")
        let action = vm.hasCreatedSpace
          ? String(localized: "activate this Circle", comment: "Action phrase when activating a newly created Circle fails")
          : String(localized: "create this Circle", comment: "Action phrase when creating a Circle fails")
        if let message = (error as? CircleError)?.userFacingMessage(action: action)
          ?? UserFacingError.message(for: error, action: action) {
          vm.state = vm.hasCreatedSpace
            ? .activationFailed(message: message)
            : .failed(message: message)
        }
      }
    }
  }

  private func retryActivation() {
    guard let vm = viewModel, vm.userDID == appState.userDID else { return }
    guard vm.canRetryActivation || vm.hasCreatedSpace else { return }
    guard !isSubmitting, vm.state != .submitting else { return }

    isSubmitting = true

    Task {
      defer { isSubmitting = false }
      var startedRetry = false
      do {
        try await ensureAppViewConsent()
        guard vm.userDID == appStateManager.lifecycle.userDID else {
          throw GatewayPermissionError.stateChanged
        }
        startedRetry = true
        try await vm.retryActivation()
        if vm.state == .complete {
          let created = vm.circle
          dismiss()
          onCreated?(created)
        }
      } catch is CancellationError, GatewayPermissionError.cancelled {
        // User dismissed the consent sheet; preserve partial state (.activationFailed)
      } catch {
        // Once retryActivation starts, the view model owns the activation failure message
        // (including consentNotAccepted when AppView refuses right after fresh consent).
        if !startedRetry {
          Logger(subsystem: "blue.catbird", category: "CreateCircle")
            .error("Failed to authorize Circle activation retry: \(error.localizedDescription, privacy: .public)")
          let action = String(localized: "activate this Circle", comment: "Action phrase when retrying Circle activation fails")
          if let message = (error as? CircleError)?.userFacingMessage(action: action)
            ?? UserFacingError.message(for: error, action: action) {
            vm.state = .activationFailed(message: message)
          }
        }
      }
    }
  }
}

private struct CreateCircleInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
