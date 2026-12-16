import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI
import UniformTypeIdentifiers

struct CARFileDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        if let carType = UTType(filenameExtension: "car") {
            return [carType, .data]
        }
        return [.data]
    }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// The single "Account" page: profile and handle, data export, Circles, drafts, security, and
/// the sign-out / erase / delete controls.
struct AccountSecuritySettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager
    @Environment(\.catbirdTheme) private var catbirdTheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    let initialFocus: SettingsControlID?

    private let logger = Logger(subsystem: "blue.catbird", category: "AccountSettings")

    // Profile and automation label
    @State private var isLoading = true
    @State private var hasLoadedOnce = false
    @State private var profile: AppBskyActorDefs.ProfileViewDetailed?
    @State private var isBotAccount = false
    @State private var hasConfirmedAccountType = false
    @State private var mountedAccountDID: String?
    @State private var mountedAccountRevision: UInt64 = 0

    // Export
    @State private var isExportingData = false
    @State private var exportDocument: CARFileDocument?
    @State private var isShowingFileExporter = false
    @State private var exportFilename = "repository.car"
    @State private var exportTask: Task<Void, Never>?

    // Circles
    @State private var circleSetupTask: Task<Void, Never>?
    @State private var circleSetupID: UUID?
    @State private var circleSetupError: String?

    // Drafts
    @State private var draftSyncOn = ExperimentalSettings.shared.draftSyncEnabled
    @State private var changingDraftSync = false

    // Security and sign out
    @State private var changingAppLock = false
    @State private var signOutPreflight = SignOutPreflightCoordinator()
    @State private var accountDeletionTarget: AccountDeletionTarget?
    @State private var confirmingDeactivation = false
    @State private var isDeactivatingAccount = false

    // Alerts
    @State private var alert: AccountAlert?

    private struct AccountAlert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }

    // MARK: - Body

    var body: some View {
        SettingsFocusedForm(initialFocus: initialFocus, isReady: hasLoadedOnce || !isLoading) {
            SettingsScopeSection()
            SettingsPersistenceStatusSection(settings: appState.appSettings)
            profileSection
            providerSignInSection
            exportSection
            circlesSection
            draftsSection
            securitySection
            accountActionsSection
        }
        .navigationTitle("Account")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
        .sheet(item: $accountDeletionTarget) { target in
            AccountDeletionSheet(target: target)
                .environment(\.openURL, OpenURLAction { url in .systemAction(url) })
        }
        .fileExporter(
            isPresented: $isShowingFileExporter,
            document: exportDocument,
            contentType: UTType(filenameExtension: "car") ?? .data,
            defaultFilename: exportFilename
        ) { result in
            switch result {
            case .success(let url):
                logger.info("Successfully exported repository CAR file to \(url.path)")
            case .failure(let error):
                logger.error("Failed to save exported CAR file: \(error.localizedDescription)")
                alert = AccountAlert(title: "Couldn’t Save Export", message: "Your data wasn’t saved. Try exporting again.")
            }
            exportDocument = nil
        }
        .task(id: appState.userDID) {
            if mountedAccountDID != nil, mountedAccountDID != appState.userDID {
                hasLoadedOnce = false
            }
            mountedAccountDID = appState.userDID
            mountedAccountRevision = AppStateManager.shared.settingsAccountContextRevision
            draftSyncOn = ExperimentalSettings.shared.draftSyncEnabled
            await appState.probeCircleCapabilitiesIfNeeded()
            await signOutPreflight.refreshApprovalState(using: appState)
            await loadAccountDetails()
        }
        .signOutPreflight(coordinator: signOutPreflight) {
            dismiss()
        }
        .confirmationDialog("Deactivate Account?", isPresented: $confirmingDeactivation, titleVisibility: .visible) {
            Button("Deactivate Account", role: .destructive) {
                deactivateAccount()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your profile, posts, and feeds will be temporarily hidden. Your handle, social graph, and encrypted chat backups stay intact, and you can reactivate anytime by signing back in.")
        }
        .alert(
            alert?.title ?? "",
            isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } }),
            presenting: alert
        ) { _ in
            Button("OK", role: .cancel) { }
        } message: { item in
            Text(item.message)
        }
        .interactiveDismissDisabled(signOutPreflight.isSigningOut || changingAppLock || isExportingData || isDeactivatingAccount)
        .onChange(of: appStateManager.lifecycle.userDID) { _, _ in
            cancelCircleSetup()
        }
        .onDisappear {
            cancelCircleSetup()
            exportTask?.cancel()
            exportTask = nil
        }
    }

    // MARK: - Profile & Handle

    private var profileSection: some View {
        Section("Profile & Handle") {
            if isLoading && !hasLoadedOnce {
                ProgressView("Loading account details…")
            } else if let profile {
                LabeledContent("Handle", value: "@\(profile.handle.description)")
                    .settingsControl(.init(rawValue: "account.handle"))
            } else {
                LabeledContent("Handle", value: "Unavailable")
                    .settingsControl(.init(rawValue: "account.handle"))
            }
            SettingsLink(
                screen: .automationLabel,
                summary: hasConfirmedAccountType ? (isBotAccount ? "On" : "Off") : "Unknown",
                systemImage: "person.crop.rectangle.badge.plus",
                family: .account
            )
            .settingsControl(.init(rawValue: "account.automation"))
            Button {
                showProviderPage()
            } label: {
                Label("Hosting Provider", systemImage: "arrow.up.right.square")
            }
            .disabled(appState.userDID.isEmpty || isExportingData)
            .settingsControl(.init(rawValue: "account.management"))
        }
    }

    private var providerSignInSection: some View {
        Section {
            Button {
                showProviderPage(.appPasswords)
            } label: {
                Label("App Passwords", systemImage: "key")
            }
            .settingsControl(.init(rawValue: "account.appPasswords"))
            Button {
                showProviderPage(.email)
            } label: {
                Label("Account Email", systemImage: "envelope")
            }
            .settingsControl(.init(rawValue: "account.email"))
            Button {
                showProviderPage(.recovery)
            } label: {
                Label("Reset Password", systemImage: "lock.open")
            }
            .settingsControl(.init(rawValue: "account.recovery"))
        } header: {
            Text("Sign-In & Recovery")
        } footer: {
            Text("Your hosting provider manages these settings. You can review where each link goes before opening it.")
        }
        .disabled(appState.userDID.isEmpty || isExportingData)
    }

    // MARK: - Export

    private var exportSection: some View {
        Section {
            Button {
                exportRepositoryData()
            } label: {
                if isExportingData {
                    HStack {
                        Text("Preparing Your Download…")
                        Spacer()
                        ProgressView()
                    }
                } else {
                    Label("Download Your Posts and Data", systemImage: "arrow.down.doc")
                }
            }
            .disabled(isLoading || isExportingData)
            .settingsControl(.init(rawValue: "account.export"))
        } footer: {
            Text("Saves a copy of your public Bluesky data (posts, likes, follows, and profile) as a .car file. Chats and drafts aren’t included.")
        }
    }

    // MARK: - Circles

    private var circlesSection: some View {
        Section {
            switch appState.circleCapability {
            case .supported:
                Label("Circles Enabled", systemImage: "checkmark.circle.fill")
            case .unsupported:
                Text("Your account’s server doesn’t support Circles.")
                    .foregroundStyle(catbirdTheme.text(.secondary))
                Button("Check Again") { configureCircles(requestPermission: false) }
                    .disabled(circleSetupID != nil)
            case .unknown:
                Text("Catbird hasn’t checked whether your account’s server supports Circles.")
                    .foregroundStyle(catbirdTheme.text(.secondary))
                Button("Enable Circles") { configureCircles(requestPermission: true) }
                    .accessibilityIdentifier("settings.enableCircles")
                    .disabled(circleSetupID != nil)
            }
            if circleSetupID != nil {
                ProgressView("Checking Circles…")
            }
            if let circleSetupError {
                Text(circleSetupError)
                    .foregroundStyle(catbirdTheme.text(.secondary))
            }
        } header: {
            Text("Circles")
        } footer: {
            Text("Circles lets you share with a chosen group of people. It needs a Bluesky server that supports Circles. Enabling it asks for permission, then checks your server. Permission alone doesn’t mean your server supports it.")
        }
    }

    // MARK: - Drafts

    private var draftsSection: some View {
        Section {
            Toggle("Sync Drafts with Bluesky", isOn: Binding(
                get: { draftSyncOn },
                set: { changeDraftSync($0) }
            ))
            .disabled(changingDraftSync)
            .settingsControl(.init(rawValue: "account.draftSync"))
        } header: {
            Text("Drafts")
        } footer: {
            Text(draftSyncOn
                ? "Your unsent drafts are kept in your Bluesky account so they appear on your other devices. Turning this off stops syncing; drafts already saved on Bluesky or on this device are not deleted."
                : "Off. Drafts stay on this device only. Turning this on saves your unsent drafts to your Bluesky account so they appear on your other devices.")
        }
    }

    // MARK: - Security

    private var securitySection: some View {
        Section {
            // Shown whenever the lock is on, so it can be turned off after Face ID or
            // Touch ID is removed from the device.
            if AppStateManager.shared.appLock.showsPreferenceToggle(
                deviceHasBiometrics: AppStateManager.shared.authentication.biometricType != .none
            ) {
                Toggle("Require App Unlock", isOn: Binding(
                    get: { AppStateManager.shared.appLock.isEnabled },
                    set: { requested in changeAppLock(requested) }
                ))
                .disabled(changingAppLock)
                .settingsControl(.init(rawValue: "account.appLock"))
                if changingAppLock { ProgressView("Updating app unlock…") }
            }
            let localDeviceId = appState.resolvedMLSDeviceID()
            HStack(spacing: Space.xs) {
                Text(AppState.localMLSDeviceDisplayName(shortDeviceId: localDeviceId))
                    .appFont(AppTextRole.subheadline.weight(.medium))
                CatbirdBadge("This Device", tone: .accent)
                if signOutPreflight.approvalState?.isPending == true {
                    CatbirdBadge("Waiting for Approval", tone: .warning)
                }
                Spacer()
            }
            .contextMenu {
                Button("Copy Device ID", systemImage: "doc.on.doc") {
                    PlatformApplication.copyToClipboard(localDeviceId)
                }
            }
            NavigationLink(destination: DeviceManagementView()) {
                Label("Devices", systemImage: "ipad.landscape.and.iphone")
            }
            .settingsControl(.init(rawValue: "account.mlsDevices"))

            NavigationLink(
                destination: LabyrinthSettingsAndRestoreView(
                    coordinator: appState.mlsCoordinator,
                    currentDeviceId: localDeviceId
                )
                .id(appState.mlsCoordinator?.accountDidHash)
            ) {
                Label("Chat Backup & Recovery", systemImage: "key.icloud.fill")
            }
            .accessibilityIdentifier("settings.encryptedChatBackups")
            .settingsControl(.init(rawValue: "account.labyrinthBackup"))
        } header: {
            Text("Security")
        } footer: {
            Text("Protect your encrypted chats with a passkey or recovery code, and review the devices that can read them. To remove this device from encrypted chat, sign out below.")
        }
    }

    // MARK: - Sign out, erase, delete

    private var accountActionsSection: some View {
        Section {
            Button("Sign Out", role: .destructive) {
                signOutPreflight.beginSignOut(using: appState)
            }
            .disabled(signOutPreflight.isBusy)
            .settingsControl(.init(rawValue: "account.signOut"))
            if signOutPreflight.isPreparing { ProgressView("Checking your devices…") }
            if signOutPreflight.isApproving { ProgressView("Approving…") }
            if signOutPreflight.isSigningOut { ProgressView("Signing out…") }

            Button("Erase Catbird Data", role: .destructive) {
                showAccountSheet(purpose: .eraseCatbirdData)
            }
            .disabled(signOutPreflight.isSigningOut || isDeactivatingAccount || appState.userDID.isEmpty)
            .settingsControl(.init(rawValue: "account.erase"))

            Button("Deactivate Account") {
                confirmingDeactivation = true
            }
            .disabled(signOutPreflight.isSigningOut || isDeactivatingAccount || appState.userDID.isEmpty)
            .accessibilityIdentifier("AccountSettings.Deactivate")
            .settingsControl(.init(rawValue: "account.deactivate"))
            if isDeactivatingAccount {
                ProgressView("Deactivating account…")
            }

            Button("Delete Account", role: .destructive) {
                showAccountSheet(purpose: .deletionOptions)
            }
            .disabled(signOutPreflight.isSigningOut || isDeactivatingAccount || appState.userDID.isEmpty)
            .accessibilityIdentifier("AccountDeletion.Delete")
            .settingsControl(.init(rawValue: "account.delete"))
        } footer: {
            Text("Erase Catbird Data removes what Catbird keeps for this account on Catbird’s servers and this device, including Circle keys. Deactivate Account temporarily hides your profile and posts until you sign back in. Delete Account permanently deletes your Bluesky account.")
        }
    }

    // MARK: - Sign out

    /// What signing out does to encrypted chat on this account, from this device's approval.
    nonisolated static func signOutMessage(for approval: DeviceApprovalState?) -> String {
        SignOutPreflightCoordinator.signOutMessage(for: approval)
    }

    // MARK: - App unlock and drafts

    private func changeAppLock(_ enabled: Bool) {
        guard !changingAppLock else { return }
        changingAppLock = true
        Task { @MainActor in
            // Turning App Lock on or off asks for Face ID, Touch ID or the device passcode;
            // a cancelled or failed check leaves the setting as it was.
            let appLock = AppStateManager.shared.appLock
            let changed = await appLock.setEnabled(enabled)
            changingAppLock = false
            if !changed, appLock.lastFailure == .notConfigured {
                alert = AccountAlert(
                    title: "App Unlock",
                    message: "Set a passcode for this device first. App unlock uses it to confirm it’s you."
                )
            } else if !changed, appLock.lastFailure != .cancelled {
                alert = AccountAlert(
                    title: "App Unlock",
                    message: "App unlock couldn’t be updated because your identity wasn’t confirmed. Try again."
                )
            }
        }
    }

    private func changeDraftSync(_ enabled: Bool) {
        guard !changingDraftSync, enabled != draftSyncOn else { return }
        if enabled {
            changingDraftSync = true
            draftSyncOn = true
            Task { @MainActor in
                // Turning sync on also pushes your current drafts so other devices see them.
                await appState.composerDraftManager.enableDraftSync()
                draftSyncOn = ExperimentalSettings.shared.draftSyncEnabled
                changingDraftSync = false
            }
        } else {
            ExperimentalSettings.shared.draftSyncEnabled = false
            draftSyncOn = false
        }
    }

    // MARK: - Hosting provider, erase, delete

    private func showProviderPage(_ action: AccountManagementPageResolver.Action = .general) {
        showAccountSheet(purpose: .manageAccount, managementAction: action)
    }

    private func showAccountSheet(
        purpose: AccountDeletionTarget.Purpose,
        managementAction: AccountManagementPageResolver.Action = .general
    ) {
        let did = appState.userDID
        guard !did.isEmpty else { return }
        let revision = AppStateManager.shared.settingsAccountContextRevision
        let handle = profile.flatMap { $0.did.description == did ? $0.handle.description : nil }
            ?? appStateManager.authentication.getCachedProfileData(for: did)?.handle
        accountDeletionTarget = AccountDeletionTarget(
            did: did,
            handle: handle,
            accountRevision: revision,
            purpose: purpose,
            managementAction: managementAction
        )
    }

    @MainActor
    private func deactivateAccount() {
        guard !isDeactivatingAccount,
              mountedAccountDID == appState.userDID,
              mountedAccountDID.map({ SettingsAccountBoundary.isCurrent($0, revision: mountedAccountRevision) }) == true,
              !appState.userDID.isEmpty else { return }

        let targetDID = appState.userDID
        let targetRevision = AppStateManager.shared.settingsAccountContextRevision
        let originatingAppState = appState
        isDeactivatingAccount = true

        Task { @MainActor in
            defer { isDeactivatingAccount = false }
            do {
                try await ensurePermission(.accountStatusManage)
                guard !Task.isCancelled,
                      originatingAppState.userDID == targetDID,
                      SettingsAccountBoundary.isCurrent(targetDID, revision: targetRevision),
                      let client = originatingAppState.atProtoClient else {
                    return
                }
                try await AccountDeletionCoordinator.deactivateHostedAccount(
                    forDID: targetDID,
                    accountRevision: targetRevision,
                    client: client,
                    appState: originatingAppState
                )
                guard SettingsAccountBoundary.isCurrent(targetDID, revision: targetRevision) else { return }
                await appStateManager.logout(isManual: true)
                dismiss()
            } catch is CancellationError {
                return
            } catch GatewayPermissionError.cancelled, GatewayPermissionError.stateChanged {
                return
            } catch {
                guard SettingsAccountBoundary.isCurrent(targetDID, revision: targetRevision) else { return }
                handleAPIError(error, operation: "deactivate your account")
            }
        }
    }

    // MARK: - Progressive permission and errors

    @MainActor
    private func ensurePermission(_ permission: GatewayPermission) async throws {
        let expectedDID = appState.userDID
        let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
        try await appStateManager.authentication.ensureGatewayPermission(permission) { authURL in
            try await webAuthenticationSession.authenticateCatbird(
                using: authURL,
                callbackRoute: .permissionCallback,
                preferredBrowserSession: .shared
            )
        }
        guard appState.userDID == expectedDID, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else {
            throw GatewayPermissionError.stateChanged
        }
    }

    @MainActor
    private func handleAPIError(_ error: Error, operation: String) {
        if error is CancellationError { return }
        if let gatewayError = error as? GatewayPermissionError, gatewayError == .cancelled { return }
        guard let errorMessage = UserFacingError.message(for: error, action: operation) else { return }
        logger.error("Account settings couldn’t \(operation, privacy: .public): \(error.localizedDescription)")
        alert = AccountAlert(title: "Something Went Wrong", message: errorMessage)
        isLoading = false
    }

    // MARK: - Circles setup

    @MainActor
    private func cancelCircleSetup() {
        circleSetupTask?.cancel()
        circleSetupTask = nil
        circleSetupID = nil
        circleSetupError = nil
    }

    @MainActor
    private func configureCircles(requestPermission: Bool) {
        guard appStateManager.lifecycle.appState === appState else { return }
        cancelCircleSetup()
        let operationID = UUID()
        let targetState = appState
        let targetClient = appState.atProtoClient
        let targetDID = appState.userDID
        circleSetupID = operationID
        circleSetupTask = Task { @MainActor in
            defer {
                if circleSetupID == operationID {
                    circleSetupID = nil
                    circleSetupTask = nil
                }
            }
            do {
                guard !Task.isCancelled, circleSetupID == operationID,
                      appState === targetState, targetState.atProtoClient === targetClient,
                      appStateManager.lifecycle.appState === targetState else { return }
                if requestPermission {
                    try await ensurePermission(.circleSpaces)
                }
                guard !Task.isCancelled, circleSetupID == operationID,
                      appState === targetState, targetState.atProtoClient === targetClient,
                      targetState.userDID == targetDID,
                      appStateManager.lifecycle.appState === targetState else { return }
                await targetState.probeCircleCapabilities()
                guard !Task.isCancelled, circleSetupID == operationID,
                      appState === targetState, targetState.atProtoClient === targetClient,
                      targetState.userDID == targetDID,
                      appStateManager.lifecycle.appState === targetState else { return }
                if appState.circleCapability == .unknown {
                    circleSetupError = String(localized: "Couldn’t confirm Circles. Check your connection and account permissions, then try again.", comment: "Error when probing Circles capability fails.")
                }
            } catch is CancellationError {
                // Cancelling consent leaves Circles unchanged.
            } catch GatewayPermissionError.cancelled {
                // Cancelling consent leaves Circles unchanged.
            } catch GatewayPermissionError.stateChanged {
                // Discard results from a superseded authentication session.
            } catch {
                guard !Task.isCancelled, circleSetupID == operationID,
                      appState === targetState, targetState.atProtoClient === targetClient,
                      targetState.userDID == targetDID,
                      appStateManager.lifecycle.appState === targetState else { return }
                circleSetupError = String(localized: "Couldn’t enable Circles. Please try again.", comment: "Error when enabling Circles fails.")
                logger.debug("Circles permission request failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Data export

    @MainActor
    private func exportRepositoryData() {
        guard mountedAccountDID == appState.userDID,
              mountedAccountDID.map({ SettingsAccountBoundary.isCurrent($0, revision: mountedAccountRevision) }) == true,
              let client = appState.atProtoClient else { return }
        let userDID = appState.userDID
        let operationRevision = AppStateManager.shared.settingsAccountContextRevision
        let handle = profile?.handle.description ?? userDID
        let sanitizedHandle = handle.replacingOccurrences(of: "/", with: "-")
        exportFilename = "\(sanitizedHandle)-repository.car"
        isExportingData = true

        exportTask?.cancel()
        exportTask = Task { @MainActor in
            defer { isExportingData = false }
            do {
                let originatingAppState = appState
                try await originatingAppState.performSettingsAccountOperation {
                    try Task.checkCancellation()
                    let (code, output) = try await client.com.atproto.sync.getRepo(
                        input: .init(did: try DID(didString: userDID))
                    )
                    guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
                    if code == 200, let output = output, !output.data.isEmpty {
                        self.exportDocument = CARFileDocument(data: output.data)
                        self.isShowingFileExporter = true
                    } else {
                        logger.error("Repository export returned status \(code)")
                        alert = AccountAlert(title: "Couldn’t Download Your Data", message: "Couldn’t get your data from Bluesky. Try again.")
                    }
                }
            } catch {
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
                handleAPIError(error, operation: "download your data")
            }
        }
    }

    // MARK: - Data loading

    @MainActor
    private func loadAccountDetails() async {
        isLoading = true
        if !hasLoadedOnce {
            hasConfirmedAccountType = false
        }

        defer {
            if !Task.isCancelled {
                isLoading = false
                hasLoadedOnce = true
            }
        }

        guard mountedAccountDID == appState.userDID,
              mountedAccountDID.map({ SettingsAccountBoundary.isCurrent($0, revision: mountedAccountRevision) }) == true,
              let client = appState.atProtoClient else {
            if !Task.isCancelled {
                handleAPIError(AuthError.clientNotInitialized, operation: "load your account details")
            }
            return
        }

        let userDID = appState.userDID
        let operationRevision = AppStateManager.shared.settingsAccountContextRevision

        // Profile and public repository reads do not require account-management escalation.
        do {
            let originatingAppState = appState
            try await originatingAppState.performSettingsAccountOperation {
                try Task.checkCancellation()
                let (profileCode, profileData) = try await client.app.bsky.actor.getProfile(
                    input: .init(actor: ATIdentifier(string: userDID))
                )
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }

                if profileCode == 200, let profile = profileData {
                    self.profile = profile
                }

                let (recCode, recData) = try await client.com.atproto.repo.getRecord(
                    input: .init(
                        repo: try ATIdentifier(string: userDID),
                        collection: AppBskyActorProfile.typeNSID,
                        rkey: RecordKey.selfKey
                    )
                )
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
                if recCode == 200, let record = recData,
                   let profile = record.value.decoded(AppBskyActorProfile.self) {
                    switch profile.labels {
                    case .comAtprotoLabelDefsSelfLabels(let selfLabels):
                        self.isBotAccount = selfLabels.values.contains { $0.val == "bot" }
                        hasConfirmedAccountType = true
                    case nil:
                        self.isBotAccount = false
                        hasConfirmedAccountType = true
                    case .unexpected:
                        hasConfirmedAccountType = false
                    }
                }
            }
        } catch ComAtprotoRepoGetRecord.Error.recordNotFound {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
            isBotAccount = false
            hasConfirmedAccountType = true
        } catch {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
            logger.warning("Failed to load profile details: \(error.localizedDescription)")
        }
    }
}
