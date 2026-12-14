import SwiftUI
import Petrel
import PetrelCatbird
import OSLog
import CatbirdMLSCore

struct DeviceManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var catbirdTheme
    @Environment(\.dismiss) private var dismiss
    var showsModalDoneButton: Bool = false
    @State private var viewModel = DeviceManagementViewModel()
    @State private var resetIdentityPrompt: ResetLocalChatIdentityPrompt?
    @State private var startFreshPrompt: StartFreshBackupPrompt?
    @State private var isShowingRestoreBackupSheet = false
    /// Presentation only. The report itself stays in `viewModel.revocationReceipt`, so a sheet
    /// that goes away for any reason cannot take the replacement recovery code with it.
    @State private var isShowingRevocationReport = false

    var body: some View {
        List {
            if !viewModel.witnessAnomalyDevices.isEmpty {
                Section {
                    CatbirdNotice(
                        tone: .danger,
                        title: "Firehose Witness Split-View Warning",
                        message: "The public firehose witness saw an active device on your account that your account server did not return. Review the flagged device below and remove any device you do not recognize immediately."
                    )
                    .accessibilityIdentifier("device-management-witness-anomaly-banner")
                }
            } else if !viewModel.unrecognizedOrUnverifiedDevices.isEmpty {
                Section {
                    CatbirdNotice(
                        tone: .danger,
                        title: "Unrecognized Device Detected",
                        message: "One or more devices listed on your account are unrecognized or unverified. Remove any device you do not recognize to re-secure your encrypted chats and backup."
                    )
                    .accessibilityIdentifier("device-management-unrecognized-devices-banner")
                }
            }
            if viewModel.currentDeviceIsPendingApproval && !(viewModel.identityMismatchDetected || appState.mlsDeviceIdentityMismatch) {
                Section {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Label {
                            Text("This Device Is Waiting for Approval")
                                .appFont(AppTextRole.headline)
                                .foregroundStyle(catbirdTheme.text(.primary))
                        } icon: {
                            Image(systemName: "lock.shield")
                                .foregroundStyle(catbirdTheme.semantic(.warning))
                        }

                        Text("Restore your backup with your passkey or recovery code, approve this device from another signed-in device, or start fresh if you no longer have your previous device or backup.")
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(catbirdTheme.text(.secondary))

                        if let startFreshFeedback = viewModel.startFreshFeedback {
                            CatbirdNotice(tone: .success, message: Text(startFreshFeedback))
                        }

                        HStack(spacing: Space.sm) {
                            Button("Restore Backup") {
                                isShowingRestoreBackupSheet = true
                            }
                            .buttonStyle(.catbird(.primary, size: .sm))
                            .disabled(viewModel.isStartingFresh)
                            .accessibilityIdentifier("device-management-restore-backup")

                            Button("Start Fresh") {
                                Task { @MainActor in
                                    let approvalState = await appState.loadDeviceApprovalState()
                                    startFreshPrompt = StartFreshBackupPrompt(
                                        isPendingDeviceApproval: true,
                                        approvalState: approvalState
                                    )
                                }
                            }
                            .buttonStyle(.catbird(.outline, size: .sm, isLoading: viewModel.isStartingFresh))
                            .disabled(viewModel.isStartingFresh)
                            .accessibilityIdentifier("device-management-start-fresh")
                        }
                    }
                    .padding(.vertical, Space.xs)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("device-management-pending-approval-banner")
                }
            }
            if viewModel.identityMismatchDetected || appState.mlsDeviceIdentityMismatch {
                Section {
                    CatbirdNotice(
                        tone: .error,
                        title: "Device Identity Needs Reset",
                        message: "This device’s local encryption key no longer matches your account. Reset local chat identity to reconnect and restore your backup.",
                        actionTitle: LocalizedStringKey(viewModel.isResettingIdentity ? "Resetting…" : "Reset Local Chat Identity")
                    ) {
                        guard !viewModel.isResettingIdentity else { return }
                        resetIdentityPrompt = ResetLocalChatIdentityPrompt(appState: appState)
                    }
                    .accessibilityIdentifier("device-management-identity-mismatch-banner")
                }
            }
            if viewModel.revocationReceipt != nil {
                Section {
                    CatbirdNotice(
                        tone: .warning,
                        title: "Review Your Revocation Report",
                        message: "A device was removed. The report, and any replacement recovery code, stays on this device until you confirm it.",
                        actionTitle: "Review Revocation Report"
                    ) {
                        isShowingRevocationReport = true
                    }
                    .accessibilityIdentifier("device-management-review-revocation-report")
                }
            }
            if viewModel.recoveryNeedsAttention && viewModel.revocationReceipt == nil {
                Section {
                    NavigationLink {
                        LabyrinthSettingsAndRestoreView(
                            coordinator: appState.mlsCoordinator,
                            currentDeviceId: appState.resolvedMLSDeviceID()
                        )
                        .id(appState.mlsCoordinator?.accountDidHash)
                    } label: {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Label(
                                !viewModel.hasCurrentRecoveryCode
                                    ? "Encrypted chat backup recovery was updated, but the one-time replacement details are no longer available on this device. Open Chat Backup & Recovery to generate a new recovery code. Recovery remains not ready until you save and confirm it."
                                    : "A replacement recovery code is stored securely on this device. Open Chat Backup & Recovery to save and confirm it before recovery can become ready.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(catbirdTheme.semantic(.warning))
                            Text("Open Chat Backup & Recovery")
                                .appFont(AppTextRole.footnote.weight(.semibold))
                                .foregroundStyle(catbirdTheme.accentText)
                        }
                        .padding(.vertical, Space.xs)
                    }
                    .accessibilityIdentifier("device-management-unavailable-recovery-material-warning")
                }
            }
            if viewModel.isLoading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            } else if let error = viewModel.error {
                Section {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("Error Loading Devices")
                            .appFont(AppTextRole.headline)
                            .foregroundStyle(catbirdTheme.semantic(.danger))
                        Text(
                            UserFacingError.message(
                                for: error,
                                action: String(localized: "load your devices", comment: "Action phrase when loading MLS devices fails")
                            ) ?? String(localized: "Couldn’t load your devices. Try again.", comment: "Fallback error when loading MLS devices fails")
                        )
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(catbirdTheme.text(.secondary))
                        Button("Try Again") {
                            Task {
                                await viewModel.loadDevices()
                            }
                        }
                    }
                }
            } else if viewModel.devices.isEmpty && !(viewModel.identityMismatchDetected || appState.mlsDeviceIdentityMismatch) {
                Section {
                    VStack(alignment: .center, spacing: Space.sm) {
                        Image(systemName: "iphone.slash")
                            .appFont(AppTextRole.largeTitle)
                            .foregroundStyle(catbirdTheme.text(.secondary))
                        Text("No Devices Found")
                            .appFont(AppTextRole.headline)
                        Text("Set up encrypted chat on this device to see the devices that can use it.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(catbirdTheme.text(.secondary))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(Space.lg)
                }
            } else if !viewModel.devices.isEmpty {
                Section {
                    ForEach(viewModel.devices, id: \.deviceId) { device in
                        DeviceRow(
                            device: device,
                            isCurrentDevice: device.isCurrentDevice(currentDeviceId: viewModel.currentDeviceId),
                            onApprove: device.activityState == .pendingApproval
                                && !device.isCurrentDevice(currentDeviceId: viewModel.currentDeviceId)
                                ? {
                                    Task {
                                        await viewModel.approveDevice(device)
                                    }
                                }
                                : nil,
                            onDelete: {
                                guard device.canRevoke(currentDeviceId: viewModel.currentDeviceId) else { return }
                                viewModel.deviceToDelete = device
                                viewModel.showDeleteConfirmation = true
                            }
                        )
                    }
                }
            }
        }
        .navigationTitle("Devices")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if showsModalDoneButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                let otherDevices = viewModel.devices.filter { $0.canRevoke(currentDeviceId: viewModel.currentDeviceId) }
                if !otherDevices.isEmpty {
                    Button(role: .destructive) {
                        viewModel.showClearAllConfirmation = true
                    } label: {
                        Text("Remove Other Devices")
                            .foregroundStyle(catbirdTheme.semantic(.danger))
                    }
                }
            }
        }
        .task {
            viewModel.initialize(appState: appState)
            await viewModel.loadDevices()
        }
        .onChange(of: appState.pendingMLSDeviceRevocationReceipt) { _, _ in
            Task { await viewModel.refreshRecoveryMaterial() }
        }
        .onChange(of: appState.pendingMLSRecoveryCodeReceipt) { _, _ in
            Task { await viewModel.refreshRecoveryMaterial() }
        }
        .onChange(of: appState.pendingMLSPasskeyRekeyReceipt) { _, _ in
            Task { await viewModel.refreshRecoveryMaterial() }
        }
        .onChange(of: appState.mlsCoordinator?.changeRevision) { _, _ in
            if case .labyrinthStatusChanged = appState.mlsCoordinator?.lastChangeEvent {
                Task { await viewModel.refreshRecoveryMaterial() }
            }
        }
        .onChange(of: appState.mlsCoordinator?.securityEventRevision) { _, _ in
            Task { await viewModel.loadDevices() }
        }
        .resetLocalChatIdentityConfirmation($resetIdentityPrompt) { discardingUnsavedRecoveryMaterial in
            await viewModel.resetLocalIdentity(
                appState: appState,
                discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
            )
        }
        .startFreshBackupConfirmation($startFreshPrompt) {
            await viewModel.startFreshBackup(appState: appState)
        }
        .sheet(isPresented: $isShowingRestoreBackupSheet, onDismiss: {
            Task { await viewModel.loadDevices() }
        }) {
            NavigationStack {
                LabyrinthSettingsAndRestoreView(
                    coordinator: appState.mlsCoordinator,
                    currentDeviceId: appState.resolvedMLSDeviceID(),
                    initialPresentation: .restore
                )
                .id(appState.mlsCoordinator?.accountDidHash)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            isShowingRestoreBackupSheet = false
                        }
                    }
                }
            }
            .environment(appState)
        }
        .alert("Remove Device", isPresented: $viewModel.showDeleteConfirmation, presenting: viewModel.deviceToDelete) { device in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                viewModel.bulkRemovedCount = 0
                Task {
                    await viewModel.deleteDevice(device)
                }
            }
        } message: { device in
            Text("Remove “\(device.deviceName)”? It will no longer be able to read your encrypted chats, and your chat backup will be re-secured.")
        }
        .alert("Remove All Other Devices", isPresented: $viewModel.showClearAllConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Others", role: .destructive) {
                Task {
                    await viewModel.clearAllOtherDevices()
                }
            }
        } message: {
            Text("Remove every other device from your encrypted chats? This device stays signed in.")
        }
        .alert(viewModel.failedAction.alertTitle, isPresented: Binding(get: { viewModel.deleteError != nil }, set: { if !$0 { viewModel.deleteError = nil } })) {
            Button("OK") {
                viewModel.deleteError = nil
            }
        } message: {
            if let error = viewModel.deleteError {
                Text(
                    UserFacingError.message(
                        for: error,
                        action: String(localized: "update your devices", comment: "Action phrase when removing or updating an MLS device fails")
                    ) ?? String(localized: "Couldn’t update your devices. Try again.", comment: "Fallback error when updating MLS devices fails")
                )
            }
        }
        .onChange(of: viewModel.revocationReceipt, initial: true) { _, receipt in
            isShowingRevocationReport = receipt != nil && !viewModel.isRemovingAllDevices
        }
        .onChange(of: viewModel.isRemovingAllDevices) { _, isRemoving in
            // One report for the whole batch, shown once every removal has finished.
            if !isRemoving {
                isShowingRevocationReport = viewModel.revocationReceipt != nil
            }
        }
        .sheet(isPresented: $isShowingRevocationReport) {
            if let receipt = viewModel.revocationReceipt {
                DeviceRevocationReceiptSheet(receipt: receipt, removedDeviceCount: viewModel.bulkRemovedCount) {
                    let coordinator: MLSClientCoordinator?
                    if receipt.changedRecoveryMaterial {
                        guard let opened = await appState.getOrOpenMLSCoordinator() else { return false }
                        coordinator = opened
                    } else {
                        coordinator = nil
                    }
                    guard await appState.acknowledgePendingMLSDeviceRevocationReceipt(
                        expected: receipt, nativeAcknowledger: {
                            guard let coordinator else { return }
                            _ = try await AppState.acknowledgeDeviceRevocationGeneration(
                                for: receipt,
                                acknowledge: { try await coordinator.acknowledgeRecoveryGeneration(expectedGeneration: $0) },
                                currentStatus: { try await coordinator.labyrinthStatus() }
                            )
                        }
                    ) else {
                        return false
                    }
                    viewModel.revocationReceipt = nil
                    viewModel.bulkRemovedCount = 0
                    await viewModel.refreshRecoveryMaterial()
                    return true
                }
            }
        }
    }
}

