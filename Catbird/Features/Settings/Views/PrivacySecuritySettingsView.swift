import SwiftUI
import Petrel
import OSLog

// MARK: - Protocols

protocol ProfileBasicInfo {
    var id: String { get }
    var did: String { get }
    var handle: String { get }
    var displayName: String? { get }
    var avatar: URL? { get }
}

enum LoggedOutVisibilitySelfLabels {
    static let noUnauthenticated = "!no-unauthenticated"

    static func reconciled(_ labels: [String], isVisible: Bool) -> [String] {
        var result = labels.filter { $0 != noUnauthenticated }
        if !isVisible {
            result.append(noUnauthenticated)
        }
        return result
    }
}

struct LoggedOutVisibilityChangeGate {
    private var suppressedTarget: Bool?

    mutating func prepareProgrammaticChange(current: Bool, target: Bool) -> Bool {
        guard current != target else { return false }
        suppressedTarget = target
        return true
    }

    mutating func shouldWriteChange(to value: Bool) -> Bool {
        defer { suppressedTarget = nil }
        return suppressedTarget != value
    }
}

struct PrivacySecuritySettingsView: View {
    @Environment(AppState.self) private var appState

    // Privacy settings
    @State private var loggedOutVisibility: Bool = false
    @State private var isLoadingLoggedOutVisibility = false
    @State private var isUpdatingLoggedOutVisibility = false
    @State private var showLoggedOutVisibilityError = false
    @State private var loggedOutVisibilityErrorMessage = ""
    @State private var loggedOutVisibilityChangeGate = LoggedOutVisibilityChangeGate()
    
    // Algorithmic Recommendations Opt-Out (G34)
    @State private var hideFromAlgorithmicRecommendations: Bool = false
    @State private var isLoadingAlgorithmicVisibility = false
    @State private var isUpdatingAlgorithmicVisibility = false
    @State private var showAlgorithmicVisibilityError = false
    @State private var algorithmicVisibilityErrorMessage = ""
    @State private var algorithmicVisibilityTask: Task<Void, Never>? = nil
    // Logger
    private let logger = Logger(subsystem: "blue.catbird", category: "PrivacySecuritySettings")
    
