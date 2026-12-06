import Foundation
import OSLog
import Petrel
import NukeUI
import SwiftUI

/// Logged-out landing screen for starter pack links, populating details anonymously and bridging to sign-up
public struct StarterPackLandingView: View {
    let flowID: UUID
    let starterPackURI: ATProtocolURI
    var onDismiss: (() -> Void)? = nil
    
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStateManager.self) private var appStateManager
    @Environment(\.displayScale) private var displayScale
    @State private var starterPack: AppBskyGraphDefs.StarterPackView?
    @State private var sampledMembers: [AppBskyGraphDefs.ListItemView] = []
    @State private var totalMemberCount: Int = 0
    @State private var isLoading: Bool = true
    @State private var errorMessage: String?
    @State private var activeSheet: LandingSheet?
    @State private var pendingAuthAfterAgreement: PendingAuthSheet?
    @AppStorage(CommunityStandards.acceptedAgreementVersionKey) private var acceptedAgreementVersion = 0
    private let logger = Logger(subsystem: "blue.catbird", category: "StarterPackLandingView")

    private enum PendingAuthSheet: Hashable {
        case signup
        case login

        var authMode: LoginView.AuthMode {
            switch self {
            case .signup: return .signup
            case .login: return .login
            }
        }
    }

    private enum LandingSheet: Identifiable {
        case communityStandards(next: PendingAuthSheet)
        case login(PendingAuthSheet)

        var id: String {
            switch self {
            case .communityStandards(let next): return "communityStandards-\(next)"
            case .login(let target): return "login-\(target)"
            }
        }
    }
    
    public init(flowID: UUID = UUID(), starterPackURI: ATProtocolURI, onDismiss: (() -> Void)? = nil) {
        self.flowID = flowID
        self.starterPackURI = starterPackURI
        self.onDismiss = onDismiss
    }
    
    public init?(flowID: UUID = UUID(), uriString: String, onDismiss: (() -> Void)? = nil) {
        guard let uri = try? ATProtocolURI(uriString: uriString) else { return nil }
        self.flowID = flowID
        self.starterPackURI = uri
        self.onDismiss = onDismiss
    }
    
    public var body: some View {
        NavigationStack {
            ZStack {
                if isLoading {
                    ProgressView("Loading starter pack…")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(.secondary)
                } else if let error = errorMessage {
                    unavailableView(message: error)
                } else if let pack = starterPack {
                    contentView(pack)
                }
            }
            .navigationTitle("Starter Pack")
            .modifier(StarterPackLandingInlineTitleModifier())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        handleDismiss()
                    }
                }
            }
            .sheet(item: $activeSheet, onDismiss: {
                if let next = pendingAuthAfterAgreement {
                    pendingAuthAfterAgreement = nil
                    activeSheet = .login(next)
                }
            }) { sheet in
                switch sheet {
                case .communityStandards(let next):
                    CommunityStandardsAgreementView(
                        onAgree: {
                            CommunityStandards.recordAcceptanceBeforeSignIn()
                            pendingAuthAfterAgreement = next
                            activeSheet = nil
                        },
                        onCancel: {
                            pendingAuthAfterAgreement = nil
                            activeSheet = nil
                        }
                    )
                case .login(let target):
                    LoginView(initialAuthMode: target.authMode, isPresentedModally: true)
                        .environment(appStateManager)
                }
            }
            .onChange(of: appStateManager.lifecycle) { _, newLifecycle in
                if newLifecycle.isAuthenticated {
                    handleDismiss()
                }
            }
            .task {
                StarterPackOnboardingManager.shared.setActiveFlowID(flowID)
                await fetchStarterPack()
            }
        }
        .modifier(StarterPackLandingSheetSizingModifier())
    }
    
    // MARK: - Main Content View
    
    private func contentView(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                // Header
                VStack(spacing: 12) {
                    // Creator Info
                    HStack(spacing: 8) {
                        if let avatar = pack.creator.avatar?.uriString(), let url = URL(string: avatar) {
                            LazyImage(request: ImageRequestFactory.avatar(url, pointSize: 32, scale: displayScale)) { state in
                                if let image = state.image {
                                    image.resizable().scaledToFill()
                                } else {
                                    Circle().fill(Color.secondary.opacity(0.2))
                                }
                            }
                            .frame(width: 32, height: 32)
                            .clipShape(Circle())
                        }
                        
                        if let displayName = pack.creator.displayName, !displayName.isEmpty {
                            Text("Curated by \(displayName)", comment: "Attribution showing who created the starter pack. Placeholder is the creator's display name.")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("Curated by @\(pack.creator.handle.description)", comment: "Attribution showing who created the starter pack when only their handle is available. Placeholder is the creator's handle.")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    
                    let (packName, packDesc): (String?, String?) = {
                        if case .knownType(let recordValue) = pack.record,
                           let starterpack = recordValue as? AppBskyGraphStarterpack {
                            return (starterpack.name, starterpack.description)
                        }
                        return (nil, nil)
                    }()
                    
                    Group {
                        if let packName, !packName.isEmpty {
                            Text(packName)
                        } else {
                            Text("Starter Pack", comment: "Fallback title when a starter pack has no custom name.")
                        }
                    }
                        .appFont(AppTextRole.title1)
                        .fontWeight(.bold)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    
                    if let description = packDesc, !description.isEmpty {
                        Text(description)
                            .appFont(AppTextRole.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }
                .padding(.top, 16)
                // Stats Card
                HStack(spacing: 32) {
                    VStack(spacing: 4) {
                        Text(totalMemberCount, format: .number)
                            .appFont(AppTextRole.title2)
                            .fontWeight(.bold)
                        Text("People", comment: "Stat label below the member count in a starter pack.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.secondary)
                    }
                    
                    if let feeds = pack.feeds, !feeds.isEmpty {
                        Divider().frame(height: 32)
                        VStack(spacing: 4) {
                            Text(feeds.count, format: .number)
                                .appFont(AppTextRole.title2)
                                .fontWeight(.bold)
                            Text("Feeds", comment: "Stat label below the custom feed count in a starter pack.")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    
                    if let joinedCount = pack.joinedAllTimeCount {
                        Divider().frame(height: 32)
                        VStack(spacing: 4) {
                            Text(joinedCount, format: .number)
                                .appFont(AppTextRole.title2)
                                .fontWeight(.bold)
                            Text("Joined", comment: "Stat label below the count of users who joined via this starter pack.")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 24)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                
                // Sampled Members Section
                if !sampledMembers.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Included Accounts")
                            .appFont(AppTextRole.headline)
                            .padding(.horizontal, 24)
                        
                        LazyVStack(spacing: 8) {
                            ForEach(sampledMembers, id: \.uri) { item in
                                memberRow(item.subject)
                            }
                        }
                        .padding(.horizontal, 24)
                    }
                }
                
                // Feeds Section
                if let feeds = pack.feeds, !feeds.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Included Feeds")
                            .appFont(AppTextRole.headline)
                            .padding(.horizontal, 24)
                        
                        ForEach(feeds, id: \.uri) { feed in
                            feedRow(feed)
                        }
                        .padding(.horizontal, 24)
                    }
                }
                
                // Action Buttons
                VStack(spacing: 12) {
                    Button(action: joinStarterPackAction) {
                        Text("Join This Starter Pack")
                    }
                    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
                    
                    Button(action: signinWithPackAction) {
                        Text("Already have an account? Sign in")
                    }
                    .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
                    
                    Button(action: signupWithoutPackAction) {
                        Text("Create an account without this starter pack")
                    }
                    .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: true))
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
    }
    
    // MARK: - Row Views
    
    private func memberRow(_ member: AppBskyActorDefs.ProfileView) -> some View {
        HStack(spacing: 12) {
            if let avatar = member.avatar?.uriString(), let url = URL(string: avatar) {
                LazyImage(request: ImageRequestFactory.avatar(url, pointSize: 40, scale: displayScale)) { state in
                    if let image = state.image {
                        image.resizable().scaledToFill()
                    } else {
                        Circle().fill(Color.secondary.opacity(0.2))
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(Circle())
            } else {
                Circle()
                    .fill(Color.accentColor.opacity(0.2))
                    .frame(width: 40, height: 40)
                    .overlay(
                        Text(member.displayName?.prefix(1) ?? member.handle.description.prefix(1))
                            .appFont(AppTextRole.caption)
                            .fontWeight(.bold)
                    )
            }
            
            VStack(alignment: .leading, spacing: 2) {
                Text(member.displayName ?? member.handle.description)
                    .appFont(AppTextRole.subheadline)
                    .fontWeight(.bold)
                    .lineLimit(1)
                Text(verbatim: "@\(member.handle.description)")
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            
            Spacer()
        }
        .padding(.vertical, 4)
    }
    
    private func feedRow(_ feed: AppBskyFeedDefs.GeneratorView) -> some View {
        HStack(spacing: 12) {
            if let avatar = feed.avatar?.uriString(), let url = URL(string: avatar) {
                LazyImage(request: ImageRequestFactory.image(url, pointSize: CGSize(width: 40, height: 40), scale: displayScale)) { state in
                    if let image = state.image {
                        image.resizable().scaledToFill()
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.2))
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.2))
                    .frame(width: 40, height: 40)
                    .overlay(Image(systemName: "number").foregroundStyle(.accent))
            }
            
            VStack(alignment: .leading, spacing: 2) {
                Text(feed.displayName)
                    .appFont(AppTextRole.subheadline)
                    .fontWeight(.bold)
                    .lineLimit(1)
                if let creator = feed.creator.displayName {
                    Text("by \(creator)", comment: "Feed creator attribution in starter pack preview. Placeholder is the creator's display name.")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
    
    // MARK: - Unavailable View
    
    private func unavailableView(message: String) -> some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .appFont(size: 48, weight: .regular, relativeTo: .body)
                .foregroundStyle(.secondary)
            
            Text("Starter Pack Unavailable")
                .appFont(AppTextRole.title2)
                .fontWeight(.bold)
            
            Text(message)
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            
            VStack(spacing: Space.md) {
                Button {
                    Task {
                        await fetchStarterPack()
                    }
                } label: {
                    Text("Try Again", comment: "Button retrying loading a starter pack that failed to load.")
                }
                .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
                .accessibilityIdentifier("starterPack.retry")

                Button(action: signupWithoutPackAction) {
                    Text("Create an account without this starter pack")
                }
                .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
                
                Button("Back") {
                    handleDismiss()
                }
                .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
            }
            .padding(.horizontal, 32)
            .padding(.top, 12)
            
            Spacer()
        }
    }
    
    // MARK: - Actions
    
    private func handleDismiss() {
        if !appStateManager.lifecycle.isAuthenticated {
            StarterPackOnboardingManager.shared.clearPendingContext()
        }
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
    
    private func joinStarterPackAction() {
        guard let pack = starterPack else { return }
        let packName: String? = {
            if case .knownType(let recordValue) = pack.record,
               let starterpack = recordValue as? AppBskyGraphStarterpack,
               !starterpack.name.isEmpty {
                return starterpack.name
            }
            return nil
        }()
        
        let pending = StarterPackPendingContext(
            flowID: flowID,
            uri: pack.uri.uriString(),
            cid: pack.cid.string,
            name: packName,
            creatorDID: pack.creator.did.didString(),
            listUri: pack.list?.uri.uriString(),
            feedUris: pack.feeds?.map { $0.uri.uriString() }
        )
        StarterPackOnboardingManager.shared.setPendingContext(pending)
        logger.info("Saved pending starter pack context for join: \(pack.uri.uriString()) (flow: \(self.flowID.uuidString))")
        presentAuthFlow(.signup)
    }
    private func signinWithPackAction() {
        guard let pack = starterPack else { return }
        let packName: String? = {
            if case .knownType(let recordValue) = pack.record,
               let starterpack = recordValue as? AppBskyGraphStarterpack,
               !starterpack.name.isEmpty {
                return starterpack.name
            }
            return nil
        }()
        
        let pending = StarterPackPendingContext(
            flowID: flowID,
            uri: pack.uri.uriString(),
            cid: pack.cid.string,
            name: packName,
            creatorDID: pack.creator.did.didString(),
            listUri: pack.list?.uri.uriString(),
            feedUris: pack.feeds?.map { $0.uri.uriString() }
        )
        StarterPackOnboardingManager.shared.setPendingContext(pending)
        logger.info("Saved pending starter pack context for sign-in: \(pack.uri.uriString()) (flow: \(self.flowID.uuidString))")
        presentAuthFlow(.login)
    }

    private func signupWithoutPackAction() {
        StarterPackOnboardingManager.shared.clearPendingContext()
        logger.info("Cleared pending starter pack context; proceeding to standard signup")
        presentAuthFlow(.signup)
    }

    private func presentAuthFlow(_ target: PendingAuthSheet) {
        if acceptedAgreementVersion >= CommunityStandards.agreementVersion {
            activeSheet = .login(target)
        } else {
            activeSheet = .communityStandards(next: target)
        }
    }
    
    // MARK: - Data Fetching
    
    private func fetchStarterPack() async {
        isLoading = true
        errorMessage = nil
        
        do {
            let unauthClient = await ATProtoClient(baseURL: URL(string: "https://public.api.bsky.app")!)
            let params = AppBskyGraphGetStarterPack.Parameters(starterPack: starterPackURI)
            let (code, output) = try await unauthClient.app.bsky.graph.getStarterPack(input: params)
            
            guard code == 200, let packData = output else {
                await MainActor.run {
                    self.isLoading = false
                    self.errorMessage = String(
                        localized: "This starter pack is unavailable or may have been deleted.",
                        comment: "Error shown when a starter pack link cannot be found."
                    )
                    StarterPackOnboardingManager.shared.clearPendingContext()
                }
                return
            }
            
            var members: [AppBskyGraphDefs.ListItemView] = []
            var count = 0
            
            if let listUri = packData.starterPack.list?.uri {
                let listParams = AppBskyGraphGetList.Parameters(list: listUri, limit: 12, cursor: nil)
                let (listCode, listOutput) = try await unauthClient.app.bsky.graph.getList(input: listParams)
                if listCode == 200, let listData = listOutput {
                    members = listData.items
                    count = packData.starterPack.list?.listItemCount ?? listData.items.count
                }
            }
            
            await MainActor.run {
                self.starterPack = packData.starterPack
                self.sampledMembers = members
                self.totalMemberCount = count
                self.isLoading = false
            }
        } catch {
            await MainActor.run {
                self.logger.error("Failed to fetch starter pack: \(error)")
                self.errorMessage = String(
                    localized: "Couldn’t load this starter pack. Check your connection and try again.",
                    comment: "Error shown when loading a starter pack fails due to a network error."
                )
                self.isLoading = false
                StarterPackOnboardingManager.shared.clearPendingContext()
            }
        }
    }
}

private struct StarterPackLandingInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.navigationBarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

private struct StarterPackLandingSheetSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.frame(minWidth: 460, idealWidth: 520, minHeight: 540, idealHeight: 620)
        #else
        content
        #endif
    }
}