struct DeviceRevocationReceiptSheet: View {
    let receipt: AppState.PendingMLSDeviceRevocationReceipt
    /// More than one when the report closes a "Remove All Other Devices" run. The report details
    /// describe the last removal, which holds the current replacement recovery code.
    var removedDeviceCount = 0
    let acknowledge: @MainActor () async -> Bool

    @Environment(AppState.self) private var appState: AppState?
    @Environment(\.catbirdTheme) private var catbirdTheme
    @Environment(\.dismiss) private var dismiss
    @State private var confirmedLostDeviceRemoved = false
    @State private var acknowledgementError = false
    @State private var isAcknowledging = false

    private var headline: String {
        guard receipt.dsRevoked else {
            return String(localized: "The removal didn’t fully finish. Review every result and try again from the device list.")
        }
        let removed = removedDeviceCount > 1
            ? String(localized: "\(removedDeviceCount) devices were removed.")
            : String(localized: "The device was removed.")
        let next = receipt.replacementRecoveryCode == nil
            ? String(localized: "Review this report before leaving the screen.")
            : String(localized: "Save the replacement recovery code before leaving this screen.")
        return "\(removed) \(next)"
    }

    private var requiresPasskeyRemovalConfirmation: Bool {
        receipt.dsRevoked && receipt.rekeyedPasskeyCount > 0
    }

