import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI
import UniformTypeIdentifiers

private struct CARFileDocument: FileDocument {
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
    @State private var confirmingSignOut = false
    @State private var signOutDID: String?
    @State private var signOutRevision: UInt64 = 0
    @State private var showingPendingSignOut = false
    @State private var pendingSignOutDID: String?
    @State private var signingOut = false
    @State private var preparingSignOut = false
    @State private var accountDeletionTarget: AccountDeletionTarget?
    @State private var signOutApproval: DeviceApprovalState?
    @State private var approvingBeforeSignOut = false
    @State private var showingDevicesBeforeSignOut = false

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
            signOutApproval = await appState.loadDeviceApprovalState()
            await loadAccountDetails()
        }
        .confirmationDialog("Sign Out of This Account?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            if let approval = signOutApproval, approval.signOutStrandsWaitingDevices,
               case .approved(let waiting, _) = approval {
                if waiting.count == 1, let device = waiting.first {
                    Button("Approve \(device.displayName), Then Sign Out") { approveThenSignOut(device) }
                } else {
                    Button("Review Waiting Devices") { showingDevicesBeforeSignOut = true }
                }
                Button("Sign Out Without Approving", role: .destructive) { confirmSignOut() }
            } else {
                Button("Sign Out", role: .destructive) { confirmSignOut() }
            }
            Button("Stay", role: .cancel) { }
        } message: {
            Text(Self.signOutMessage(for: signOutApproval))
        }
        .sheet(isPresented: $showingDevicesBeforeSignOut, onDismiss: {
            Task { @MainActor in signOutApproval = await appState.loadDeviceApprovalState() }
        }) {
            NavigationStack { DeviceManagementView() }
                .environment(appState)
        }
        .confirmationDialog("Unsaved Settings", isPresented: $showingPendingSignOut, titleVisibility: .visible) {
            Button("Save & Sign Out") { resolveSignOut(save: true) }
            Button("Discard & Sign Out", role: .destructive) { resolveSignOut(save: false) }
            Button("Stay", role: .cancel) { pendingSignOutDID = nil }
        } message: { Text("Save or discard this account’s pending changes before signing out.") }
        .alert(
            alert?.title ?? "",
            isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } }),
            presenting: alert
        ) { _ in
            Button("OK", role: .cancel) { }
        } message: { item in
            Text(item.message)
        }
        .interactiveDismissDisabled(signingOut || changingAppLock || isExportingData)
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
            if AppStateManager.shared.authentication.biometricType != .none {
                Toggle("Require App Unlock", isOn: Binding(
                    get: { AppStateManager.shared.authentication.biometricAuthEnabled },
                    set: { requested in changeAppLock(requested) }
                ))
                .disabled(changingAppLock)
                .settingsControl(.init(rawValue: "account.appLock"))
                if changingAppLock { ProgressView("Updating app unlock…") }
            }
            if #available(iOS 18.0, macOS 13.0, *) {
                let localDeviceId = appState.resolvedMLSDeviceID()
                HStack(spacing: Space.xs) {
                    Text(AppState.localMLSDeviceDisplayName(shortDeviceId: localDeviceId))
                        .appFont(AppTextRole.subheadline.weight(.medium))
                    CatbirdBadge("This Device", tone: .accent)
                    if signOutApproval?.isPending == true {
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
            }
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
                beginSignOut()
            }
            .disabled(signingOut || approvingBeforeSignOut || preparingSignOut)
            .settingsControl(.init(rawValue: "account.signOut"))
            if preparingSignOut { ProgressView("Checking your devices…") }
            if approvingBeforeSignOut { ProgressView("Approving…") }
            if signingOut { ProgressView("Signing out…") }

            Button("Erase Catbird Data", role: .destructive) {
                showAccountSheet(purpose: .deletionOptions)
            }
            .disabled(signingOut || appState.userDID.isEmpty)
            .settingsControl(.init(rawValue: "account.erase"))

            Button("Delete Account", role: .destructive) {
                showAccountSheet(purpose: .deletionOptions)
            }
            .disabled(signingOut || appState.userDID.isEmpty)
            .accessibilityIdentifier("AccountDeletion.Delete")
            .settingsControl(.init(rawValue: "account.delete"))
        } footer: {
            Text("Erase Catbird Data removes what Catbird keeps for this account on Catbird’s servers and this device, including Circle keys. Your Bluesky account and posts stay. Delete Account permanently deletes your Bluesky account.")
        }
    }

    // MARK: - Sign out

    /// What signing out does to encrypted chat on this account, from this device's approval.
    nonisolated static func signOutMessage(for approval: DeviceApprovalState?) -> String {
        guard let approval else {
            return "Signing out removes this device from encrypted chat. You can sign back in later."
        }
        switch approval {
        case .approved(let waiting, let otherApprovedCount) where otherApprovedCount == 0 && !waiting.isEmpty:
            let names = ListFormatter.localizedString(byJoining: waiting.map(\.displayName))
            let verb = waiting.count == 1 ? "is" : "are"
            return "\(names) \(verb) waiting for approval, and this is your only approved device. If you sign out first, you’ll need your backup passkey or recovery code to get back into encrypted chat."
        case .approved(_, let otherApprovedCount) where otherApprovedCount == 0:
            return "This is your only approved device. When you sign back in, you’ll restore your backup with your passkey or recovery code to use encrypted chat again."
        case .askApprover, .approversQuiet, .noApprover:
            return "This device isn’t approved for encrypted chat yet. Signing out cancels its approval, and signing back in starts it over."
        case .approved, .revoked:
            return "Signing out removes this device from encrypted chat. You can sign back in later."
        }
    }

    /// Refreshes the approval state first so the dialog never describes stale device status.
    private func beginSignOut() {
        guard !preparingSignOut else { return }
        let did = appState.userDID
        let revision = AppStateManager.shared.settingsAccountContextRevision
        preparingSignOut = true
        Task { @MainActor in
            defer { preparingSignOut = false }
            let refreshed = await appState.loadDeviceApprovalState()
            guard appState.userDID == did, SettingsAccountBoundary.isCurrent(did, revision: revision) else { return }
            signOutApproval = refreshed
            signOutDID = did
            signOutRevision = revision
            confirmingSignOut = true
        }
    }

    private func confirmSignOut() {
        guard let did = signOutDID, SettingsAccountBoundary.isCurrent(did, revision: signOutRevision) else { return }
        if let pending = appState.appSettings.pendingChangesSummary { pendingSignOutDID = pending.accountDID; showingPendingSignOut = true } else { signOut(expectedDID: did) }
    }

    private func approveThenSignOut(_ device: DeviceApprovalPeer) {
        guard !approvingBeforeSignOut else { return }
        approvingBeforeSignOut = true
        Task { @MainActor in
            defer { approvingBeforeSignOut = false }
            guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
                alert = AccountAlert(
                    title: "Couldn’t Sign Out",
                    message: "Encrypted chat isn’t ready on this device, so \(device.displayName) wasn’t approved. You’re still signed in."
                )
                return
            }
            do {
                try await coordinator.approveDevice(targetDeviceId: device.deviceId)
            } catch {
                alert = AccountAlert(
                    title: "Couldn’t Approve Device",
                    message: "Couldn’t approve \(device.displayName), so you’re still signed in. \(error.localizedDescription)"
                )
                return
            }
            confirmSignOut()
        }
    }

    private func resolveSignOut(save: Bool) {
        guard let did = pendingSignOutDID, SettingsAccountBoundary.isCurrent(did, revision: signOutRevision) else { return }
        let revision = signOutRevision
        pendingSignOutDID = nil
        Task { @MainActor in
            let result = await appState.appSettings.resolvePendingChanges(for: did, decision: save ? .save : .discard)
            if case .resolved = result, SettingsAccountBoundary.isCurrent(did, revision: revision) { signOut(expectedDID: did) } else {
                alert = AccountAlert(
                    title: "Couldn’t Sign Out",
                    message: "Your settings are still pending. Stay in this account and try again."
                )
            }
        }
    }

    private func signOut(expectedDID: String) {
        guard appState.userDID == expectedDID, SettingsAccountBoundary.isCurrent(expectedDID, revision: signOutRevision), !signingOut else { return }
        signingOut = true
        Task { @MainActor in
            await AppStateManager.shared.logout()
            signingOut = false
            dismiss()
        }
    }

    // MARK: - App unlock and drafts

    private func changeAppLock(_ enabled: Bool) {
        guard !changingAppLock else { return }
        changingAppLock = true
        Task { @MainActor in
            let auth = AppStateManager.shared.authentication
            await auth.setBiometricAuthEnabled(enabled)
            changingAppLock = false
            if auth.biometricAuthEnabled != enabled {
                alert = AccountAlert(
                    title: "App Unlock",
                    message: auth.lastBiometricError?.localizedDescription ?? "App unlock couldn’t be updated. Try again."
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

    private func showProviderPage() {
        showAccountSheet(purpose: .manageAccount)
    }

    private func showAccountSheet(purpose: AccountDeletionTarget.Purpose) {
        let did = appState.userDID
        guard !did.isEmpty else { return }
        let revision = AppStateManager.shared.settingsAccountContextRevision
        let handle = profile.flatMap { $0.did.description == did ? $0.handle.description : nil }
            ?? appStateManager.authentication.getCachedProfileData(for: did)?.handle
        accountDeletionTarget = AccountDeletionTarget(
            did: did,
            handle: handle,
            accountRevision: revision,
            purpose: purpose
        )
    }

    // MARK: - Progressive permission and errors

    @MainActor
    private func ensurePermission(_ permission: GatewayPermission) async throws {
        let expectedDID = appState.userDID
        let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
        try await appStateManager.authentication.ensureGatewayPermission(permission) { authURL in
            if #available(iOS 17.4, macOS 14.4, *) {
                return try await webAuthenticationSession.authenticate(
                    using: authURL,
                    callback: .https(host: "catbird.blue", path: "/oauth/permission-callback"),
                    preferredBrowserSession: .shared,
                    additionalHeaderFields: [:]
                )
            } else {
                return try await webAuthenticationSession.authenticate(
                    using: authURL,
                    callbackURLScheme: "catbird",
                    preferredBrowserSession: .shared
                )
            }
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
                        collection: try NSID(nsidString: "app.bsky.actor.profile"),
                        rkey: try RecordKey(keyString: "self")
                    )
                )
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
                if recCode == 200, let record = recData,
                   case let .knownType(profileRecord) = record.value,
                   let profile = profileRecord as? AppBskyActorProfile {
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
