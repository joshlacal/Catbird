import SwiftUI
import Petrel
import OSLog

public enum AutomationBotSelfLabels {
    public static let botLabel = "bot"
    
    public static func isBotLabeled(_ labels: [String]) -> Bool {
        labels.contains(botLabel)
    }
    
    public static func isBotLabeled(_ labels: [ComAtprotoLabelDefs.SelfLabel]?) -> Bool {
        guard let labels else { return false }
        return labels.contains { $0.val == botLabel }
    }
    
    public static func isBotLabeled(_ labels: [ComAtprotoLabelDefs.Label]?) -> Bool {
        guard let labels else { return false }
        return labels.contains { $0.val == botLabel }
    }
    
    public static func reconciled(_ currentValues: [String], isBot: Bool) -> [String] {
        var updated = currentValues
        if isBot {
            if !updated.contains(botLabel) {
                updated.append(botLabel)
            }
        } else {
            updated.removeAll { $0 == botLabel }
        }
        return updated
    }
}

struct AutomationLabelSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager
    
    @State private var isBot: Bool = false
    @State private var isLoading: Bool = true
    @State private var hasConfirmedProfileLoad = false
    @State private var profileLoadError: String?
    @State private var isUpdating: Bool = false
    @State private var errorMessage: String?
    @State private var showErrorAlert: Bool = false
    @State private var profileDetailed: AppBskyActorDefs.ProfileViewDetailed?
    @State private var profileRecord: (cid: CIDString?, profile: AppBskyActorProfile)?
    
    @State private var mountedAccountDID: String?
    @State private var mountedAccountRevision: UInt64 = 0

    @State private var loadTask: Task<Void, Never>?
    @State private var updateTask: Task<Void, Never>?
    
    private let logger = Logger(subsystem: "blue.catbird", category: "AutomationLabelSettings")
    
    var body: some View {
        Form {
            Section {
                profilePreview
            } header: {
                Text("Preview")
            } footer: {
                Text("When this is on, a Bot badge appears on your profile and posts to let people know this account is automated.")
            }
            
            Section {
                if hasConfirmedProfileLoad {
                    Toggle("Automated Account (Bot)", isOn: Binding(
                        get: { isBot },
                        set: { newValue in
                            updateBotLabel(to: newValue)
                        }
                    ))
                    .disabled(isLoading || isUpdating)
                } else {
                    LabeledContent("Automated Account (Bot)", value: isLoading ? "Loading…" : "Unavailable")
                }
                if let profileLoadError {
                    Text(profileLoadError).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { Task { await loadProfileData() } }
                        .disabled(isLoading || isUpdating)
                }
            } footer: {
                Text("Labeling your account as a bot helps people and feeds understand automated activity from your account.")
            }
        }
        .navigationTitle("Automation Label")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            if mountedAccountDID == nil {
                mountedAccountDID = appState.userDID
                mountedAccountRevision = AppStateManager.shared.settingsAccountContextRevision
            }
            await loadProfileData()
        }
        .onChange(of: appState.userDID) { _, _ in updateTask?.cancel() }
        .alert("Couldn’t Update Label", isPresented: $showErrorAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "Something went wrong. Try again.")
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            updateTask?.cancel()
            updateTask = nil
        }
    }
    
    @ViewBuilder
    private var profilePreview: some View {
        HStack(spacing: 12) {
            if let avatarURL = profileDetailed?.avatar?.url {
                AsyncImage(url: avatarURL) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    Circle().fill(Color.gray.opacity(0.3))
                }
                .frame(width: 50, height: 50)
                .clipShape(Circle())
            } else {
                Image(systemName: "person.circle.fill")
                    .resizable()
                    .frame(width: 50, height: 50)
                    .foregroundStyle(.secondary)
            }
            
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(profileDetailed?.displayName ?? profileDetailed?.handle.description ?? "Your Name")
                        .appFont(AppTextRole.headline)
                        .lineLimit(1)
                    
                    if isBot {
                        CatbirdBadge("BOT", tone: .neutral)
                    }
                }
                
                if let handle = profileDetailed?.handle.description {
                    Text(verbatim: "@\(handle)")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .redacted(reason: profileDetailed == nil ? .placeholder : [])
    }
    
    @MainActor
    private func loadProfileData() async {
        isLoading = true
        hasConfirmedProfileLoad = false
        profileLoadError = nil
        defer { isLoading = false }
        
        guard mountedAccountDID == appState.userDID,
              mountedAccountDID.map({ SettingsAccountBoundary.isCurrent($0, revision: mountedAccountRevision) }) == true,
              let client = appState.atProtoClient else {
            profileLoadError = "Couldn’t load your automation label. Try again to confirm the current value."
            return
        }
        let userDID = appState.userDID
        let operationRevision = AppStateManager.shared.settingsAccountContextRevision
        var isReadingProfileRecord = false
        
        do {
            let originatingAppState = appState
            try await originatingAppState.performSettingsAccountOperation {
                try Task.checkCancellation()
                let (profCode, profData) = try await client.app.bsky.actor.getProfile(
                    input: .init(actor: try ATIdentifier(string: userDID))
                )
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
                if profCode == 200, let profile = profData {
                    self.profileDetailed = profile
                }
            
                isReadingProfileRecord = true
                let (recCode, recData) = try await client.com.atproto.repo.getRecord(
                    input: .init(
                        repo: try ATIdentifier(string: userDID),
                        collection: try NSID(nsidString: "app.bsky.actor.profile"),
                        rkey: try RecordKey(keyString: "self")
                    )
                )
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
            
                if recCode == 200, let record = recData,
                   case let .knownType(profileValue) = record.value,
                   let profile = profileValue as? AppBskyActorProfile {
                    if case .unexpected = profile.labels {
                        throw NSError(domain: "AutomationLabelSettings", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unsupported profile label format."])
                    }
                    self.profileRecord = (cid: record.cid, profile: profile)
                    self.isBot = Self.hasBotLabel(profile.labels)
                    hasConfirmedProfileLoad = true
                } else {
                    throw NSError(domain: "AutomationLabelSettings", code: recCode, userInfo: [NSLocalizedDescriptionKey: "Couldn’t confirm the profile record (status \(recCode))."])
                }
            }
        } catch ComAtprotoRepoGetRecord.Error.recordNotFound {
            confirmProfileAbsent(for: userDID, revision: operationRevision, isProfileRecordRead: isReadingProfileRecord)
        } catch let error as ATProtoError<ComAtprotoRepoGetRecord.Error> where error.error == .recordNotFound {
            confirmProfileAbsent(for: userDID, revision: operationRevision, isProfileRecordRead: isReadingProfileRecord)
        } catch let error as ATProtoXRPCError where error.error == "RecordNotFound" {
            confirmProfileAbsent(for: userDID, revision: operationRevision, isProfileRecordRead: isReadingProfileRecord)
        } catch is CancellationError {
            // Task was cancelled
        } catch {
            guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(userDID, revision: operationRevision) else { return }
            logger.error("Failed to load profile record for bot label: \(error)")
            profileLoadError = "Couldn’t load your automation label. Try again to confirm the current value."
        }
    }
    
    @MainActor
    private func confirmProfileAbsent(for accountDID: String, revision: UInt64, isProfileRecordRead: Bool) {
        guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(accountDID, revision: revision) else { return }
        guard isProfileRecordRead else {
            profileLoadError = "Couldn’t load your automation label. Try again to confirm the current value."
            return
        }
        profileRecord = nil
        isBot = false
        hasConfirmedProfileLoad = true
    }

    @MainActor
    private func updateBotLabel(to newValue: Bool) {
        guard hasConfirmedProfileLoad, mountedAccountDID == appState.userDID,
              mountedAccountDID.map({ SettingsAccountBoundary.isCurrent($0, revision: mountedAccountRevision) }) == true,
              let client = appState.atProtoClient else { return }
        let originatingAppState = appState
        let accountDID = appState.userDID
        let operationRevision = AppStateManager.shared.settingsAccountContextRevision
        let currentRecord = profileRecord
        let previousValue = isBot
        isBot = newValue
        isUpdating = true
        
        updateTask?.cancel()
        updateTask = Task { @MainActor in
            defer { isUpdating = false }
            
            do {
                try await originatingAppState.performSettingsAccountOperation {
                    try Task.checkCancellation()
                    guard SettingsAccountBoundary.isCurrent(accountDID, revision: operationRevision) else { throw GatewayPermissionError.stateChanged }
                    if let record = currentRecord {
                        guard let cid = record.cid else {
                            throw NSError(
                                domain: "AutomationLabelSettings",
                                code: -1,
                                userInfo: [NSLocalizedDescriptionKey: "Missing record CID for profile update."]
                            )
                        }
                        try await putProfileBotLabel(newValue, record: (cid: cid, profile: record.profile), client: client, accountDID: accountDID)
                    } else {
                        try await createProfileBotLabel(newValue, client: client, accountDID: accountDID)
                    }
                    guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(accountDID, revision: operationRevision) else { return }
                    originatingAppState.stateInvalidationBus.notify(.profileUpdated(did: accountDID))
                }
                guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(accountDID, revision: operationRevision) else { return }
                await loadProfileData()
            } catch is CancellationError {
                guard SettingsAccountBoundary.isCurrent(accountDID, revision: operationRevision) else { return }
                hasConfirmedProfileLoad = false
                isBot = previousValue
                profileLoadError = "The automation label update wasn’t confirmed. Try again to load the saved value before changing it."
            } catch {
                guard SettingsAccountBoundary.isCurrent(accountDID, revision: operationRevision) else { return }
                hasConfirmedProfileLoad = false
                profileLoadError = "The automation label update wasn’t confirmed. Try again to load the saved value before changing it."
                guard !Task.isCancelled else { return }
                logger.error("Failed to update bot label: \(error)")
                revert(to: previousValue, message: UserFacingError.message(for: error, action: "update your automation label") ?? "Couldn’t update your automation label. Try again.")
            }
        }
    }
    
    private func putProfileBotLabel(
        _ isBot: Bool,
        record: (cid: CIDString, profile: AppBskyActorProfile),
        client: ATProtoClient,
        accountDID: String
    ) async throws {
        let updatedProfile = try Self.profile(byApplyingBotLabel: isBot, to: record.profile)
        let input = ComAtprotoRepoPutRecord.Input(
            repo: try ATIdentifier(string: accountDID),
            collection: try NSID(nsidString: "app.bsky.actor.profile"),
            rkey: try RecordKey(keyString: "self"),
            record: .knownType(updatedProfile),
            swapRecord: .value(record.cid)
        )
        let (code, _) = try await client.com.atproto.repo.putRecord(input: input)
        guard code == 200 else {
            throw NSError(domain: "AutomationLabelSettings", code: code, userInfo: [NSLocalizedDescriptionKey: "Profile update failed (\(code))."])
        }
    }
    
    private func createProfileBotLabel(_ isBot: Bool, client: ATProtoClient, accountDID: String) async throws {
        let profile = AppBskyActorProfile(
            displayName: nil,
            description: nil,
            pronouns: nil,
            website: nil,
            avatar: nil,
            banner: nil,
            labels: try Self.updatedLabels(nil, isBot: isBot),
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
        guard code == 200 else {
            throw NSError(domain: "AutomationLabelSettings", code: code, userInfo: [NSLocalizedDescriptionKey: "Profile creation failed (\(code))."])
        }
    }
    
    private static func hasBotLabel(_ labels: AppBskyActorProfile.AppBskyActorProfileLabelsUnion?) -> Bool {
        guard case let .comAtprotoLabelDefsSelfLabels(selfLabels) = labels else { return false }
        return selfLabels.values.contains { $0.val == AutomationBotSelfLabels.botLabel }
    }
    
    /// Returns a copy of `profile` with only the automation label changed. Every other field,
    /// including `links` and unknown `extraFields`, is carried over so a label toggle never
    /// erases profile data this screen does not edit.
    public static func profile(
        byApplyingBotLabel isBot: Bool,
        to profile: AppBskyActorProfile
    ) throws -> AppBskyActorProfile {
        AppBskyActorProfile(
            displayName: profile.displayName,
            description: profile.description,
            pronouns: profile.pronouns,
            website: profile.website,
            avatar: profile.avatar,
            banner: profile.banner,
            labels: try updatedLabels(profile.labels, isBot: isBot),
            joinedViaStarterPack: profile.joinedViaStarterPack,
            pinnedPost: profile.pinnedPost,
            links: profile.links,
            createdAt: profile.createdAt,
            extraFields: profile.extraFields
        )
    }

    public static func updatedLabels(
        _ labels: AppBskyActorProfile.AppBskyActorProfileLabelsUnion?,
        isBot: Bool
    ) throws -> AppBskyActorProfile.AppBskyActorProfileLabelsUnion? {
        let sourceValues: [ComAtprotoLabelDefs.SelfLabel]
        switch labels {
        case .comAtprotoLabelDefsSelfLabels(let selfLabels):
            sourceValues = selfLabels.values
        case .unexpected:
            throw NSError(domain: "AutomationLabelSettings", code: 400, userInfo: [NSLocalizedDescriptionKey: "Unsupported profile label format."])
        case nil:
            sourceValues = []
        }
        let values = AutomationBotSelfLabels
            .reconciled(sourceValues.map(\.val), isBot: isBot)
            .map { ComAtprotoLabelDefs.SelfLabel(val: $0) }
        guard !values.isEmpty else { return nil }
        return .comAtprotoLabelDefsSelfLabels(.init(values: values))
    }
    
    @MainActor
    private func revert(to value: Bool, message: String) {
        isBot = value
        errorMessage = message
        showErrorAlert = true
    }
}