    private var accountHandle: String {
        guard let handle = appState?.currentUserProfile?.handle.description, !handle.isEmpty else {
            return ""
        }
        return handle.hasPrefix("@") ? handle : "@\(handle)"
    }

    private var accountDid: String {
        appState?.userDID ?? ""
    }

    private var acknowledgementErrorText: String? {
        guard acknowledgementError else { return nil }
        return String(
            localized: "Catbird couldn’t save your acknowledgement. The securely stored report remains available; try again."
        )
    }

    @MainActor
    private func performAcknowledgement() async {
        guard !isAcknowledging else { return }
        acknowledgementError = false
        isAcknowledging = true
        defer { isAcknowledging = false }
        if await acknowledge() {
            dismiss()
        } else {
            acknowledgementError = true
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(
                        headline,
                        systemImage: receipt.dsRevoked
                            ? "checkmark.shield.fill"
                            : "exclamationmark.shield.fill"
                    )
                    .foregroundStyle(receipt.dsRevoked ? catbirdTheme.semantic(.success) : catbirdTheme.semantic(.warning))
                    if removedDeviceCount > 1 {
                        LabeledContent("Devices Removed", value: "\(removedDeviceCount)")
                    }
                    LabeledContent(removedDeviceCount > 1 ? "Last Removed Device" : "Removed Device") {
                        Text(receipt.targetDeviceId)
                            .appFont(AppTextRole.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    LabeledContent("Removed From Chat Server", value: receipt.dsRevoked ? "Yes" : "No")
                    LabeledContent("Chats Updated", value: "\(receipt.groupsUpdated)")
                    LabeledContent("Backup Security Updated", value: receipt.labyrinthRotated ? "Yes" : "No")
                    LabeledContent("Device Listing Removed", value: receipt.pdsRecordDeleted ? "Yes" : "No")
                    LabeledContent("Passkeys Re-secured", value: "\(receipt.rekeyedPasskeyCount)")
                } header: {
                    Text("Removal Report")
                }

                if let code = receipt.replacementRecoveryCode {
                    Section {
                        RecoveryCodeAcknowledgementView(
                            code: code,
                            receiptIdentity: "\(receipt.targetDeviceId):\(receipt.recoveryGeneration ?? 0):\(code)",
                            accountHandle: accountHandle,
                            accountDid: accountDid,
                            presentationStyle: .inline,
                            warningTitle: String(localized: "Save this replacement recovery code"),
                            warningMessage: String(
                                localized: "Your previous recovery code no longer works. Store this replacement in your password manager or printed copy."
                            ),
                            errorMessage: acknowledgementErrorText,
                            requiresDeviceSafetyConfirmation: requiresPasskeyRemovalConfirmation,
                            deviceSafetyToggleTitle: String(
                                localized: "I removed or secured the removed device in my Apple or Google account"
                            ),
                            deviceSafetyToggleFooter: String(
                                localized: "Catbird cancelled the removed device’s access to your chat backup. Before adding a replacement passkey, remove or secure that device in its Apple or Google account so a synced passkey cannot return to an unsafe device."
                            ),
                            deviceSafetyToggleAccessibilityIdentifier: "device-revocation-confirm-account-device-removed",
                            isDeviceSafetyConfirmed: $confirmedLostDeviceRemoved,
                            isWorking: isAcknowledging,
                            acknowledgeButtonTitle: String(localized: "I Saved This Code"),
                            codeGridAccessibilityIdentifier: "device-revocation-replacement-recovery-code",
                            acknowledgeAccessibilityIdentifier: "device-revocation-acknowledge-report",
                            onAcknowledge: {
                                await performAcknowledgement()
                            }
                        )
                        .padding(.vertical, Space.xs)
                    } header: {
                        Text("Replacement Recovery Code")
                    }
                } else {
                    if requiresPasskeyRemovalConfirmation {
                        Section {
                            Toggle(
                                "I removed or secured the removed device in my Apple or Google account",
                                isOn: $confirmedLostDeviceRemoved
                            )
                            .accessibilityIdentifier("device-revocation-confirm-account-device-removed")
                        } header: {
                            Text("Before Adding Another Passkey")
                        } footer: {
                            Text("Catbird cancelled the removed device’s access to your chat backup. Before adding a replacement passkey, remove or secure that device in its Apple or Google account so a synced passkey cannot return to an unsafe device.")
                        }
                    }

                    if let acknowledgementErrorText {
                        Section {
                            Label(
                                acknowledgementErrorText,
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(catbirdTheme.semantic(.danger))
                        }
                    }

                    Section {
                        Button("Acknowledge Report") {
                            Task { @MainActor in
                                await performAcknowledgement()
                            }
                        }
                        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: isAcknowledging))
                        .disabled(
                            isAcknowledging
                                || (requiresPasskeyRemovalConfirmation && !confirmedLostDeviceRemoved)
                        )
                        .accessibilityIdentifier("device-revocation-acknowledge-report")
                    }
                }
            }
            .navigationTitle("Device Revocation Report")
            .modifier(BackupInlineTitleModifier())
        }
        .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
        .interactiveDismissDisabled()
    }
}

enum MLSDeviceActivityState: String, Equatable, Sendable {
    case active
    case dormant
    case pendingApproval = "pending_approval"
    case revoked
    /// A device listed only by its record on the account's PDS, with no chat server entry.
    /// Treated as an explicit warning state until reviewed or removed.
    case leftoverRecord = "pds_only"
    /// A device observed on the public firehose witness that the PDS omitted (split-view anomaly).
    case witnessOnly = "witness_only"
    /// Listed from the PDS while the chat server couldn't be asked, so its status is unknown.
    case unconfirmed = "ds_unavailable"

    /// Matches the 48-hour dormant threshold for multi-device ack-driven pruning.
    static let dormancyThresholdSeconds: TimeInterval = 48 * 3600