    let initialFocus: SettingsControlID?
    @State private var mountedAccountDID: String?
    @State private var hasFinishedInitialLoad = false
    @State private var hasLoadedVisibility = false
    @State private var hasLoadedAlgorithmicVisibility = false
    @State private var visibilityTask: Task<Void, Never>?
    init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }
    
    var body: some View {
        SettingsFocusedForm(initialFocus: initialFocus, isReady: hasFinishedInitialLoad) {
            SettingsScopeSection()
            SettingsPersistenceStatusSection(settings: appState.appSettings)
            Section {
                if hasLoadedVisibility {
                Toggle("Visible to Signed-Out Visitors", isOn: Binding(
                    get: { loggedOutVisibility },
                    set: { value in
                        guard hasLoadedVisibility, mountedAccountDID == appState.userDID else { return }
                        let previous = loggedOutVisibility
                        loggedOutVisibility = value
                        visibilityTask?.cancel()
                        visibilityTask = Task { await updateLoggedOutVisibility(value, previousValue: previous) }
                    }
                ))
                .disabled(!hasLoadedVisibility || isLoadingLoggedOutVisibility || isUpdatingLoggedOutVisibility)
                }
                if isLoadingLoggedOutVisibility { ProgressView("Loading visibility…") }
                if !hasLoadedVisibility && !isLoadingLoggedOutVisibility {
                    Text("Couldn’t load visibility. Your current setting is unchanged.").foregroundStyle(.secondary)
                    Button("Try Again") { visibilityTask = Task { await loadLoggedOutVisibility() } }
                }
            } footer: { Text("Turning this off asks Bluesky and other apps not to show your profile and posts to people who aren’t signed in. Other apps may not honor this request, and it doesn’t make your account private.") }
            .settingsControl(.init(rawValue: "privacy.loggedOutVisibility"))
            Section {
                if hasLoadedAlgorithmicVisibility {
                Toggle("Ask Apps to Exclude My Posts from Recommendations", isOn: Binding(
                    get: { hideFromAlgorithmicRecommendations },
                    set: { value in
                        guard hasLoadedAlgorithmicVisibility, mountedAccountDID == appState.userDID else { return }
                        let previous = hideFromAlgorithmicRecommendations
                        hideFromAlgorithmicRecommendations = value
                        algorithmicVisibilityTask?.cancel()
                        algorithmicVisibilityTask = Task { await updateAlgorithmicVisibility(value, previousValue: previous) }
                    }
                ))
                .disabled(!hasLoadedAlgorithmicVisibility || isLoadingAlgorithmicVisibility || isUpdatingAlgorithmicVisibility)
                }
                if isLoadingAlgorithmicVisibility { ProgressView("Loading recommendation request…") }
                if !hasLoadedAlgorithmicVisibility && !isLoadingAlgorithmicVisibility {
                    Text("Couldn’t load the recommendation request. Your current setting is unchanged.").foregroundStyle(.secondary)
                    Button("Try Again") { algorithmicVisibilityTask = Task { await loadAlgorithmicVisibility() } }
                }
            } footer: { Text("Turning this on asks Bluesky and other apps to exclude your posts from algorithmic feeds and discovery. Other apps may not honor this request.") }
            .settingsControl(.init(rawValue: "privacy.algorithmicVisibility"))
            Section {
                Toggle("Credit Who Showed You a Post", isOn: Binding(
                    get: { appState.appSettings.enableViaAttribution },
                    set: { appState.appSettings.enableViaAttribution = $0 }
                ))
                .disabled(!appState.appSettings.canEditPersistedSettings)
                .settingsControl(.init(rawValue: "privacy.attribution"))
            } footer: { Text("When you like or repost a post you found through someone’s repost, they get credit in their notifications.") }
        }
        .navigationTitle("Profile Visibility")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
        .task(id: appState.userDID) {
            hasFinishedInitialLoad = false
            mountedAccountDID = appState.userDID
            hasLoadedVisibility = false
            hasLoadedAlgorithmicVisibility = false
            await loadData()
            if !Task.isCancelled { hasFinishedInitialLoad = true }
        }
        .alert("Couldn’t Update Visibility", isPresented: $showLoggedOutVisibilityError) { Button("OK", role: .cancel) { } }
            message: { Text(loggedOutVisibilityErrorMessage) }
        .alert("Couldn’t Update Recommendations", isPresented: $showAlgorithmicVisibilityError) { Button("OK", role: .cancel) { } }
            message: { Text(algorithmicVisibilityErrorMessage) }
        .onDisappear { visibilityTask?.cancel(); algorithmicVisibilityTask?.cancel() }
    }

    private func loadData() async {
        await loadLoggedOutVisibility()
        await loadAlgorithmicVisibility()
    }

    private static let noUnauthenticatedLabel = "!no-unauthenticated"

    private func loadLoggedOutVisibility() async {
        let expectedDID = appState.userDID
        let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
        guard appState.isAuthenticated, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision), let client = appState.atProtoClient else { return }
        isLoadingLoggedOutVisibility = true
        defer { if SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) { isLoadingLoggedOutVisibility = false } }

        do {
            let originatingAppState = appState
            try await originatingAppState.performSettingsAccountOperation {
                try Task.checkCancellation()
                let (code, record) = try await client.com.atproto.repo.getRecord(
                    input: try profileRecordParameters(for: expectedDID)
                )
                let isVisible: Bool
                if code == 200, let record {
                    guard case let .knownType(value) = record.value,
                          let profile = value as? AppBskyActorProfile else {
                        throw visibilityError("Unexpected profile record format.")
                    }
                    isVisible = !Self.hasNoUnauthenticatedLabel(profile.labels)
                } else if code == 404 {
                    isVisible = true
                } else {
                    throw visibilityError("Failed to load profile record (\(code)).")
                }

                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
                setLoggedOutVisibilityProgrammatically(isVisible)
                hasLoadedVisibility = true
            }
        } catch ComAtprotoRepoGetRecord.Error.recordNotFound {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
            setLoggedOutVisibilityProgrammatically(true)
            hasLoadedVisibility = true
        } catch is CancellationError {
            // Cancelled
        } catch {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
            logger.error("Error loading logged-out visibility: \(error.localizedDescription)")
        }
    }

    private func updateLoggedOutVisibility(_ isVisible: Bool, previousValue: Bool) async {
        let expectedDID = appState.userDID
        let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
        guard SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision), let client = appState.atProtoClient else {
            revertLoggedOutVisibility(to: previousValue, message: "Sign in to change this setting.")
            return
        }

        isUpdatingLoggedOutVisibility = true
        defer { isUpdatingLoggedOutVisibility = false }

        do {
            let originatingAppState = appState
            try await originatingAppState.performSettingsAccountOperation {
                try Task.checkCancellation()
                let (code, record) = try await client.com.atproto.repo.getRecord(
                    input: try profileRecordParameters(for: expectedDID)
                )
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
                if code == 200, let record {
                    try await putProfileVisibility(
                        record: record,
                        isVisible: isVisible,
                        client: client,
                        accountDID: expectedDID
                    )
                } else if code == 404 {
                    try await createProfileVisibility(isVisible: isVisible, client: client, accountDID: expectedDID)
                } else {
                    throw visibilityError("Failed to load profile record (\(code)).")
                }
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
                appState.appSettings.loggedOutVisibility = isVisible
            }
        } catch {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
            logger.error("Error updating logged-out visibility: \(error.localizedDescription)")
            revertLoggedOutVisibility(
                to: previousValue,
                message: UserFacingError.message(for: error, action: "update this setting") ?? "Couldn’t update this setting. Try again."
            )
        }
    }

    private func loadAlgorithmicVisibility() async {
        let expectedDID = appState.userDID
        let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
        guard appState.isAuthenticated, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision), let client = appState.atProtoClient else { return }
        isLoadingAlgorithmicVisibility = true
        defer { if SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) { isLoadingAlgorithmicVisibility = false } }

        do {
            let originatingAppState = appState
            try await originatingAppState.performSettingsAccountOperation {
                try Task.checkCancellation()
                let (code, recordData) = try await client.com.atproto.repo.getRecord(
                    input: .init(
                        repo: try ATIdentifier(string: expectedDID),
                        collection: try NSID(nsidString: "app.bsky.actor.contentVisibilityDeclaration"),
                        rkey: try RecordKey(keyString: "self")
                    )
                )
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
                if code == 200, let record = recordData,
                   case let .knownType(declarationValue) = record.value,
                   let declaration = declarationValue as? AppBskyActorContentVisibilityDeclaration {
                    self.hideFromAlgorithmicRecommendations = declaration.hideFromAlgorithmicRecommendations
                    hasLoadedAlgorithmicVisibility = true
                } else if code == 404 {
                    // Explicit record-not-found implies false (opted in to recommendations)
                    self.hideFromAlgorithmicRecommendations = false
                    hasLoadedAlgorithmicVisibility = true
                } else {
                    throw NSError(domain: "PrivacySecuritySettings", code: code, userInfo: [NSLocalizedDescriptionKey: "Failed to load content visibility declaration (\(code))."])
                }
            }
        } catch ComAtprotoRepoGetRecord.Error.recordNotFound {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
            self.hideFromAlgorithmicRecommendations = false
            hasLoadedAlgorithmicVisibility = true
        } catch is CancellationError {
            // Cancelled
        } catch {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
            // The section shows an inline retry; an alert on open would be redundant.
            logger.error("Failed to load content visibility declaration: \(error.localizedDescription)")
        }
    }

    private func updateAlgorithmicVisibility(_ hide: Bool, previousValue: Bool) async {
        let expectedDID = appState.userDID
        let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
        guard SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision), let client = appState.atProtoClient else {
            revertAlgorithmicVisibility(to: previousValue, message: "Sign in to change this setting.")
            return
        }

        isUpdatingAlgorithmicVisibility = true
        defer { isUpdatingAlgorithmicVisibility = false }

        do {
            let originatingAppState = appState
            try await originatingAppState.performSettingsAccountOperation {
                try Task.checkCancellation()
                let decl = AppBskyActorContentVisibilityDeclaration(hideFromAlgorithmicRecommendations: hide)
                let input = ComAtprotoRepoPutRecord.Input(
                    repo: try ATIdentifier(string: expectedDID),
                    collection: try NSID(nsidString: "app.bsky.actor.contentVisibilityDeclaration"),
                    rkey: try RecordKey(keyString: "self"),
                    record: .knownType(decl)
                )
                let (code, _) = try await client.com.atproto.repo.putRecord(input: input)
                guard code == 200 else {
                    throw NSError(domain: "PrivacySecuritySettings", code: code, userInfo: [NSLocalizedDescriptionKey: "Failed to update algorithmic recommendations setting (\(code))."])
                }
            }
        } catch {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return }
            logger.error("Error updating algorithmic recommendations setting: \(error.localizedDescription)")
            revertAlgorithmicVisibility(to: previousValue, message: UserFacingError.message(for: error, action: "update this setting") ?? "Couldn’t update this setting. Try again.")
        }
    }

    private func revertAlgorithmicVisibility(to previousValue: Bool, message: String) {
        hideFromAlgorithmicRecommendations = previousValue
        algorithmicVisibilityErrorMessage = message
        showAlgorithmicVisibilityError = true
    }

    private func profileRecordParameters(for accountDID: String) throws -> ComAtprotoRepoGetRecord.Parameters {
        ComAtprotoRepoGetRecord.Parameters(
            repo: try ATIdentifier(string: accountDID),
            collection: try NSID(nsidString: "app.bsky.actor.profile"),
            rkey: try RecordKey(keyString: "self")
        )
    }
    private func putProfileVisibility(
        record: ComAtprotoRepoGetRecord.Output,
        isVisible: Bool,
        client: ATProtoClient,
        accountDID: String
    ) async throws {
        guard case let .knownType(value) = record.value,
              let profile = value as? AppBskyActorProfile else {
            throw visibilityError("Unexpected profile record format.")
        }

        let updatedProfile = AppBskyActorProfile(
            displayName: profile.displayName,
            description: profile.description,
            pronouns: profile.pronouns,
            website: profile.website,
            avatar: profile.avatar,
            banner: profile.banner,
            labels: try Self.updatedLabels(profile.labels, isVisible: isVisible),
            joinedViaStarterPack: profile.joinedViaStarterPack,
            pinnedPost: profile.pinnedPost,
            createdAt: profile.createdAt
        )
        let input = ComAtprotoRepoPutRecord.Input(
            repo: try ATIdentifier(string: accountDID),
            collection: try NSID(nsidString: "app.bsky.actor.profile"),
            rkey: try RecordKey(keyString: "self"),
            record: .knownType(updatedProfile),
            swapRecord: record.cid.map { .value($0) }
        )
        let (code, _) = try await client.com.atproto.repo.putRecord(input: input)
        guard code == 200 else { throw visibilityError("Profile update failed (\(code)).") }
    }

    private func createProfileVisibility(isVisible: Bool, client: ATProtoClient, accountDID: String) async throws {
        let profile = AppBskyActorProfile(
            displayName: nil,
            description: nil,
            pronouns: nil,
            website: nil,
            avatar: nil,
            banner: nil,
            labels: try Self.updatedLabels(nil, isVisible: isVisible),
            joinedViaStarterPack: nil,
            pinnedPost: nil,
            createdAt: ATProtocolDate(date: Date())
        )
        let input = ComAtprotoRepoCreateRecord.Input(
            repo: try ATIdentifier(string: accountDID),
            collection: try NSID(nsidString: "app.bsky.actor.profile"),
            rkey: try RecordKey(keyString: "self"),
            record: .knownType(profile)
        )
        let (code, _) = try await client.com.atproto.repo.createRecord(input: input)
        guard code == 200 else { throw visibilityError("Profile creation failed (\(code)).") }
    }

    private static func hasNoUnauthenticatedLabel(
        _ labels: AppBskyActorProfile.AppBskyActorProfileLabelsUnion?
    ) -> Bool {
        guard case let .comAtprotoLabelDefsSelfLabels(selfLabels) = labels else { return false }
        return selfLabels.values.contains { $0.val == noUnauthenticatedLabel }
    }

    private static func updatedLabels(
        _ labels: AppBskyActorProfile.AppBskyActorProfileLabelsUnion?,
        isVisible: Bool
    ) throws -> AppBskyActorProfile.AppBskyActorProfileLabelsUnion? {
        let sourceValues: [ComAtprotoLabelDefs.SelfLabel]
        switch labels {
        case .comAtprotoLabelDefsSelfLabels(let selfLabels):
            sourceValues = selfLabels.values
        case .unexpected:
            throw visibilityError("Unsupported profile label format; no changes were made.")
        case nil:
            sourceValues = []
        }
        let values = LoggedOutVisibilitySelfLabels
            .reconciled(sourceValues.map(\.val), isVisible: isVisible)
            .map { ComAtprotoLabelDefs.SelfLabel(val: $0) }
        guard !values.isEmpty else { return nil }
        return .comAtprotoLabelDefsSelfLabels(.init(values: values))
    }

    private func revertLoggedOutVisibility(to previousValue: Bool, message: String) {
        setLoggedOutVisibilityProgrammatically(previousValue)
        loggedOutVisibilityErrorMessage = message
        showLoggedOutVisibilityError = true
    }

    private func setLoggedOutVisibilityProgrammatically(_ value: Bool) {
        _ = loggedOutVisibilityChangeGate.prepareProgrammaticChange(
            current: loggedOutVisibility,
            target: value
        )
        loggedOutVisibility = value
    }

    private static func visibilityError(_ message: String) -> NSError {
        NSError(
            domain: "PrivacySecuritySettings",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    private func visibilityError(_ message: String) -> NSError {
        Self.visibilityError(message)
    }
}

#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
            PrivacySecuritySettingsView()
        }
  }

}