    var badgeTitle: String {
        switch self {
        case .active: String(localized: "Active", comment: "Device status badge.")
        case .dormant: String(localized: "Inactive 2+ days", comment: "Device status badge for a device not seen for two or more days.")
        case .pendingApproval: String(localized: "Pending Approval", comment: "Device status badge.")
        case .revoked: String(localized: "Removed", comment: "Device status badge.")
        case .leftoverRecord: String(localized: "Unverified PDS Record", comment: "Warning badge for a device that exists only on the account's PDS without a matching chat server entry.")
        case .witnessOnly: String(localized: "Witness Anomaly", comment: "Danger badge for a device observed on the firehose witness but hidden by the account's PDS.")
        case .unconfirmed: String(localized: "Not Checked", comment: "Device status badge when the chat server couldn't be reached to check the device.")
        }
    }

    var badgeTone: CatbirdBadgeTone {
        switch self {
        case .active: .success
        case .dormant, .pendingApproval, .unconfirmed, .leftoverRecord: .warning
        case .witnessOnly: .danger
        case .revoked: .neutral
        }
    }

    /// True when the chat server reported this device, so its last-seen time means something.
    var hasServerActivity: Bool {
        switch self {
        case .leftoverRecord, .witnessOnly, .unconfirmed: false
        case .active, .dormant, .pendingApproval, .revoked: true
        }
    }

    /// Caption shown in place of a last-seen time when the chat server has no activity for it.
    var unknownActivityCaption: String? {
        switch self {
        case .leftoverRecord:
            String(localized: "Listed on your account server without a matching chat server entry. Remove it if you don’t recognize it.", comment: "Warning caption for a PDS-only device record.")
        case .witnessOnly:
            String(localized: "Observed on the public firehose witness, but hidden by your account server. Remove immediately if unrecognized.", comment: "Danger caption for a firehose witness split-view anomaly.")
        case .unconfirmed:
            String(localized: "Couldn’t reach the chat server to check this device.", comment: "Caption for a device whose status couldn't be checked.")
        case .active, .dormant, .pendingApproval, .revoked:
            nil
        }
    }
}

private struct ForwardCompatibleDeviceMetadata: Decodable {
    let deviceId: String?
    let deviceName: String?
    let status: String?
    let updatedAt: String?
    let lastActiveAt: String?
    let dormantAt: String?
    let availablePackageCount: Int?
}

struct DeviceRowModel: Identifiable, Equatable, Sendable {
    let deviceId: String
    let deviceName: String
    let deviceUUID: String?
    let lastSeenAt: Date
    let keyPackageCount: Int
    let activityState: MLSDeviceActivityState
    let unrecognized: Bool

    var id: String { deviceId }

    /// Parses `#canonicalDatetime` (`YYYY-MM-DDTHH:MM:SS.sssZ`) as well as standard ISO-8601 strings.
    static func parseISO8601(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: trimmed) {
            return parsed
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let parsed = plain.date(from: trimmed) {
            return parsed
        }
        return ATProtocolDate(iso8601String: trimmed)?.date
    }

    init(
        deviceId: String,
        deviceName: String? = nil,
        deviceUUID: String? = nil,
        lastSeenAt: Date = Date(),
        keyPackageCount: Int = 0,
        activityState: MLSDeviceActivityState? = nil,
        unrecognized: Bool = false,
        currentDeviceId: String? = nil,
        now: Date = Date()
    ) {
        let normalizedId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCurrent = Self.matchesDeviceID(normalizedId, currentDeviceId)
        self.deviceId = normalizedId
        let trimmedName = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedName.isEmpty {
            self.deviceName = String(trimmedName.prefix(128))
        } else if isCurrent {
            self.deviceName = AppState.localMLSDeviceDisplayName(shortDeviceId: normalizedId)
        } else {
            self.deviceName = "Device \(normalizedId.prefix(8))"
        }
        self.deviceUUID = deviceUUID
        self.lastSeenAt = lastSeenAt
        self.keyPackageCount = keyPackageCount
        self.unrecognized = isCurrent ? false : unrecognized
        if let activityState {
            self.activityState = activityState
        } else if isCurrent {
            self.activityState = .active
        } else if now.timeIntervalSince(lastSeenAt) >= MLSDeviceActivityState.dormancyThresholdSeconds {
            self.activityState = .dormant
        } else {
            self.activityState = .active
        }
    }

    init?(
        wireDeviceJSON: Data,
        fallbackDevice: BlueCatbirdChatDefs.DeviceView? = nil,
        currentDeviceId: String? = nil,
        now: Date = Date()
    ) {
        let extra = try? JSONDecoder().decode(ForwardCompatibleDeviceMetadata.self, from: wireDeviceJSON)
        guard let rawId = fallbackDevice?.deviceId ?? extra?.deviceId,
              !rawId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        let isCurrent = Self.matchesDeviceID(rawId, currentDeviceId)
        let parsedLastActive = Self.parseISO8601(extra?.lastActiveAt)
        let fallbackUpdated = fallbackDevice?.updatedAt.date
            ?? Self.parseISO8601(extra?.updatedAt)
            ?? now
        let effectiveLastSeen = parsedLastActive ?? fallbackUpdated
        let parsedDormantAt = Self.parseISO8601(extra?.dormantAt)

        let resolvedState: MLSDeviceActivityState
        if fallbackDevice?.status == .value_revoked || extra?.status == "revoked" {
            resolvedState = .revoked
        } else if extra?.status == "pending_approval" {
            resolvedState = .pendingApproval
        } else if isCurrent {
            resolvedState = .active
        } else if parsedDormantAt != nil
            || now.timeIntervalSince(effectiveLastSeen) >= MLSDeviceActivityState.dormancyThresholdSeconds
        {
            resolvedState = .dormant
        } else {
            resolvedState = .active
        }

        self.init(
            deviceId: rawId,
            deviceName: extra?.deviceName,
            deviceUUID: nil,
            lastSeenAt: effectiveLastSeen,
            keyPackageCount: fallbackDevice?.availablePackageCount ?? extra?.availablePackageCount ?? 0,
            activityState: resolvedState,
            currentDeviceId: currentDeviceId,
            now: now
        )
    }

    init(
        _ ownDevice: BlueCatbirdChatDefs.OwnDeviceView,
        currentDeviceId: String? = nil,
        now: Date = Date()
    ) {
        let encoded = (try? JSONEncoder().encode(ownDevice.device)) ?? Data("{}".utf8)
        if let decoded = DeviceRowModel(
            wireDeviceJSON: encoded,
            fallbackDevice: ownDevice.device,
            currentDeviceId: currentDeviceId,
            now: now
        ) {
            self = decoded
        } else {
            self.init(
                deviceId: ownDevice.device.deviceId,
                deviceName: nil,
                deviceUUID: nil,
                lastSeenAt: ownDevice.device.updatedAt.date,
                keyPackageCount: ownDevice.device.availablePackageCount,
                activityState: ownDevice.device.status == .value_revoked ? .revoked : nil,
                currentDeviceId: currentDeviceId,
                now: now
            )
        }
    }

    init(
        _ registered: RegisteredDeviceInfo,
        keyPackageCount: Int = 0,
        currentDeviceId: String? = nil,
        now: Date = Date()
    ) {
        let isCurrent = registered.isCurrentDevice || Self.matchesDeviceID(registered.deviceId, currentDeviceId)
        let parsedLastActive = Self.parseISO8601(registered.lastActiveAt)
        let parsedCreated = Self.parseISO8601(registered.createdAt) ?? now
        let parsedDormantAt = Self.parseISO8601(registered.dormantAt)
        let serverListed = registered.status != MLSDeviceActivityState.leftoverRecord.rawValue
            && registered.status != MLSDeviceActivityState.witnessOnly.rawValue
            && registered.status != MLSDeviceActivityState.unconfirmed.rawValue
        // A row the chat server didn't report has no activity time. Sort it last instead of
        // showing it as "Last seen just now".
        let effectiveLastSeen = serverListed || isCurrent
            ? (parsedLastActive ?? parsedCreated)
            : Date.distantPast

        let resolvedState: MLSDeviceActivityState
        switch registered.status {
        case _ where isCurrent && !serverListed:
            resolvedState = .active
        case "pds_only":
            resolvedState = .leftoverRecord
        case "witness_only":
            resolvedState = .witnessOnly
        case "ds_unavailable":
            resolvedState = .unconfirmed
        case "revoked":
            resolvedState = .revoked
        case "pending_approval":
            resolvedState = .pendingApproval
        case "dormant":
            resolvedState = isCurrent ? .active : .dormant
        default:
            if isCurrent {
                resolvedState = .active
            } else if parsedDormantAt != nil
                || now.timeIntervalSince(effectiveLastSeen) >= MLSDeviceActivityState.dormancyThresholdSeconds
            {
                resolvedState = .dormant
            } else {
                resolvedState = .active
            }
        }

        self.init(
            deviceId: registered.deviceId,
            deviceName: registered.deviceName,
            deviceUUID: nil,
            lastSeenAt: effectiveLastSeen,
            keyPackageCount: keyPackageCount,
            activityState: resolvedState,
            unrecognized: registered.unrecognized,
            currentDeviceId: isCurrent ? registered.deviceId : currentDeviceId,
            now: now
        )
    }

    static func matchesDeviceID(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = lhs?.trimmingCharacters(in: .whitespacesAndNewlines),
              let rhs = rhs?.trimmingCharacters(in: .whitespacesAndNewlines),
              !lhs.isEmpty,
              !rhs.isEmpty
        else {
            return false
        }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    func isCurrentDevice(currentDeviceId: String?) -> Bool {
        Self.matchesDeviceID(deviceId, currentDeviceId)
    }

    func canRevoke(currentDeviceId: String?) -> Bool {
        !isCurrentDevice(currentDeviceId: currentDeviceId) && activityState != .revoked
    }
}

struct DeviceRow: View {
    @Environment(\.catbirdTheme) private var catbirdTheme
    let device: DeviceRowModel
    let isCurrentDevice: Bool
    var onApprove: (() -> Void)? = nil
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack {
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(spacing: Space.sm) {
                        Text(device.deviceName)
                            .appFont(AppTextRole.headline)
                        if isCurrentDevice {
                            CatbirdBadge("This Device", tone: .accent)
                                .accessibilityIdentifier("device-this-device-badge")
                        }
                        CatbirdBadge(Text(device.activityState.badgeTitle), tone: device.activityState.badgeTone)
                            .accessibilityIdentifier("device-status-badge-\(device.activityState.rawValue)")
                        if device.unrecognized && !isCurrentDevice && device.activityState != .witnessOnly {
                            CatbirdBadge(
                                Text(String(localized: "Unrecognized", comment: "Danger badge for an unrecognized sibling device.")),
                                tone: .danger
                            )
                            .accessibilityIdentifier("device-unrecognized-badge")
                        }
                    }

                    Text(verbatim: device.activityState.unknownActivityCaption ?? formatDate(device.lastSeenAt))
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(catbirdTheme.text(.secondary))

                    if isCurrentDevice {
                        Text("To remove this device, sign out from Account.")
                            .appFont(AppTextRole.caption2)
                            .foregroundStyle(catbirdTheme.text(.secondary))
                    }
                }

                Spacer()

                HStack(spacing: Space.xs) {
                    if let onApprove {
                        Button("Approve") {
                            onApprove()
                        }
                        .buttonStyle(.catbird(.primary, size: .sm))
                        .accessibilityIdentifier("device-approve-\(device.deviceId)")
                    }

                    if !isCurrentDevice && device.activityState != .revoked {
                        if onApprove != nil {
                            Menu {
                                Button(role: .destructive) {
                                    onDelete()
                                } label: {
                                    Label("Remove Device", systemImage: "trash")
                                }
                                Button {
                                    copyDeviceID()
                                } label: {
                                    Label("Copy Device ID", systemImage: "doc.on.doc")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .foregroundStyle(catbirdTheme.text(.secondary))
                                    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(
                                Text(
                                    "More actions for \(device.deviceName)",
                                    comment: "Accessibility label for per-row device actions menu"
                                )
                            )
                            .accessibilityIdentifier("device-actions-\(device.deviceId)")
                        } else {
                            Button("Remove", role: .destructive) {
                                onDelete()
                            }
                            .buttonStyle(.catbird(.tonal, size: .sm))
                            .frame(minHeight: ControlHeight.minHitTarget)
                            .accessibilityLabel(
                                Text(
                                    "Remove \(device.deviceName)",
                                    comment: "Accessibility label for per-row device remove button"
                                )
                            )
                            .accessibilityIdentifier("device-remove-\(device.deviceId)")
                        }
                    }
                }
            }

        }
        .padding(.vertical, Space.xs)
        .swipeActions(edge: .trailing) {
            if let onApprove {
                Button {
                    onApprove()
                } label: {
                    Label("Approve", systemImage: "checkmark.shield")
                }
                .tint(catbirdTheme.semantic(.success))
            }
            if !isCurrentDevice && device.activityState != .revoked {
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            if let onApprove {
                Button {
                    onApprove()
                } label: {
                    Label("Approve Device", systemImage: "checkmark.shield")
                }
            }
            if !isCurrentDevice && device.activityState != .revoked {
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Remove Device", systemImage: "trash")
                }
            }

            Button {
                copyDeviceID()
            } label: {
                Label("Copy Device ID", systemImage: "doc.on.doc")
            }
        }
    }

    private func copyDeviceID() {
        #if os(iOS)
        UIPasteboard.general.string = device.deviceId
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(device.deviceId, forType: .string)
        #endif
    }

    private func formatDate(_ date: Date) -> String {
        let now = Date()
        let components = Calendar.current.dateComponents([.day, .hour, .minute], from: date, to: now)

        if let days = components.day, days > 0 {
            return String(localized: "Last seen \(days) days ago", comment: "Relative timestamp showing how many days ago a device was last active.")
        } else if let hours = components.hour, hours > 0 {
            return String(localized: "Last seen \(hours) hours ago", comment: "Relative timestamp showing how many hours ago a device was last active.")
        } else if let minutes = components.minute, minutes > 0 {
            return String(localized: "Last seen \(minutes) minutes ago", comment: "Relative timestamp showing how many minutes ago a device was last active.")
        } else {
            return String(localized: "Last seen just now", comment: "Relative timestamp showing a device was active moments ago.")
        }
    }
}

@Observable
final class DeviceManagementViewModel {
    private let logger = Logger(subsystem: "blue.catbird", category: "DeviceManagement")

    var devices: [DeviceRowModel] = []
    var isLoading = false
    private(set) var isResettingIdentity = false
    var error: Error?
    var deleteError: Error?
    /// Which action `deleteError` came from, so its alert is titled for it.
    var failedAction: DeviceAction = .revoke

    enum DeviceAction {
        case approve
        case revoke
        case startFresh
        /// The device WAS removed; only a follow-up step (saving the report) failed.
        case removedWithWarning

        var alertTitle: String {
            switch self {
            case .approve: "Couldn’t Approve Device"
            case .revoke: "Couldn’t Remove Device"
            case .startFresh: "Couldn’t Start Fresh"
            case .removedWithWarning: "Device Removed"
            }
        }
    }
    var showDeleteConfirmation = false
    var showClearAllConfirmation = false
    var deviceToDelete: DeviceRowModel?
    var revocationReceipt: AppState.PendingMLSDeviceRevocationReceipt?
    /// True while "Remove All Other Devices" runs. Each removal re-secures the backup and replaces
    /// the report, so the report sheet waits until the whole batch has finished.
    private(set) var isRemovingAllDevices = false
    /// How many devices the latest "Remove All Other Devices" run removed, shown on its report.
    /// Zero for a single removal.
    var bulkRemovedCount = 0
    var recoveryNeedsAttention = false
    var hasCurrentRecoveryCode = false
    var identityMismatchDetected = false
    var isStartingFresh = false
    var startFreshFeedback: String?
    var currentDeviceId: String?

    var currentDeviceIsPendingApproval: Bool {
        devices.contains {
            $0.isCurrentDevice(currentDeviceId: currentDeviceId) && $0.activityState == .pendingApproval
        }
    }

    var witnessAnomalyDevices: [DeviceRowModel] {
        devices.filter {
            !$0.isCurrentDevice(currentDeviceId: currentDeviceId) && $0.activityState == .witnessOnly
        }
    }

    var unrecognizedOrUnverifiedDevices: [DeviceRowModel] {
        devices.filter {
            !$0.isCurrentDevice(currentDeviceId: currentDeviceId)
                && $0.activityState != .revoked
                && ($0.unrecognized || $0.activityState == .leftoverRecord || $0.activityState == .witnessOnly)
        }
    }
    @ObservationIgnored private var latestRecoveryGeneration: UInt64 = 0
    @ObservationIgnored private var statusRefreshRevision: UInt64 = 0
    @ObservationIgnored private var accountDID: String?
    var customRevokerForTesting:
        (@MainActor (_ targetDeviceId: String) async throws -> AppState.PendingMLSDeviceRevocationReceipt?)?

    private var appState: AppState?

    @MainActor
    func initialize(appState: AppState) {
        if self.appState !== appState || accountDID != appState.userDID {
            statusRefreshRevision &+= 1
            clearRecoveryState()
        }
        self.appState = appState
        accountDID = appState.userDID
        currentDeviceId = appState.resolvedMLSDeviceID()
    }

    @MainActor
    func resetLocalIdentity(appState: AppState, discardingUnsavedRecoveryMaterial: Bool) async {
        guard !isResettingIdentity else { return }
        initialize(appState: appState)
        isResettingIdentity = true
        // Keep pre-reset status and device-list requests from reporting into the new identity.
        statusRefreshRevision &+= 1
        let revision = statusRefreshRevision
        let didReset = await appState.resetLocalChatIdentity(
            discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
        )
        isResettingIdentity = false
        guard isCurrentRefresh(appState: appState, revision: revision) else { return }
        if didReset {
            clearRecoveryState()
            identityMismatchDetected = false
            devices = []
        }
        initialize(appState: appState)
        await loadDevices()
    }

    @MainActor
    func startFreshBackup(appState: AppState) async {
        guard !isStartingFresh else { return }
        initialize(appState: appState)
        isStartingFresh = true
        startFreshFeedback = nil
        defer { isStartingFresh = false }

        guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
            failedAction = .startFresh
            deleteError = NSError(
                domain: "DeviceManagement",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: Self.coordinatorUnavailableMessage]
            )
            return
        }

        do {
            _ = try await coordinator.startFreshLabyrinthBackup()
            appState.clearPendingMLSRecoveryReceipts()
            startFreshFeedback = String(
                localized: "Started a fresh encrypted backup. Add a passkey or recovery code to protect it."
            )
            await loadDevices()
        } catch {
            let approvalState = await appState.loadDeviceApprovalState()
            let mapped = BackupHubViewModel.startFreshErrorMessage(for: error, approvalState: approvalState)
            failedAction = .startFresh
            deleteError = NSError(
                domain: "DeviceManagement",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: mapped]
            )
        }
    }

    @MainActor
    private func clearRecoveryState() {
        latestRecoveryGeneration = 0
        recoveryNeedsAttention = false
        hasCurrentRecoveryCode = false
        revocationReceipt = nil
        startFreshFeedback = nil
    }

    @MainActor
    private func isCurrentRefresh(appState: AppState, revision: UInt64) -> Bool {
        !isResettingIdentity && statusRefreshRevision == revision &&
            self.appState === appState && accountDID == appState.userDID
    }

    @MainActor
    func refreshRecoveryMaterial() async {
        let revision = statusRefreshRevision
        guard let appState, isCurrentRefresh(appState: appState, revision: revision) else { return }
        let coordinator = await appState.getOrOpenMLSCoordinator()
        guard isCurrentRefresh(appState: appState, revision: revision) else { return }
        let status = try? await coordinator?.labyrinthStatus()
        guard isCurrentRefresh(appState: appState, revision: revision) else { return }
        guard let status else {
            recoveryNeedsAttention = true
            hasCurrentRecoveryCode = false
            revocationReceipt = nil
            return
        }
        applyRecoveryStatus(status, appState: appState)
    }

    @MainActor
    private func applyRecoveryStatus(_ status: LabyrinthBackupStatus, appState: AppState) {
        guard status.recoveryGeneration >= latestRecoveryGeneration else { return }
        latestRecoveryGeneration = status.recoveryGeneration
        hasCurrentRecoveryCode = appState.pendingMLSRecoveryCodeReceipt?.isCurrent(for: status) == true
        let hasPasskeyRekeyReceipt = appState.pendingMLSPasskeyRekeyReceipt?.isCurrent(for: status) == true
        revocationReceipt = appState.pendingMLSDeviceRevocationReceipt.flatMap { $0.isCurrent(for: status) ? $0 : nil }
        recoveryNeedsAttention = status.recoveryNeedsAttention || hasCurrentRecoveryCode || hasPasskeyRekeyReceipt || revocationReceipt != nil
    }

    @MainActor
    func clearAllOtherDevices() async {
        guard let currentId = currentDeviceId else {
            logger.error("Cannot clear other devices: current device ID is unknown")
            return
        }

        isLoading = true
        isRemovingAllDevices = true
        bulkRemovedCount = 0
        defer {
            isLoading = false
            isRemovingAllDevices = false
        }
        let otherDevices = devices.filter { $0.canRevoke(currentDeviceId: currentId) }
        for device in otherDevices {
            await deleteDevice(device)
            if !devices.contains(where: { DeviceRowModel.matchesDeviceID($0.deviceId, device.deviceId) }) {
                bulkRemovedCount += 1
            }
            // Stop at the first problem so it gets one alert, not one per remaining device.
            if deleteError != nil { break }
        }
    }

    @MainActor
    func loadDevices() async {
        guard let appState, appState.client != nil else {
            logger.error("No authenticated client available")
            return
        }

        let revision = statusRefreshRevision
        guard isCurrentRefresh(appState: appState, revision: revision) else { return }
        isLoading = true
        error = nil
        defer {
            if isCurrentRefresh(appState: appState, revision: revision) {
                isLoading = false
            }
        }

        do {
            logger.info("Loading devices...")
            let actorDeviceId = appState.resolvedMLSDeviceID()
            guard actorDeviceId != AppState.unpersistedLockedDeviceID else {
                throw CatbirdMLS.MlsError.StorageError(
                    message: Self.coordinatorUnavailableMessage
                )
            }
            currentDeviceId = actorDeviceId
            let coordinator = await appState.getOrOpenMLSCoordinator()
            guard isCurrentRefresh(appState: appState, revision: revision) else { return }
            let backupStatus = try? await coordinator?.labyrinthStatus()
            guard isCurrentRefresh(appState: appState, revision: revision) else { return }
            if let backupStatus {
                applyRecoveryStatus(backupStatus, appState: appState)
            }

            var keyPackagesByDeviceID: [String: Int] = [:]
            var fallbackOwnDevices: [BlueCatbirdChatDefs.OwnDeviceView] = []
            if let mlsClient = await appState.getMLSAPIClient(),
               let output = try? await mlsClient.getOwnDevices(actorDeviceId: actorDeviceId)
            {
                fallbackOwnDevices = output.items
                for item in output.items {
                    keyPackagesByDeviceID[item.device.deviceId.lowercased()] = item.device.availablePackageCount
                }
            }
            // The device list's count for this device can lag or read 0; the chat library's
            // signed inventory read is authoritative for this device.
            if let signedCount = try? await coordinator?.availableKeyPackageCount() {
                keyPackagesByDeviceID[actorDeviceId.lowercased()] = Int(clamping: signedCount)
            }

            guard isCurrentRefresh(appState: appState, revision: revision) else { return }
            let loaded: [DeviceRowModel]
            if let coordinator {
                do {
                    let registered: [RegisteredDeviceInfo]
                    do {
                        registered = try await coordinator.listDevices()
                    } catch {
                        if AppState.isDeviceNotRegisteredError(error) {
                            let outcome = await appState.attemptUnregisteredMLSDeviceReenrollment(
                                using: coordinator,
                                force: true
                            )
                            guard isCurrentRefresh(appState: appState, revision: revision) else { return }
                            switch outcome {
                            case .reenrolled:
                                registered = try await coordinator.listDevices()
                            case .revoked:
                                identityMismatchDetected = false
                                devices = []
                                self.error = DeviceVerificationError(.revoked)
                                return
                            case .identityMismatch:
                                identityMismatchDetected = true
                                devices = []
                                self.error = nil
                                return
                            case .skipped, .failed:
                                throw error
                            }
                        } else {
                            throw error
                        }
                    }
                    guard isCurrentRefresh(appState: appState, revision: revision) else { return }
                    identityMismatchDetected = false
                    appState.mlsDeviceIdentityMismatch = false
                    if !registered.isEmpty {
                        loaded = registered.map { reg in
                            let pkgCount = keyPackagesByDeviceID[reg.deviceId.lowercased()] ?? 0
                            return DeviceRowModel(
                                reg,
                                keyPackageCount: pkgCount,
                                currentDeviceId: actorDeviceId
                            )
                        }
                    } else if !fallbackOwnDevices.isEmpty {
                        loaded = fallbackOwnDevices.map { DeviceRowModel($0, currentDeviceId: actorDeviceId) }
                    } else {
                        loaded = []
                    }
                } catch {
                    guard isCurrentRefresh(appState: appState, revision: revision) else { return }
                    let serverListsCurrentDevice = fallbackOwnDevices.contains {
                        DeviceRowModel.matchesDeviceID($0.device.deviceId, actorDeviceId)
                    }
                    if AppState.isSignedDeviceReadAuthError(error),
                       !AppState.isDeviceIdentityMismatchError(error)
                    {
                        // Not proof of a key mismatch (an expired session, a replayed request and
                        // a device awaiting approval all look like this), so no reset is offered.
                        // The unsigned list below would hide the failure, so show it instead.
                        logger.error("Signed device list refused: \(error.localizedDescription, privacy: .public)")
                        identityMismatchDetected = false
                        devices = []
                        if AppState.isDeviceRevokedError(error) {
                            self.error = DeviceVerificationError(.revoked)
                        } else if AppState.isDeviceNotRegisteredError(error) {
                            self.error = DeviceVerificationError(.notRegistered)
                        } else {
                            self.error = DeviceVerificationError()
                        }
                        return
                    }
                    if AppState.isDeviceIdentityMismatchError(error)
                        || (AppState.isUnenrolledSignerError(error) && serverListsCurrentDevice)
                    {
                        logger.error("MLS device identity mismatch detected while loading devices: \(error.localizedDescription, privacy: .public)")
                        appState.mlsDeviceIdentityMismatch = true
                        identityMismatchDetected = true
                        devices = []
                        self.error = nil
                        return
                    }
                    if !fallbackOwnDevices.isEmpty {
                        loaded = fallbackOwnDevices.map { DeviceRowModel($0, currentDeviceId: actorDeviceId) }
                    } else {
                        throw error
                    }
                }
            } else if !fallbackOwnDevices.isEmpty {
                loaded = fallbackOwnDevices.map { DeviceRowModel($0, currentDeviceId: actorDeviceId) }
            } else {
                let mlsClient = await appState.getMLSAPIClient()
                guard isCurrentRefresh(appState: appState, revision: revision) else { return }
                guard let mlsClient else {
                    devices = []
                    return
                }
                let output = try await mlsClient.getOwnDevices(actorDeviceId: actorDeviceId)
                loaded = output?.items.map { DeviceRowModel($0, currentDeviceId: actorDeviceId) } ?? []
            }

            guard isCurrentRefresh(appState: appState, revision: revision) else { return }
            devices = loaded.sorted { lhs, rhs in
                let lhsCurrent = lhs.isCurrentDevice(currentDeviceId: actorDeviceId)
                let rhsCurrent = rhs.isCurrentDevice(currentDeviceId: actorDeviceId)
                if lhsCurrent != rhsCurrent { return lhsCurrent }
                return lhs.lastSeenAt > rhs.lastSeenAt
            }
            logger.info("Loaded \(self.devices.count) devices")
        } catch {
            guard isCurrentRefresh(appState: appState, revision: revision) else { return }
            logger.error("Failed to load devices: \(error.localizedDescription)")
            self.error = error
        }
    }

    @MainActor
    func approveDevice(_ device: DeviceRowModel) async {
        guard let appState else { return }
        do {
            guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
                throw NSError(
                    domain: "DeviceManagement",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: Self.coordinatorUnavailableMessage]
                )
            }
            try await coordinator.approveDevice(targetDeviceId: device.deviceId)
            deleteError = nil
            await loadDevices()
        } catch {
            logger.error("Failed to approve device \(device.deviceId): \(error.localizedDescription)")
            failedAction = .approve
            deleteError = error
        }
    }

    static let selfRevokeBlockedMessage =
        "You can’t remove the device you’re using here. To remove this device, sign out from Account."
    static let coordinatorUnavailableMessage =
        "Encrypted chat isn’t ready on this device. Open Messages, then try removing the device again."
    static let incompleteRevocationMessage =
        "The removal didn’t fully finish, so the device is still listed. Try again."
    static let pendingDeviceCannotRemoveMessage =
        "This device is still waiting for approval, so it can’t remove an approved device yet. Restore your backup, start fresh, or approve this device from one of your other devices."
    static let receiptNotSavedMessage =
        "The device was removed, but Catbird couldn’t save the removal report on this device. Review the report on screen now; it can’t be shown again later."

    @MainActor
    func deleteDevice(_ device: DeviceRowModel) async {
        let activeCurrentId = currentDeviceId ?? appState?.resolvedMLSDeviceID()
        guard device.canRevoke(currentDeviceId: activeCurrentId) else {
            logger.warning("Blocked attempt to self-revoke or re-revoke device \(device.deviceId)")
            failedAction = .revoke
            deleteError = NSError(
                domain: "DeviceManagement",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: Self.selfRevokeBlockedMessage]
            )
            return
        }

        do {
            logger.info("Revoking device: \(device.deviceId)")
            var receiptPersistenceError: Error?
            if let customRevoker = customRevokerForTesting {
                revocationReceipt = try await customRevoker(device.deviceId)
            } else {
                guard let appState else {
                    throw NSError(
                        domain: "DeviceManagement",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "No authenticated account session is active."]
                    )
                }
                guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
                    throw NSError(
                        domain: "DeviceManagement",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: Self.coordinatorUnavailableMessage]
                    )
                }
                let report = try await coordinator.revokeDevice(targetDeviceId: device.deviceId)
                do {
                    _ = try appState.retainDeviceRevocationReport(report)
                } catch {
                    // The report remains visible in memory; surface the storage failure as well so
                    // the user does not mistake it for a durable save.
                    receiptPersistenceError = error
                    logger.error("Could not save the device removal report: \(error.localizedDescription, privacy: .public)")
                }
                await refreshRecoveryMaterial()
                guard report.dsRevoked else {
                    throw NSError(domain: "DeviceManagement", code: 4, userInfo: [NSLocalizedDescriptionKey: Self.incompleteRevocationMessage])
                }
            }
            if revocationReceipt?.labyrinthRotated == true {
                recoveryNeedsAttention = true
            }
            guard revocationReceipt?.dsRevoked != false else {
                throw NSError(
                    domain: "DeviceManagement",
                    code: 4,
                    userInfo: [NSLocalizedDescriptionKey: Self.incompleteRevocationMessage]
                )
            }
            devices.removeAll { DeviceRowModel.matchesDeviceID($0.deviceId, device.deviceId) }
            if receiptPersistenceError != nil {
                // The device is gone; only saving the report to secure storage failed. Say so
                // instead of reporting a failed removal.
                failedAction = .removedWithWarning
                deleteError = NSError(
                    domain: "DeviceManagement",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: Self.receiptNotSavedMessage]
                )
            } else {
                failedAction = .revoke
                deleteError = nil
            }
        } catch {
            logger.error("Failed to revoke device: \(error.localizedDescription)")
            failedAction = .revoke
            deleteError = Self.pendingCallerError(for: device, devices: devices, currentDeviceId: activeCurrentId)
                ?? error
        }
    }

    /// The chat server refuses a device that's still pending approval when it tries to remove an
    /// approved one. Explain that instead of showing the server's raw refusal.
    static func pendingCallerError(
        for target: DeviceRowModel,
        devices: [DeviceRowModel],
        currentDeviceId: String?
    ) -> Error? {
        let thisDeviceIsPending = devices.contains {
            $0.isCurrentDevice(currentDeviceId: currentDeviceId) && $0.activityState == .pendingApproval
        }
        guard thisDeviceIsPending,
              target.activityState == .active || target.activityState == .dormant
        else {
            return nil
        }
        return NSError(
            domain: "DeviceManagement",
            code: 6,
            userInfo: [NSLocalizedDescriptionKey: pendingDeviceCannotRemoveMessage]
        )
    }
}

/// The signed device list was refused for a reason that says nothing about this device's key:
/// an expired session, a replayed request, a device still awaiting approval, a revoked device,
/// or a device the chat server no longer recognizes.
struct DeviceVerificationError: LocalizedError {
    enum Reason: Sendable {
        case general
        case notRegistered
        case revoked
    }

    let reason: Reason

    init(_ reason: Reason = .general) {
        self.reason = reason
    }

    var errorDescription: String? {
        switch reason {
        case .general:
            String(
                localized: "Catbird couldn’t verify this device with the chat server. Try again in a moment. If this keeps happening, sign out and sign back in."
            )
        case .notRegistered:
            String(
                localized: "The chat server doesn’t recognize this device right now. Pull to refresh or open Settings > Messages > Chat Checkup to reconnect."
            )
        case .revoked:
            String(
                localized: "This device was removed from encrypted chat. Open Settings > Messages > Chat Checkup to set it up again."
            )
        }
    }
}

#if DEBUG
#Preview("DeviceManagementView") {
  NavigationStack {
    DeviceManagementView()
  }
  .previewWithAuthenticatedState()
}
#endif
