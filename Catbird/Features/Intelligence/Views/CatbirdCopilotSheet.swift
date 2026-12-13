import CryptoKit
import OSLog
import SwiftUI
import PhotosUI
import Petrel
import CatbirdMLSCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct CatbirdCopilotSheet: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Environment(\.dismiss) private var dismiss

    let requestID: UUID?
    let context: CopilotContext
    let contextPreview: AskCatbirdContextPreview?
    /// Offered above the composer for the person to attach, as the inspector offers
    /// what the main pane shows.
    let offeredContext: CopilotContext?
    let initialConversation: CopilotConversation?
    let initialPrompt: String?
    let autoSend: Bool
    let seedTurns: [CopilotStoredTurn]
    let isInspector: Bool
    let onCloseInspector: (() -> Void)?
    let imageModerationSource: CopilotImageModerationSource?
    var onConfirmedAction: ((CopilotProposal) async throws -> Void)?
    var onDedicatedAction: ((CopilotProposal) -> Void)?

    @State private var activeContext: CopilotContext
    @State private var activeContextPreview: AskCatbirdContextPreview?
    @State private var dismissedOfferContext: CopilotContext?
    @State private var loadedSessionKey: LoadedSessionKey?
    @State private var conversationID: UUID = UUID()
    @State private var conversationAccountDID: String = ""
    @State private var turns: [CopilotStoredTurn] = []
    @State private var prompt: String = ""
    @State private var composerFocusRequestID: Int = 0
    @State private var isResponding: Bool = false
    @State private var activeStreamTask: Task<Void, Never>?
    @State private var streamingUserTurnID: UUID?
    @State private var streamingAssistantTurnID: UUID?
    @State private var activeToolActivities: [CopilotToolActivity] = []
    @State private var activeSubmittedPrompt: String?
    @State private var activeSubmittedImageIDs: [String] = []
    @State private var activeSubmittedLocalImages: [AskCatbirdLocalImage] = []
    @State private var lastRecoveryState: CopilotTurnRecoveryState?
    @State private var isExecutingProposal: Bool = false
    @State private var errorMessage: String?
    @State private var contextTrimmedNotice: String?
    @State private var routePreferenceRevision: Int = 0
    @State private var cloudStatus: CopilotCloudStatus?
    @State private var cloudStatusTask: Task<CopilotCloudStatus, Never>?
    @State private var threadHydrationTask: Task<Void, Never>?
    @State private var photoLoadTask: Task<Void, Never>?
    @State private var hydratedThreadPost: AppBskyFeedDefs.PostView?
    @State private var splitVisibility: NavigationSplitViewVisibility = .detailOnly
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .detail
    @State private var showingInspectorHistory: Bool = false
    @State private var historyRefreshToken: Int = 0
    @State private var addToListTarget: AddToListTarget?
    @State private var editingSmartFilterRule: FeedFilterRule?
    @State private var exactContextConversations: [CopilotConversation] = []
    @State private var navigationPath = NavigationPath()
    @State private var selectedTab: Int = 0
    @State private var successMessage: String?
    @State private var undoableProposal: (
        proposal: CopilotProposal,
        targetInfo: CopilotProposalTargetInfo?,
        verifiedTargets: Set<String>,
        turnID: UUID
    )?
    @State private var manuallyRemovedImageIDs: Set<String> = []
    @State private var localImages: [AskCatbirdLocalImage] = []
    @State private var showingPhotoPicker: Bool = false
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var imageRevealSession = CopilotImageRevealSession()
    @State private var historySession = AskCatbirdHistorySession()
    @State private var isComposerFocused: Bool = false
    private var availabilityStatus: CopilotAvailability.Status { CopilotAvailability.status }
    private var unavailableMessage: String? { CopilotAvailability.unavailableMessage }

    init(
        requestID: UUID? = nil,
        context: CopilotContext,
        contextPreview: AskCatbirdContextPreview? = nil,
        offeredContext: CopilotContext? = nil,
        initialConversation: CopilotConversation? = nil,
        initialPrompt: String? = nil,
        autoSend: Bool = false,
        seedTurns: [CopilotStoredTurn] = [],
        isInspector: Bool = false,
        onCloseInspector: (() -> Void)? = nil,
        imageModerationSource: CopilotImageModerationSource? = nil,
        onConfirmedAction: ((CopilotProposal) async throws -> Void)? = nil,
        onDedicatedAction: ((CopilotProposal) -> Void)? = nil
    ) {
        self.requestID = requestID
        self.context = context
        self.contextPreview = contextPreview
        self.offeredContext = offeredContext
        self.initialConversation = initialConversation
        self.initialPrompt = initialPrompt
        self.autoSend = autoSend
        self.seedTurns = seedTurns
        self.isInspector = isInspector
        self.onCloseInspector = onCloseInspector
        self.imageModerationSource = imageModerationSource
        self.onConfirmedAction = onConfirmedAction
        self.onDedicatedAction = onDedicatedAction
        self._activeContext = State(initialValue: initialConversation?.context ?? context)
        self._activeContextPreview = State(initialValue: initialConversation == nil ? contextPreview : nil)
        let prefill = autoSend ? "" : (initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        self._prompt = State(initialValue: prefill)
    }

    private var usesLiquidGlassSheetSurface: Bool {
        guard !isInspector, !theme.isTrueBlack, !reduceTransparency else { return false }
        if #available(iOS 26.0, macOS 26.0, *) {
            return true
        }
        return false
    }

    private var canExpandPostToThread: Bool {
        AskCatbirdHostCallbackPolicy.threadAnchorURI(for: activeContext) != nil
    }

    private var visibleInspectorOffer: (context: CopilotContext, preview: AskCatbirdContextPreview?)? {
        let inspectorOffer = isInspector ? sceneContext.inspectorOfferedContext : nil
        let requestOffer = offeredContext.map { (context: $0, preview: AskCatbirdContextPreview?.none) }
        guard let offered = inspectorOffer ?? requestOffer,
              offered.context != .general,
              !offered.context.matchesHistoryContext(activeContext),
              dismissedOfferContext != offered.context else {
            return nil
        }
        return offered
    }

    private var hasUnresolvedProposal: Bool {
        turns.contains { $0.proposal != nil }
    }

    /// The model the next turn uses. Private Cloud Compute is the default when selectable;
    /// explicit On Device preferences persist per account.
    private var effectiveRoute: CopilotModelRoute {
        _ = routePreferenceRevision
        return CopilotRoutePreference().resolvedRoute(for: conversationAccountDID, cloudStatus: cloudStatus)
    }

    /// Whether the quota notice is on screen, so error actions do not repeat its controls.
    private var isQuotaNoticeVisible: Bool {
        guard effectiveRoute == .privateCloudCompute, let cloudStatus else { return false }
        return cloudStatus.quota != .available
    }

    private var routeSelection: Binding<CopilotModelRoute> {
        Binding(
            get: { effectiveRoute },
            set: { newRoute in
                guard newRoute == .onDevice || cloudStatus?.isSelectable == true else { return }
                CopilotRoutePreference().setRoute(newRoute, for: conversationAccountDID)
                routePreferenceRevision &+= 1
            }
        )
    }

    private var upgradeableTurnID: UUID? {
        guard !isResponding, !hasUnresolvedProposal, cloudStatus?.isSelectable == true else { return nil }
        guard let assistantIndex = turns.lastIndex(where: { $0.role == .assistant }),
              assistantIndex > 0 else { return nil }
        let assistantTurn = turns[assistantIndex]
        guard assistantTurn.id != streamingAssistantTurnID,
              !assistantTurn.text.isEmpty,
              assistantTurn.route == .onDevice,
              assistantTurn.effectiveRouteFallbackReason != .pccSafetyFilter else { return nil }
        let userTurn = turns[assistantIndex - 1]
        guard userTurn.role == .user,
              (userTurn.localImageCount ?? 0) == 0,
              !userTurn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return assistantTurn.id
    }

    private var latestFollowUpSuggestions: [String] {
        guard !isResponding, !hasUnresolvedProposal else { return [] }
        guard let assistantIndex = turns.lastIndex(where: { $0.role == .assistant }),
              assistantIndex > 0 else { return [] }
        let assistantTurn = turns[assistantIndex]
        guard assistantTurn.id != streamingAssistantTurnID,
              !assistantTurn.text.isEmpty else { return [] }
        let userTurn = turns[assistantIndex - 1]
        guard userTurn.role == .user else { return [] }
        let skill = CopilotTurnPlan.make(prompt: userTurn.text, context: activeContext).skill
        return AskCatbirdFollowUpPlanner.suggestions(
            context: activeContext,
            skill: skill,
            sources: assistantTurn.sources ?? [],
            entities: assistantTurn.entities ?? [],
            hasProposal: assistantTurn.proposal != nil
        )
    }

    @MainActor
    private func startCloudStatusRefresh() {
        cloudStatusTask?.cancel()
        let task = Task { await CopilotCloudStatus.current() }
        cloudStatusTask = task
        Task { @MainActor in
            let status = await task.value
            guard !Task.isCancelled, cloudStatusTask == task else { return }
            cloudStatus = status
            cloudStatusTask = nil
        }
    }

    @MainActor
    private func refreshCloudStatus() async {
        cloudStatusTask?.cancel()
        let task = Task { await CopilotCloudStatus.current() }
        cloudStatusTask = task
        let status = await task.value
        guard !Task.isCancelled else { return }
        cloudStatus = status
        if cloudStatusTask == task {
            cloudStatusTask = nil
        }
    }

    var body: some View {
        Group {
            if isInspector {
                NavigationStack(path: $navigationPath) {
                    copilotConversationView
                        .navigationDestination(isPresented: $showingInspectorHistory) {
                            conversationListView(dismissesToDetail: true)
                                .navigationTitle("Conversations")
                                .platformInlineNavigationTitle()
                        }
                }
            } else {
                NavigationSplitView(
                    columnVisibility: $splitVisibility,
                    preferredCompactColumn: $preferredCompactColumn
                ) {
                    conversationListView(dismissesToDetail: true)
                        .navigationTitle("Conversations")
                        .navigationSplitViewColumnWidth(min: 260, ideal: 290, max: 340)
                } detail: {
                    NavigationStack(path: $navigationPath) {
                        copilotConversationView
                    }
                }
            }
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $photoPickerItems,
            maxSelectionCount: remainingPhotoPickerSlots,
            matching: .images
        )
        .onChange(of: photoPickerItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            photoPickerItems = []
            startLoadingPickedPhotos(newItems)
        }
        .task(id: ContextIdentity(accountDID: appState.userDID, context: context,
            requestID: requestID,
            clientID: appState.atProtoClient.map(ObjectIdentifier.init))) {
            refreshAvailability()
            let did = appState.userDID
            let sessionKey = LoadedSessionKey(accountDID: did, context: context, requestID: requestID)
            let isSameSession = loadedSessionKey == sessionKey && conversationAccountDID == did

            if !isSameSession {
                loadedSessionKey = sessionKey
                stopGeneration(restorePrompt: false, preservePartial: false)
                threadHydrationTask?.cancel()
                threadHydrationTask = nil
                photoLoadTask?.cancel()
                photoLoadTask = nil
                hydratedThreadPost = nil
                prompt = ""
                manuallyRemovedImageIDs = []
                localImages = []
                lastRecoveryState = nil
                dismissedOfferContext = nil
                conversationAccountDID = did
                routePreferenceRevision &+= 1
                startCloudStatusRefresh()
                isExecutingProposal = false
                exactContextConversations = []
                errorMessage = nil
                successMessage = nil
                undoableProposal = nil
                contextTrimmedNotice = nil

                let trimmedInitialPrompt = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !seedTurns.isEmpty {
                    activeContext = context
                    activeContextPreview = contextPreview
                    conversationID = UUID()
                    turns = seedTurns
                    historySession.activate(accountDID: did, context: activeContext, conversationID: conversationID)
                    await persistCurrentConversation()
                    composerFocusRequestID &+= 1
                } else if let initialConversation, initialConversation.accountDID == did {
                    activeContext = initialConversation.context
                    activeContextPreview = initialConversation.context == context ? contextPreview : nil
                    conversationID = initialConversation.id
                    turns = initialConversation.turns
                    historySession.activate(accountDID: did, context: activeContext, conversationID: conversationID)
                } else if !trimmedInitialPrompt.isEmpty {
                    activeContext = context
                    activeContextPreview = contextPreview
                    conversationID = UUID()
                    turns = []
                    historySession.activate(accountDID: did, context: activeContext, conversationID: conversationID)
                    if autoSend {
                        await send(promptText: trimmedInitialPrompt)
                    } else {
                        prompt = trimmedInitialPrompt
                        await loadInitialConversation(for: did)
                        // Re-apply prefill if loading prior conversation history cleared the draft field.
                        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            prompt = trimmedInitialPrompt
                        }
                        composerFocusRequestID &+= 1
                    }
                } else {
                    activeContext = context
                    activeContextPreview = contextPreview
                    conversationID = UUID()
                    turns = []
                    historySession.activate(accountDID: did, context: activeContext, conversationID: conversationID)
                    if activeContext != .general {
                        await loadInitialConversation(for: did)
                    }
                }

                startThreadHydrationIfNeeded(for: activeContext, accountDID: did)
            }

            if #available(iOS 26.0, macOS 26.0, *) {
                await appState.blueskyAgent.prewarm(client: appState.atProtoClient)
            }
        }
        .onChange(of: imageModerationSnapshot) { _, _ in
            hideImages()
        }
        .onDisappear {
            cloudStatusTask?.cancel()
            cloudStatusTask = nil
            threadHydrationTask?.cancel()
            threadHydrationTask = nil
            photoLoadTask?.cancel()
            photoLoadTask = nil
            localImages = []
            imageRevealSession.hide()
            historySession.invalidate()
            stopGeneration(restorePrompt: false, preservePartial: false)
        }
        .sheet(item: $addToListTarget) { target in
            AddToListSheet(
                userDID: target.did,
                userHandle: target.handle,
                userDisplayName: target.displayName
            )
            .applyAppStateEnvironment(appState)
        }
        .sheet(item: $editingSmartFilterRule) { rule in
            SmartFilterEditorSheet(
                targetActorDID: rule.targetActorDID,
                actorName: smartFilterActorName(for: rule),
                existingRule: rule
            )
            .applyAppStateEnvironment(appState)
        }
    }

    private func conversationListView(dismissesToDetail: Bool) -> some View {
        AskCatbirdConversationListView(
            accountDID: conversationAccountDID,
            activeConversationID: turns.isEmpty ? nil : conversationID,
            refreshToken: historyRefreshToken,
            usesLiquidGlassSurface: usesLiquidGlassSheetSurface,
            loadSummaries: { filter in
                try await fetchHistorySummaries(filter: filter)
            },
            onSelect: { selectedID in
                if dismissesToDetail {
                    navigateToConversationDetail()
                }
                Task { await openHistoryConversation(id: selectedID) }
            },
            onNewChat: {
                startNewChat()
                if dismissesToDetail {
                    navigateToConversationDetail()
                }
            },
            onDelete: { deletedID in
                await deleteHistoryConversation(id: deletedID)
            },
            onClearAll: {
                await clearAllHistory()
            }
        )
    }

    private var isCompactHorizontalLayout: Bool {
        #if os(macOS)
        return false
        #else
        return horizontalSizeClass == .compact
        #endif
    }

    private func navigateToConversationDetail() {
        if isInspector {
            showingInspectorHistory = false
        } else {
            preferredCompactColumn = .detail
            if isCompactHorizontalLayout {
                splitVisibility = .detailOnly
            }
        }
    }

    private var copilotConversationView: some View {
        AskCatbirdTranscript(
            context: activeContext,
            contextPreview: activeContextPreview,
            concealsContextAvatar: concealsContextAvatar,
            allowsUnverifiedEvidenceAvatar: allowsUnverifiedEvidenceAvatar,
            expectedAccountDID: conversationAccountDID,
            turns: turns,
            permittedImageCandidates: permittedImageCandidates,
            streamingTurnID: streamingAssistantTurnID,
            liveActivities: activeToolActivities,
            unavailableMessage: unavailableMessage,
            availabilityStatus: availabilityStatus,
            onOpenSettings: openSystemSettings,
            hasActiveError: errorMessage != nil,
            upgradeableTurnID: upgradeableTurnID,
            latestFollowUpSuggestions: latestFollowUpSuggestions,
            onRetry: refreshAvailability,
            onSuggestion: { suggestion in
                prompt = suggestion
                composerFocusRequestID &+= 1
            },
            onStarter: handleStarter,
            onSource: routeSource,
            onOpenEntity: routeEntity,
            onReplyPost: { postView in
                sceneContext.presentPostComposer(parentPost: postView)
                if !isInspector {
                    dismiss()
                }
            },
            onEntityError: { message in errorMessage = message },
            onCopy: copyAnswerText,
            onQuoteInPost: quoteAnswerInNewPost,
            onUpgradeToPCC: { Task { await upgradeLatestTurnToPCC() } },
            onFollowUp: { followUp in
                PlatformHaptics.selection()
                Task { await send(promptText: followUp) }
            },
            onExpandToThread: canExpandPostToThread ? expandActivePostToThread : nil,
            isComposerFocused: isComposerFocused
        ) { turn in
            if let proposal = turn.proposal {
                proposalCard(proposal: proposal, targetInfo: turn.proposalTargetInfo, forTurnID: turn.id)
            }
        }
        .modifier(AskCatbirdSheetSurfaceModifier(usesLiquidGlassSurface: usesLiquidGlassSheetSurface))
        .modifier(AskCatbirdEdgeBar(edge: .top) {
            if activeContext != .general && !turns.isEmpty {
                AskCatbirdPinnedContextBar(
                    context: activeContext,
                    canExpandToThread: canExpandPostToThread,
                    onExpandToThread: expandActivePostToThread,
                    onClearContext: clearContextToGeneral
                )
            }
        })
        .modifier(AskCatbirdEdgeBar(edge: .bottom) {
            floatingBottomChrome
        })
        .modifier(AskCatbirdURLRouting(onOpenURL: handleCopilotURL))
        .navigationTitle("Ask Catbird")
        .platformInlineNavigationTitle()
        .navigationDestination(for: NavigationDestination.self) { destination in
            NavigationHandler.viewForDestination(
                destination,
                path: $navigationPath,
                appState: appState,
                selectedTab: $selectedTab
            )
        }
        .toolbar {
            if isInspector {
                ToolbarItem(placement: .navigation) {
                    Button {
                        showingInspectorHistory = true
                    } label: {
                        Image(systemName: "sidebar.leading")
                    }
                    .accessibilityLabel("Conversations")
                    .accessibilityIdentifier("ask-catbird-history")
                }
            }

            if !turns.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        startNewChat()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New Chat")
                    .accessibilityIdentifier("ask-catbird-new-chat")
                }
            }

            ToolbarItem(placement: .primaryAction) {
                AskCatbirdOptionsMenu(
                    route: routeSelection,
                    cloudStatus: cloudStatus,
                    isResponding: isResponding,
                    canStartNewChat: !turns.isEmpty,
                    canClearContext: activeContext != .general,
                    onNewChat: startNewChat,
                    onClearContext: clearContextToGeneral
                )
            }

            if isInspector, let onCloseInspector {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: onCloseInspector) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close Ask Catbird")
                    .accessibilityIdentifier("ask-catbird-close-inspector")
                }
            }
        }
    }

    @ViewBuilder
    private var floatingBottomChrome: some View {
        VStack(spacing: Space.xs) {
            if let contextTrimmedNotice {
                noticeBanner(text: contextTrimmedNotice, icon: "info.circle", tone: .info) {
                    self.contextTrimmedNotice = nil
                }
            }

            if let successMessage {
                AskCatbirdNotice(
                    text: successMessage,
                    icon: "checkmark.circle.fill",
                    tone: .success,
                    onDismiss: {
                        self.successMessage = nil
                        self.undoableProposal = nil
                    },
                    actions: {
                        if undoableProposal != nil {
                            Button(String(localized: "Undo", comment: "Undo button on Ask Catbird completed action notice")) {
                                Task { await undoLastProposal() }
                            }
                            .buttonStyle(.catbird(.tonal, size: .sm))
                            .disabled(isExecutingProposal || isResponding)
                        }
                    }
                )
            }

            if let errorMessage {
                AskCatbirdNotice(
                    text: errorMessage,
                    icon: "exclamationmark.triangle.fill",
                    tone: .danger,
                    onDismiss: {
                        self.errorMessage = nil
                        self.lastRecoveryState = nil
                    },
                    actions: {
                        if let recovery = lastRecoveryState, recovery.canRetry {
                            HStack(spacing: Space.sm) {
                                // A quota error would only repeat on the same route.
                                if !recovery.isQuotaReached {
                                    Button("Try Again") {
                                        Task {
                                            await send(
                                                promptText: recovery.submittedPrompt,
                                                overrideImageIDs: recovery.selectedImageIDs.isEmpty ? nil : recovery.selectedImageIDs
                                            )
                                        }
                                    }
                                    .buttonStyle(.catbird(.tonal, size: .sm))
                                    .disabled(isResponding)
                                }

                                // The quota notice below already offers this when it is showing.
                                if recovery.isQuotaReached, cloudStatus?.canRequestMoreQuota == true,
                                   !isQuotaNoticeVisible {
                                    Button("Request More") {
                                        CopilotCloudStatus.showLimitIncreaseSuggestion()
                                        Task { await refreshCloudStatus() }
                                    }
                                    .buttonStyle(.catbird(.quiet, size: .sm))
                                    .disabled(isResponding)
                                }

                                if recovery.canRetryOnDevice {
                                    Button(recovery.isQuotaReached ? "Continue On Device" : "Retry On Device") {
                                        Task {
                                            await send(
                                                promptText: recovery.submittedPrompt,
                                                routeOverride: .onDevice,
                                                overrideImageIDs: recovery.selectedImageIDs.isEmpty ? nil : recovery.selectedImageIDs
                                            )
                                        }
                                    }
                                    .buttonStyle(.catbird(.quiet, size: .sm))
                                    .disabled(isResponding)
                                }
                            }
                        }
                    }
                )
            }

            if isQuotaNoticeVisible, let cloudStatus {
                AskCatbirdQuotaNotice(
                    quota: cloudStatus.quota,
                    canRequestMore: cloudStatus.canRequestMoreQuota,
                    onSwitchToDevice: { routeSelection.wrappedValue = .onDevice },
                    onRequestMore: {
                        CopilotCloudStatus.showLimitIncreaseSuggestion()
                        Task { await refreshCloudStatus() }
                    }
                )
            }

            if !activeContext.imageCandidates.isEmpty {
                CopilotImageModerationNotice(
                    snapshot: imageModerationSnapshot,
                    reveal: effectiveImageReveal,
                    onReveal: revealImages,
                    onHide: hideImages
                )
            }

            if let offer = visibleInspectorOffer {
                AskCatbirdInspectorContextOfferBar(
                    offeredContext: offer.context,
                    onSwitchContext: {
                        switchContext(to: offer.context, preview: offer.preview)
                    },
                    onDismiss: {
                        dismissedOfferContext = offer.context
                    }
                )
            }

            AskCatbirdComposer(
                text: $prompt,
                attachedCandidates: attachedCandidates,
                reattachableCandidates: reattachableCandidates,
                localImages: displayedLocalImages,
                maxImages: maxImagesForCurrentRoute,
                focusRequestID: composerFocusRequestID,
                isResponding: isResponding,
                isDisabled: unavailableMessage != nil || isExecutingProposal,
                hasUnresolvedProposal: hasUnresolvedProposal,
                onRemoveCandidate: { id in
                    manuallyRemovedImageIDs.insert(id)
                },
                onReattachCandidate: { id in
                    manuallyRemovedImageIDs.remove(id)
                },
                onRemoveLocalImage: { id in
                    localImages.removeAll { $0.id == id }
                },
                onPickPhotos: {
                    showingPhotoPicker = true
                },
                onSend: { Task { await send(promptText: prompt) } },
                onStop: { stopGeneration(restorePrompt: true, preservePartial: true) },
                onFocusChanged: { isComposerFocused = $0 }
            )
        }
    }

    @MainActor
    private var hydratedThreadModerationSource: CopilotImageModerationSource? {
        guard case .thread(let anchorURI, _) = activeContext,
              let post = hydratedThreadPost,
              post.uri.uriString() == anchorURI else { return nil }
        let capturedAppState = appState
        let ageRevision = capturedAppState.ageAccess.revision
        return CopilotImageModerationSource { context, accountDID in
            let manager = AppStateManager.shared
            guard manager.lifecycle.appState === capturedAppState,
                  !capturedAppState.isTransitioningAccounts,
                  accountDID == capturedAppState.userDID,
                  capturedAppState.ageAccess.revision == ageRevision,
                  capturedAppState.ageAccess.allows(.generalContent) else { return nil }
            return CopilotImageModerationSnapshot.make(
                context: context,
                accountDID: accountDID,
                accountRevision: manager.settingsAccountContextRevision,
                clientID: capturedAppState.atProtoClient.map(ObjectIdentifier.init),
                post: post,
                policy: capturedAppState.moderationPolicy,
                revealedFilter: nil
            )
        }
    }

    @MainActor
    private var effectiveImageModerationSource: CopilotImageModerationSource? {
        AskCatbirdImageModerationResolution.compose(
            hostSource: imageModerationSource,
            permitsHostSource: AskCatbirdHostCallbackPolicy.permitsHostCallback(
                initialContext: context,
                activeContext: activeContext
            ),
            fallbackSource: hydratedThreadModerationSource
        )
    }

    @MainActor
    private var imageModerationSnapshot: CopilotImageModerationSnapshot? {
        effectiveImageModerationSource?.read(activeContext, appState.userDID)
    }

    private var concealsContextAvatar: Bool {
        guard let snapshot = imageModerationSnapshot else { return false }
        return snapshot.presentation.concealsAvatar || !snapshot.rowVisible
    }

    private var allowsUnverifiedEvidenceAvatar: Bool {
        imageModerationSnapshot != nil
    }

    private var effectiveImageReveal: ModerationRevealState {
        imageRevealSession.reveal(for: imageModerationSnapshot)
    }

    private var maxImagesForCurrentRoute: Int {
        CopilotImageSupport.maxImages(for: effectiveRoute)
    }

    private var displayedLocalImages: [AskCatbirdLocalImage] {
        Array(localImages.prefix(maxImagesForCurrentRoute))
    }

    private var permittedImageCandidates: [CopilotImageCandidate] {
        imageModerationSnapshot?.permittedCandidates(reveal: effectiveImageReveal) ?? []
    }

    private var attachedCandidateIDs: [String] {
        CopilotImageAutoAttachPolicy.autoAttachedImageIDs(
            candidates: activeContext.imageCandidates,
            moderationSnapshot: imageModerationSnapshot,
            revealSession: imageRevealSession,
            route: effectiveRoute,
            manuallyRemovedIDs: manuallyRemovedImageIDs,
            localImageCount: displayedLocalImages.count
        )
    }

    private var attachedCandidates: [CopilotImageCandidate] {
        let attachedSet = Set(attachedCandidateIDs)
        return permittedImageCandidates.filter { attachedSet.contains($0.id) }
    }

    private var reattachableCandidates: [CopilotImageCandidate] {
        permittedImageCandidates.filter { manuallyRemovedImageIDs.contains($0.id) }
    }

    private var remainingPhotoPickerSlots: Int {
        max(1, maxImagesForCurrentRoute - attachedCandidateIDs.count - displayedLocalImages.count)
    }

    private func revealImages() {
        guard let snapshot = imageModerationSnapshot, snapshot.rowVisible,
              !snapshot.imageUI.noOverride else { return }
        imageRevealSession.show(snapshot)
    }

    private func hideImages() {
        imageRevealSession.hide()
        if turns.contains(where: { $0.id == streamingUserTurnID && !$0.attachedImageIDs.isEmpty }) {
            stopGeneration(restorePrompt: false, preservePartial: false)
        }
    }

    @MainActor
    private func startLoadingPickedPhotos(_ items: [PhotosPickerItem]) {
        photoLoadTask?.cancel()
        let expectedDID = conversationAccountDID
        let expectedConversationID = conversationID
        let expectedContext = activeContext
        let availableSlots = max(0, maxImagesForCurrentRoute - attachedCandidateIDs.count - displayedLocalImages.count)
        guard availableSlots > 0,
              !expectedDID.isEmpty,
              appState.userDID == expectedDID,
              !appState.isTransitioningAccounts,
              appState.ageAccess.allows(.generalContent) else { return }

        let itemsToLoad = Array(items.prefix(availableSlots))
        let startIndex = localImages.count
        photoLoadTask = Task { @MainActor in
            var loaded: [AskCatbirdLocalImage] = []
            for (offset, item) in itemsToLoad.enumerated() {
                guard !Task.isCancelled,
                      appState.userDID == expectedDID,
                      !appState.isTransitioningAccounts,
                      appState.ageAccess.allows(.generalContent),
                      conversationID == expectedConversationID,
                      activeContext.matchesHistoryContext(expectedContext) else { return }
                guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                let decoded: CGImage? = await Task.detached(priority: .userInitiated) {
                    AskCatbirdLocalImageLoader.decodeThumbnail(from: data)
                }.value
                guard let resized = decoded else { continue }
                let index = startIndex + offset + 1
                loaded.append(
                    AskCatbirdLocalImage(
                        cgImage: resized,
                        label: String(localized: "Photo \(index)", comment: "Label for a user-picked photo attached in Ask Catbird.")
                    )
                )
            }
            guard !Task.isCancelled,
                  appState.userDID == expectedDID,
                  !appState.isTransitioningAccounts,
                  appState.ageAccess.allows(.generalContent),
                  conversationID == expectedConversationID,
                  activeContext.matchesHistoryContext(expectedContext) else { return }
            let remaining = max(0, maxImagesForCurrentRoute - attachedCandidateIDs.count - displayedLocalImages.count)
            guard remaining > 0 else { return }
            localImages.append(contentsOf: loaded.prefix(remaining))
        }
    }

    @MainActor
    private func startThreadHydrationIfNeeded(for targetContext: CopilotContext, accountDID: String) {
        threadHydrationTask?.cancel()
        threadHydrationTask = nil
        guard case .thread(let anchorURI, let existingEvidence) = targetContext else { return }
        if let existingEvidence {
            if activeContextPreview == nil {
                activeContextPreview = Self.makeThreadPreview(
                    from: existingEvidence.selectedPost,
                    allowsUnverifiedAvatar: allowsUnverifiedEvidenceAvatar && !concealsContextAvatar
                )
            }
            if imageModerationSnapshot != nil {
                return
            }
        }
        guard !accountDID.isEmpty,
              appState.userDID == accountDID,
              !appState.isTransitioningAccounts,
              appState.ageAccess.allows(.generalContent),
              let client = appState.atProtoClient,
              let atURI = try? ATProtocolURI(uriString: anchorURI) else { return }
        let expectedClientID = ObjectIdentifier(client)

        threadHydrationTask = Task { @MainActor in
            guard let (code, output) = try? await client.app.bsky.feed.getPosts(input: .init(uris: [atURI])),
                  !Task.isCancelled,
                  (200...299).contains(code),
                  let post = output?.posts.first(where: { $0.uri.uriString() == anchorURI }),
                  appState.userDID == accountDID,
                  !appState.isTransitioningAccounts,
                  appState.atProtoClient.map(ObjectIdentifier.init) == expectedClientID,
                  appState.ageAccess.allows(.generalContent),
                  activeContext.matchesHistoryContext(.thread(anchorURI: anchorURI)) else {
                return
            }

            let builtEvidence = CopilotPostEvidenceBuilder.build(post)
            let preview = Self.makeThreadPreview(
                from: post,
                evidencePost: builtEvidence.selectedPost,
                policy: appState.moderationPolicy
            )
            if activeContextPreview == nil || activeContextPreview?.avatarURL != preview.avatarURL {
                activeContextPreview = preview
            }
            hydratedThreadPost = post

            if !isResponding,
               case .thread(let currentAnchor, let currentEvidence) = activeContext,
               currentAnchor == anchorURI,
               currentEvidence != builtEvidence {
                let upgraded = CopilotContext.thread(anchorURI: anchorURI, evidence: builtEvidence)
                activeContext = upgraded
                historySession.activate(
                    accountDID: conversationAccountDID,
                    context: upgraded,
                    conversationID: conversationID
                )
            }
        }
    }

    private static func makeThreadPreview(
        from post: AppBskyFeedDefs.PostView,
        evidencePost: CopilotPostEvidence.Post,
        policy: ModerationPolicy
    ) -> AskCatbirdContextPreview {
        let permittedAvatar = AskCatbirdThreadDigestPolicy.permittedPreviewAvatarURL(
            authorDID: post.author.did.didString(),
            authorLabels: post.author.labels,
            candidateURL: post.author.finalAvatarURL(),
            policy: policy
        )
        return AskCatbirdContextPreview(
            avatarURL: permittedAvatar,
            subtitle: evidencePost.authorHandle.map { "@\($0)" } ?? evidencePost.authorName,
            excerpt: evidencePost.text.flatMap { $0.isEmpty ? nil : $0 },
            countLabel: post.replyCount.flatMap { count in
                count > 0 ? String(localized: "\(count) replies", comment: "Reply count in Ask Catbird thread context header.") : nil
            }
        )
    }

    private static func makeThreadPreview(
        from post: CopilotPostEvidence.Post,
        allowsUnverifiedAvatar: Bool = false,
        replyCount: Int? = nil
    ) -> AskCatbirdContextPreview {
        AskCatbirdContextPreview(
            avatarURL: allowsUnverifiedAvatar ? post.authorAvatarURL : nil,
            subtitle: post.authorHandle.map { "@\($0)" } ?? post.authorName,
            excerpt: post.text.flatMap { $0.isEmpty ? nil : $0 },
            countLabel: replyCount.flatMap { count in
                count > 0 ? String(localized: "\(count) replies", comment: "Reply count in Ask Catbird thread context header.") : nil
            }
        )
    }

    private struct ContextIdentity: Hashable {
        let accountDID: String
        let context: CopilotContext
        let requestID: UUID?
        let clientID: ObjectIdentifier?
    }

    private struct LoadedSessionKey: Equatable {
        let accountDID: String
        let context: CopilotContext
        let requestID: UUID?
    }

    private struct AddToListTarget: Identifiable {
        let id = UUID()
        let did: String
        let handle: String
        let displayName: String?
    }

    private func refreshAvailability() {
        CopilotAvailability.refresh()
    }

    private func openSystemSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #elseif os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    // MARK: - Sources & Proposals

    private func proposalCard(
        proposal: CopilotProposal,
        targetInfo: CopilotProposalTargetInfo?,
        forTurnID turnID: UUID
    ) -> some View {
        AskCatbirdProposalCard(
            proposal: proposal,
            targetInfo: targetInfo,
            confirmation: CopilotProposalCoordinator.confirmationText(
                for: proposal,
                context: activeContext,
                targetInfo: targetInfo
            ),
            isDisabled: isExecutingProposal || isResponding,
            onConfirm: {
                if proposal.disposition == .dedicatedFlow {
                    Task { await continueDedicatedProposal(proposal, targetInfo: targetInfo, turnID: turnID) }
                } else {
                    Task { await confirmProposal(proposal, targetInfo: targetInfo, turnID: turnID) }
                }
            },
            onCopyDraft: { draft in
                PlatformApplication.copyToClipboard(draft)
                PlatformHaptics.selection()
                appState.toastManager.show(ToastItem(message: "Copied draft", icon: "doc.on.doc"))
            },
            onEditSmartFilter: IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled
                ? { rule in editingSmartFilterRule = rule }
                : nil,
            onCancel: { cancelProposal(turnID: turnID) }
        )
    }

    private func smartFilterActorName(for rule: FeedFilterRule) -> String {
        if let info = turns.last(where: { $0.proposalTargetInfo?.targetID == rule.targetActorDID })?.proposalTargetInfo {
            return info.displayName
        }
        if let entity = turns.flatMap({ $0.entities ?? [] }).first(where: { $0.id == rule.targetActorDID }) {
            return entity.title
        }
        return String(localized: "this account", comment: "Fallback account name when editing a Smart Filter.")
    }

    private func verifiedTargets(forTurnID turnID: UUID) -> Set<String> {
        var ids = Set<String>()
        if let turn = turns.first(where: { $0.id == turnID }) {
            if let provenance = turn.proposalTargetInfo?.provenanceIDs {
                ids.formUnion(provenance)
            }
            if let turnEntities = turn.entities {
                ids.formUnion(turnEntities.map(\.id))
            }
        }
        for turn in turns {
            if let provenance = turn.proposalTargetInfo?.provenanceIDs {
                ids.formUnion(provenance)
            }
            if let turnEntities = turn.entities {
                ids.formUnion(turnEntities.map(\.id))
            }
        }
        return ids
    }

    @MainActor
    private func routeEntity(_ entity: CopilotEntity) {
        switch entity.kind {
        case .profile:
            navigationPath.append(NavigationDestination.profile(entity.id))
        case .post:
            if let atURI = try? ATProtocolURI(uriString: entity.id) {
                navigationPath.append(NavigationDestination.post(atURI))
            }
        case .feed:
            if let atURI = try? ATProtocolURI(uriString: entity.id) {
                navigationPath.append(NavigationDestination.feed(atURI))
            }
        case .list:
            if let atURI = try? ATProtocolURI(uriString: entity.id) {
                navigationPath.append(NavigationDestination.list(atURI))
            }
        case .starterPack:
            if let atURI = try? ATProtocolURI(uriString: entity.id) {
                navigationPath.append(NavigationDestination.starterPack(atURI))
            }
        }
    }

    private func noticeBanner(text: String, icon: String, tone: CatbirdNoticeTone, onDismiss: @escaping () -> Void) -> some View {
        AskCatbirdNotice(text: text, icon: icon, tone: tone, onDismiss: onDismiss)
    }

    private func handleStarter(_ starter: AskCatbirdStarterPrompt) {
        if starter.sendsImmediately {
            PlatformHaptics.selection()
            Task { await send(promptText: starter.text) }
        } else {
            prompt = starter.text
            composerFocusRequestID &+= 1
        }
    }

    private func copyAnswerText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        PlatformApplication.copyToClipboard(trimmed)
        PlatformHaptics.selection()
        appState.toastManager.show(ToastItem(message: "Copied answer", icon: "doc.on.doc"))
    }

    private func clearContextToGeneral() {
        switchContext(to: .general, preview: nil)
    }

    private func expandActivePostToThread() {
        guard case .post(let postURI, _, _, let text, let evidence) = activeContext,
              let targetURI = AskCatbirdHostCallbackPolicy.threadAnchorURI(for: activeContext) else { return }
        let matchingEvidence = targetURI == postURI ? evidence : nil
        let allowAvatar = allowsUnverifiedEvidenceAvatar && !concealsContextAvatar
        let preview = matchingEvidence.map {
            Self.makeThreadPreview(from: $0.selectedPost, allowsUnverifiedAvatar: allowAvatar)
        }
            ?? (targetURI == postURI
                ? AskCatbirdContextPreview(
                    avatarURL: allowAvatar ? evidence?.selectedPost.authorAvatarURL : nil,
                    subtitle: evidence?.selectedPost.authorHandle.map { "@\($0)" },
                    excerpt: evidence?.selectedPost.text ?? text
                )
                : nil)
        switchContext(to: .thread(anchorURI: targetURI, evidence: matchingEvidence), preview: preview)
    }

    private func switchContext(to newContext: CopilotContext, preview: AskCatbirdContextPreview?) {
        stopGeneration(restorePrompt: false, preservePartial: false)
        threadHydrationTask?.cancel()
        threadHydrationTask = nil
        photoLoadTask?.cancel()
        photoLoadTask = nil
        hydratedThreadPost = nil
        activeContext = newContext
        activeContextPreview = preview
        dismissedOfferContext = nil
        startNewChat()
        startThreadHydrationIfNeeded(for: newContext, accountDID: conversationAccountDID)
    }

    @MainActor
    private static func loadFiltersSnapshot(
        appState: AppState,
        expectedAccountDID: String
    ) async -> AskCatbirdAccountFiltersSnapshot? {
        guard !expectedAccountDID.isEmpty, appState.userDID == expectedAccountDID else { return nil }
        let preferences = try? await appState.preferencesManager.getPreferences()
        guard appState.userDID == expectedAccountDID else { return nil }
        let rules = await SmartFilterRuleStore.shared.rules(for: expectedAccountDID)
        guard appState.userDID == expectedAccountDID else { return nil }
        return AskCatbirdAccountFiltersSnapshot.from(
            preferences: preferences,
            smartFilters: rules
        )
    }

    private func quoteAnswerInNewPost(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let excerpt = String(trimmed.prefix(280))
        sceneContext.presentPostComposer(initialText: excerpt)
        if !isInspector {
            dismiss()
        }
    }

    @MainActor
    private func upgradeLatestTurnToPCC() async {
        guard let targetID = upgradeableTurnID,
              let assistantIndex = turns.firstIndex(where: { $0.id == targetID }),
              assistantIndex > 0 else { return }
        let userTurn = turns[assistantIndex - 1]
        guard userTurn.role == .user, (userTurn.localImageCount ?? 0) == 0 else { return }
        await send(
            promptText: userTurn.text,
            routeOverride: .privateCloudCompute,
            overrideImageIDs: userTurn.attachedImageIDs,
            includeLocalImages: false
        )
    }

    // MARK: - Actions

    @MainActor
    private func send(
        promptText: String,
        routeOverride: CopilotModelRoute? = nil,
        overrideImageIDs: [String]? = nil,
        includeLocalImages: Bool = true
    ) async {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isResponding, !isExecutingProposal else { return }
        guard !conversationAccountDID.isEmpty, conversationAccountDID == appState.userDID else {
            errorMessage = "The active account changed."
            return
        }

        refreshAvailability()
        if let unavailableMessage {
            errorMessage = unavailableMessage
            return
        }

        // Auto-dismiss any unresolved stale proposals when the user sends a follow-up turn.
        var dismissedStaleProposal = false
        for idx in turns.indices where turns[idx].proposal != nil {
            turns[idx].proposal = nil
            turns[idx].proposalOutcome = "Dismissed when a new message was sent."
            dismissedStaleProposal = true
        }
        if dismissedStaleProposal {
            await persistCurrentConversation()
        }

        let targetConversationID = conversationID
        let accountDID = conversationAccountDID
        let currentContext = activeContext
        let currentClient = appState.atProtoClient
        let clientID = currentClient.map(ObjectIdentifier.init)

        isResponding = true
        errorMessage = nil
        successMessage = nil
        undoableProposal = nil
        contextTrimmedNotice = nil
        lastRecoveryState = nil
        activeToolActivities = []

        if cloudStatus == nil, routeOverride == nil {
            let pendingTask = cloudStatusTask ?? Task { await CopilotCloudStatus.current() }
            cloudStatusTask = pendingTask
            if let fetched = await CopilotTurnRecoveryHelper.awaitBoundedCloudStatus(
                timeout: .milliseconds(1_500),
                fetch: { await pendingTask.value }
            ) {
                cloudStatus = fetched
                if cloudStatusTask == pendingTask {
                    cloudStatusTask = nil
                }
            }
        }

        guard !Task.isCancelled,
              targetConversationID == conversationID,
              accountDID == appState.userDID,
              currentContext == activeContext,
              clientID == appState.atProtoClient.map(ObjectIdentifier.init),
              !hasUnresolvedProposal else {
            isResponding = false
            return
        }

        let chosenRoute = CopilotTurnRecoveryHelper.effectiveRouteForTurn(
            accountDID: accountDID,
            preference: CopilotRoutePreference(),
            cloudStatus: cloudStatus,
            routeOverride: routeOverride
        )

        let maxForRoute = CopilotImageSupport.maxImages(for: chosenRoute)
        let chosenLocalImages = includeLocalImages ? Array(localImages.prefix(maxForRoute)) : []
        let chosenImageIDs: [String]
        if let overrideImageIDs {
            let permittedSet = Set(permittedImageCandidates.map(\.id))
            let remoteLimit = max(0, maxForRoute - chosenLocalImages.count)
            chosenImageIDs = Array(
                overrideImageIDs.filter { permittedSet.contains($0) }
                    .prefix(remoteLimit)
            )
        } else {
            chosenImageIDs = CopilotImageAutoAttachPolicy.autoAttachedImageIDs(
                candidates: currentContext.imageCandidates,
                moderationSnapshot: imageModerationSnapshot,
                revealSession: imageRevealSession,
                route: chosenRoute,
                manuallyRemovedIDs: manuallyRemovedImageIDs,
                localImageCount: chosenLocalImages.count
            )
        }

        let priorHistory = turns
        let imageAuthorization = effectiveImageModerationSource?.authorization(
            snapshot: imageModerationSnapshot,
            revealSession: imageRevealSession
        ) ?? .denied
        let userTurn = CopilotStoredTurn(
            id: UUID(),
            role: .user,
            text: trimmed,
            createdAt: Date(),
            selectedImageID: chosenImageIDs.first,
            selectedImageIDs: chosenImageIDs.isEmpty ? nil : chosenImageIDs,
            localImageCount: chosenLocalImages.isEmpty ? nil : chosenLocalImages.count
        )
        prompt = ""
        if includeLocalImages {
            localImages = []
        }
        activeSubmittedPrompt = trimmed
        activeSubmittedImageIDs = chosenImageIDs
        activeSubmittedLocalImages = chosenLocalImages

        let assistantTurnID = UUID()
        let emptyAssistantTurn = CopilotStoredTurn(id: assistantTurnID, role: .assistant, text: "", createdAt: Date(), route: chosenRoute)

        turns.append(userTurn)
        turns.append(emptyAssistantTurn)

        streamingUserTurnID = userTurn.id
        streamingAssistantTurnID = assistantTurnID

        let capturedAppState = appState
        let filtersSnapshot: @Sendable () async -> AskCatbirdAccountFiltersSnapshot? = {
            await Self.loadFiltersSnapshot(appState: capturedAppState, expectedAccountDID: accountDID)
        }

        activeStreamTask = Task { @MainActor in
            #if canImport(FoundationModels)
            if #available(iOS 26.0, macOS 26.0, *) {
                let stream = await appState.blueskyAgent.streamTurn(
                    conversationID: targetConversationID,
                    accountDID: accountDID,
                    prompt: trimmed,
                    context: currentContext,
                    history: priorHistory,
                    route: chosenRoute,
                    selectedImageIDs: chosenImageIDs,
                    localImages: chosenLocalImages.map(\.cgImage),
                    currentClient: currentClient,
                    imageAuthorization: imageAuthorization,
                    filtersSnapshot: filtersSnapshot
                )

                guard !Task.isCancelled, streamingAssistantTurnID == assistantTurnID,
                    targetConversationID == conversationID, accountDID == appState.userDID,
                    clientID == appState.atProtoClient.map(ObjectIdentifier.init) else { return }
                var deltaBuffer = ""
                var lastFlush = ContinuousClock.now

                do {
                    for try await event in stream {
                        guard !Task.isCancelled else { break }
                        if !chosenImageIDs.isEmpty && !imageAuthorization.permits(currentContext, accountDID) {
                            stopGeneration(restorePrompt: false, preservePartial: false)
                            break
                        }
                        guard streamingAssistantTurnID == assistantTurnID,
                            targetConversationID == conversationID, currentContext == activeContext else { break }
                        guard accountDID == appState.userDID,
                            clientID == appState.atProtoClient.map(ObjectIdentifier.init) else {
                            stopGeneration(restorePrompt: false, preservePartial: false)
                            break
                        }
                        guard let turnIndex = turns.firstIndex(where: { $0.id == assistantTurnID }) else { break }

                        switch event {
                        case .textDelta(let delta):
                            deltaBuffer.append(delta)
                            let now = ContinuousClock.now
                            if now - lastFlush >= .milliseconds(66) {
                                turns[turnIndex].text.append(deltaBuffer)
                                deltaBuffer = ""
                                lastFlush = now
                            }

                        case .responseReset:
                            deltaBuffer = ""
                            turns[turnIndex].text = ""
                            turns[turnIndex].sources = nil
                            turns[turnIndex].proposal = nil
                            turns[turnIndex].evidence = nil
                            turns[turnIndex].proposalOutcome = nil
                            turns[turnIndex].researchSteps = nil
                            turns[turnIndex].entities = nil
                            turns[turnIndex].proposalTargetInfo = nil
                            turns[turnIndex].routeFallbackReason = nil
                            turns[turnIndex].allowedLinkKeys = nil
                            activeToolActivities = []

                        case .source(let source):
                            if !deltaBuffer.isEmpty {
                                turns[turnIndex].text.append(deltaBuffer)
                                deltaBuffer = ""
                                lastFlush = .now
                            }
                            var currentSources = turns[turnIndex].sources ?? []
                            if !currentSources.contains(source) {
                                currentSources.append(source)
                            }
                            turns[turnIndex].sources = currentSources

                        case .evidence(let evidence):
                            if !deltaBuffer.isEmpty {
                                turns[turnIndex].text.append(deltaBuffer)
                                deltaBuffer = ""
                                lastFlush = .now
                            }
                            var retained = turns[turnIndex].evidence ?? []
                            if !retained.contains(evidence) { retained.append(evidence) }
                            turns[turnIndex].evidence = retained

                        case .proposal(let proposal):
                            if !deltaBuffer.isEmpty {
                                turns[turnIndex].text.append(deltaBuffer)
                                deltaBuffer = ""
                                lastFlush = .now
                            }
                            turns[turnIndex].proposal = proposal
                            turns[turnIndex].proposalOutcome = "Proposed for confirmation; not executed."

                        case .route(let modelRoute):
                            // Record which model answered this turn without changing
                            // the person's choice for later turns.
                            turns[turnIndex].route = modelRoute

                        case .contextTrimmed(let trim):
                            contextTrimmedNotice = trim.notice

                        case .toolActivity(let activity):
                            if let existingIndex = activeToolActivities.firstIndex(where: { $0.id == activity.id }) {
                                activeToolActivities[existingIndex] = activity
                            } else {
                                activeToolActivities.append(activity)
                            }
                            if activity.toolName == CopilotToolActivity.pccSafetyFallbackToolName,
                               activity.phase == .completed {
                                turns[turnIndex].routeFallbackReason = .pccSafetyFilter
                            }
                            if activity.phase != .started {
                                var persisted = turns[turnIndex].researchSteps ?? []
                                if let existingIndex = persisted.firstIndex(where: { $0.id == activity.id }) {
                                    persisted[existingIndex] = activity
                                } else if persisted.count < 10 {
                                    persisted.append(activity)
                                }
                                turns[turnIndex].researchSteps = persisted
                            }

                        case .entity(let entity):
                            var existing = turns[turnIndex].entities ?? []
                            if !existing.contains(where: { $0.id == entity.id }) {
                                existing.append(entity)
                                turns[turnIndex].entities = existing
                            }

                        case .proposalTargetInfo(let info):
                            turns[turnIndex].proposalTargetInfo = info

                        case .allowedLinks(let keys):
                            var merged = Set(turns[turnIndex].allowedLinkKeys ?? [])
                            merged.formUnion(keys)
                            turns[turnIndex].allowedLinkKeys = merged.isEmpty ? nil : Array(merged).sorted()

                        case .completed:
                            if !deltaBuffer.isEmpty {
                                turns[turnIndex].text.append(deltaBuffer)
                                deltaBuffer = ""
                            }
                            isResponding = false
                            activeStreamTask = nil
                            streamingAssistantTurnID = nil
                            streamingUserTurnID = nil
                            activeToolActivities = []
                            activeSubmittedPrompt = nil
                            activeSubmittedImageIDs = []
                            activeSubmittedLocalImages = []
                            lastRecoveryState = nil
                            await persistCurrentConversation()
                            if turns.first(where: { $0.id == assistantTurnID })?.route == .privateCloudCompute {
                                await refreshCloudStatus()
                            }

                        case .failed(let failure):
                            if !deltaBuffer.isEmpty {
                                turns[turnIndex].text.append(deltaBuffer)
                                deltaBuffer = ""
                            }
                            removeInFlightTurnPair()
                            isResponding = false
                            activeStreamTask = nil
                            activeToolActivities = []
                            activeSubmittedPrompt = nil
                            activeSubmittedImageIDs = []
                            activeSubmittedLocalImages = []
                            prompt = CopilotTurnRecoveryHelper.restoredPrompt(submitted: trimmed, currentComposerText: prompt)
                            if localImages.isEmpty && !chosenLocalImages.isEmpty {
                                localImages = chosenLocalImages
                            }
                            lastRecoveryState = CopilotTurnRecoveryHelper.recoveryState(
                                submittedPrompt: trimmed,
                                attemptedRoute: chosenRoute,
                                error: nil,
                                selectedImageIDs: chosenImageIDs
                            )
                            errorMessage = failure
                        }
                    }
                    if !deltaBuffer.isEmpty, let turnIndex = turns.firstIndex(where: { $0.id == assistantTurnID }) {
                        turns[turnIndex].text.append(deltaBuffer)
                        deltaBuffer = ""
                    }
                } catch {
                    if streamingAssistantTurnID == assistantTurnID {
                        removeInFlightTurnPair()
                        isResponding = false
                        activeStreamTask = nil
                        activeToolActivities = []
                        activeSubmittedPrompt = nil
                        activeSubmittedImageIDs = []
                        activeSubmittedLocalImages = []
                        if !Task.isCancelled {
                            prompt = CopilotTurnRecoveryHelper.restoredPrompt(submitted: trimmed, currentComposerText: prompt)
                            if localImages.isEmpty && !chosenLocalImages.isEmpty {
                                localImages = chosenLocalImages
                            }
                            lastRecoveryState = CopilotTurnRecoveryHelper.recoveryState(
                                submittedPrompt: trimmed,
                                attemptedRoute: chosenRoute,
                                error: error,
                                selectedImageIDs: chosenImageIDs
                            )
                            Logger(subsystem: "blue.catbird", category: "CatbirdCopilotSheet")
                                .error("Copilot turn failed: \(error.localizedDescription, privacy: .public)")
                            errorMessage = UserFacingError.message(
                                for: error,
                                action: String(localized: "complete your request", comment: "Action phrase when an Ask Catbird turn fails")
                            )
                            if error is CopilotCloudTurnError || error is CopilotCloudUnavailableError {
                                await refreshCloudStatus()
                            }
                        }
                    }
                }
            } else {
                removeInFlightTurnPair()
                isResponding = false
                activeStreamTask = nil
                activeToolActivities = []
                activeSubmittedPrompt = nil
                activeSubmittedImageIDs = []
                activeSubmittedLocalImages = []
                prompt = CopilotTurnRecoveryHelper.restoredPrompt(submitted: trimmed, currentComposerText: prompt)
                if localImages.isEmpty && !chosenLocalImages.isEmpty {
                    localImages = chosenLocalImages
                }
                errorMessage = CopilotAvailability.unavailableMessage(for: .requiresNewerOS)
            }
            #else
            removeInFlightTurnPair()
            isResponding = false
            activeStreamTask = nil
            activeToolActivities = []
            activeSubmittedPrompt = nil
            activeSubmittedImageIDs = []
            activeSubmittedLocalImages = []
            prompt = CopilotTurnRecoveryHelper.restoredPrompt(submitted: trimmed, currentComposerText: prompt)
            if localImages.isEmpty && !chosenLocalImages.isEmpty {
                localImages = chosenLocalImages
            }
            errorMessage = CopilotAvailability.unavailableMessage(for: .deviceNotEligible)
            #endif
        }
    }

    @MainActor
    private func confirmProposal(
        _ proposal: CopilotProposal,
        targetInfo: CopilotProposalTargetInfo?,
        turnID: UUID
    ) async {
        guard !isExecutingProposal else { return }
        guard !conversationAccountDID.isEmpty, conversationAccountDID == appState.userDID else {
            errorMessage = UserFacingError.message(for: CopilotProposalError.accountChanged)
            return
        }
        guard let identity = activeHistoryIdentity else { return }
        isExecutingProposal = true
        errorMessage = nil
        defer {
            if historySession.isCurrent(identity, activeAccountDID: appState.userDID) { isExecutingProposal = false }
        }

        let targets = verifiedTargets(forTurnID: turnID)

        do {
            try CopilotProposalCoordinator.validate(
                proposal,
                context: activeContext,
                expectedAccountDID: conversationAccountDID,
                currentAccountDID: appState.userDID,
                verifiedTargets: targets
            )
            let usedHostCallback: Bool
            if let onConfirmedAction,
               AskCatbirdHostCallbackPolicy.permitsHostCallback(
                   initialContext: context,
                   activeContext: activeContext,
                   targetOrigin: targetInfo?.origin,
                   hasSecondaryTarget: targetInfo?.secondaryTargetID != nil
               ) {
                usedHostCallback = true
                try await onConfirmedAction(proposal)
            } else {
                usedHostCallback = false
                try await CopilotProposalCoordinator.executeConfirmed(
                    proposal,
                    context: activeContext,
                    expectedAccountDID: conversationAccountDID,
                    appState: appState,
                    verifiedTargets: targets
                )
            }
            guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
            let completed = CopilotProposalCoordinator.completedText(
                for: proposal,
                context: activeContext,
                targetInfo: targetInfo
            )
            successMessage = completed
            undoableProposal = (!usedHostCallback && CopilotProposalCoordinator.canUndo(proposal))
                ? (proposal: proposal, targetInfo: targetInfo, verifiedTargets: targets, turnID: turnID)
                : nil
            if let idx = turns.firstIndex(where: { $0.id == turnID }) {
                turns[idx].proposal = nil
                turns[idx].proposalOutcome = completed
                await persistCurrentConversation()
            }
        } catch {
            guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
            Logger(subsystem: "blue.catbird", category: "CatbirdCopilotSheet")
                .error("Failed to execute confirmed proposal: \(error.localizedDescription, privacy: .public)")
            errorMessage = UserFacingError.message(
                for: error,
                action: String(localized: "complete this action", comment: "Action phrase when executing a confirmed Ask Catbird proposal fails")
            )
        }
    }

    @MainActor
    private func undoLastProposal() async {
        guard !isExecutingProposal, let pending = undoableProposal else { return }
        guard !conversationAccountDID.isEmpty, conversationAccountDID == appState.userDID else {
            errorMessage = UserFacingError.message(for: CopilotProposalError.accountChanged)
            return
        }
        guard let identity = activeHistoryIdentity else { return }
        isExecutingProposal = true
        errorMessage = nil
        defer {
            if historySession.isCurrent(identity, activeAccountDID: appState.userDID) { isExecutingProposal = false }
        }

        do {
            try await CopilotProposalCoordinator.undoConfirmed(
                pending.proposal,
                context: activeContext,
                expectedAccountDID: conversationAccountDID,
                appState: appState,
                verifiedTargets: pending.verifiedTargets
            )
            guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
            let undoneText = CopilotProposalCoordinator.undoCompletedText(
                for: pending.proposal,
                context: activeContext,
                targetInfo: pending.targetInfo
            )
            successMessage = undoneText
            undoableProposal = nil
            if let idx = turns.firstIndex(where: { $0.id == pending.turnID }) {
                turns[idx].proposalOutcome = undoneText
                await persistCurrentConversation()
            }
        } catch {
            guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
            Logger(subsystem: "blue.catbird", category: "CatbirdCopilotSheet")
                .error("Failed to undo confirmed proposal: \(error.localizedDescription, privacy: .public)")
            errorMessage = UserFacingError.message(
                for: error,
                action: String(localized: "undo that action", comment: "Action phrase when undoing a confirmed Ask Catbird proposal fails")
            )
        }
    }

    @MainActor
    private func continueDedicatedProposal(
        _ proposal: CopilotProposal,
        targetInfo: CopilotProposalTargetInfo?,
        turnID: UUID
    ) async {
        guard !isExecutingProposal else { return }
        guard !conversationAccountDID.isEmpty, conversationAccountDID == appState.userDID else {
            errorMessage = UserFacingError.message(for: CopilotProposalError.accountChanged)
            return
        }
        guard let identity = activeHistoryIdentity else { return }
        isExecutingProposal = true
        errorMessage = nil
        defer {
            if historySession.isCurrent(identity, activeAccountDID: appState.userDID) { isExecutingProposal = false }
        }

        let targets = verifiedTargets(forTurnID: turnID)

        do {
            try CopilotProposalCoordinator.validate(
                proposal,
                context: activeContext,
                expectedAccountDID: conversationAccountDID,
                currentAccountDID: appState.userDID,
                verifiedTargets: targets
            )
            if let onDedicatedAction,
               AskCatbirdHostCallbackPolicy.permitsHostCallback(
                   initialContext: context,
                   activeContext: activeContext,
                   targetOrigin: targetInfo?.origin,
                   hasSecondaryTarget: targetInfo?.secondaryTargetID != nil
               ) {
                if let idx = turns.firstIndex(where: { $0.id == turnID }) {
                    turns[idx].proposal = nil
                    turns[idx].proposalOutcome = "Opened dedicated review flow; completion is unknown."
                    await persistCurrentConversation()
                }
                onDedicatedAction(proposal)
                if !isInspector {
                    dismiss()
                }
                return
            }

            // Built-in dedicated-flow fallbacks for standalone & discovered-target chats.
            // Destructive/safety flows (.blockActor, .unblockActor, .report*, .deletePost)
            // remain strictly gated to dedicated host confirmation sheets.
            switch proposal {
            case .preparePostDraft(let text):
                try appState.ageAccess.require(.generalContent)
                guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
                if let idx = turns.firstIndex(where: { $0.id == turnID }) {
                    turns[idx].proposal = nil
                    turns[idx].proposalOutcome = "Opened composer with draft."
                    await persistCurrentConversation()
                }
                sceneContext.presentPostComposer(initialText: text)
                if !isInspector {
                    dismiss()
                }

            case .prepareReply(let uri, let cid, let text):
                try appState.ageAccess.require(.generalContent)
                let postView = try await fetchFreshPostView(uri: uri, expectedCID: cid, expectedAccountDID: conversationAccountDID)
                guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
                if let idx = turns.firstIndex(where: { $0.id == turnID }) {
                    turns[idx].proposal = nil
                    turns[idx].proposalOutcome = "Opened composer with reply draft."
                    await persistCurrentConversation()
                }
                sceneContext.presentPostComposer(initialText: text, parentPost: postView)
                if !isInspector {
                    dismiss()
                }

            case .prepareQuote(let uri, let cid, let text):
                try appState.ageAccess.require(.generalContent)
                let postView = try await fetchFreshPostView(uri: uri, expectedCID: cid, expectedAccountDID: conversationAccountDID)
                guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
                if let idx = turns.firstIndex(where: { $0.id == turnID }) {
                    turns[idx].proposal = nil
                    turns[idx].proposalOutcome = "Opened composer with quote draft."
                    await persistCurrentConversation()
                }
                sceneContext.presentPostComposer(initialText: text, quotedPost: postView)
                if !isInspector {
                    dismiss()
                }

            case .addActorToList(let actorDID):
                try appState.ageAccess.require(.generalContent)
                guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
                let handle = AskCatbirdEntityModeration.normalizedHandle(
                    targetInfo?.subtitle ?? turns.flatMap { $0.entities ?? [] }.first(where: { $0.id == actorDID })?.authorHandle
                )
                let displayName = targetInfo?.displayName
                    ?? turns.flatMap { $0.entities ?? [] }.first(where: { $0.id == actorDID })?.title
                if let idx = turns.firstIndex(where: { $0.id == turnID }) {
                    turns[idx].proposal = nil
                    turns[idx].proposalOutcome = "Opened Add to List."
                    await persistCurrentConversation()
                }
                addToListTarget = AddToListTarget(
                    did: actorDID,
                    handle: handle.isEmpty ? actorDID : handle,
                    displayName: displayName
                )

            default:
                errorMessage = UserFacingError.message(for: CopilotProposalError.requiresDedicatedFlow)
            }
        } catch {
            guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
            Logger(subsystem: "blue.catbird", category: "CatbirdCopilotSheet")
                .error("Failed to continue dedicated proposal: \(error.localizedDescription, privacy: .public)")
            errorMessage = UserFacingError.message(
                for: error,
                action: String(localized: "open this action", comment: "Action phrase when continuing a dedicated Ask Catbird proposal fails")
            )
        }
    }

    @MainActor
    private func fetchFreshPostView(
        uri: String,
        expectedCID: String,
        expectedAccountDID: String
    ) async throws -> AppBskyFeedDefs.PostView {
        guard !expectedAccountDID.isEmpty, appState.userDID == expectedAccountDID else {
            throw CopilotProposalError.accountChanged
        }
        guard let client = appState.atProtoClient,
              let atURI = try? ATProtocolURI(uriString: uri) else {
            throw CopilotProposalError.staleTarget
        }
        let (code, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: [atURI]))
        guard appState.userDID == expectedAccountDID else {
            throw CopilotProposalError.accountChanged
        }
        guard (200...299).contains(code),
              let post = output?.posts.first(where: { $0.uri.uriString() == uri }) else {
            throw CopilotProposalError.staleTarget
        }
        if !expectedCID.isEmpty && post.cid.string != expectedCID {
            throw CopilotProposalError.staleTarget
        }
        return post
    }

    @MainActor
    private func cancelProposal(turnID: UUID) {
        guard !isExecutingProposal else { return }
        if let idx = turns.firstIndex(where: { $0.id == turnID }) {
            turns[idx].proposal = nil
            turns[idx].proposalOutcome = "Proposal cancelled; not executed."
            Task { await persistCurrentConversation() }
        }
    }

    @MainActor
    private func stopGeneration(restorePrompt: Bool = false, preservePartial: Bool = false) {
        let submitted = activeSubmittedPrompt
        let submittedLocal = activeSubmittedLocalImages
        activeStreamTask?.cancel()
        activeStreamTask = nil
        isResponding = false
        activeToolActivities = []
        activeSubmittedPrompt = nil
        activeSubmittedImageIDs = []
        activeSubmittedLocalImages = []

        if preservePartial,
           let assistantID = streamingAssistantTurnID,
           let assistantTurn = turns.first(where: { $0.id == assistantID }) {
            let hasPartialReply = !assistantTurn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if hasPartialReply {
                streamingAssistantTurnID = nil
                streamingUserTurnID = nil
                Task { await persistCurrentConversation() }
                return
            }
        }

        removeInFlightTurnPair()
        if restorePrompt, let submitted {
            prompt = CopilotTurnRecoveryHelper.restoredPrompt(submitted: submitted, currentComposerText: prompt)
            if localImages.isEmpty && !submittedLocal.isEmpty {
                localImages = submittedLocal
            }
        }
    }

    @MainActor
    private func removeInFlightTurnPair() {
        if let assistantID = streamingAssistantTurnID {
            turns.removeAll { $0.id == assistantID }
            streamingAssistantTurnID = nil
        }
        if let userID = streamingUserTurnID {
            turns.removeAll { $0.id == userID }
            streamingUserTurnID = nil
        }
    }

    @MainActor
    private var conversationAllowedLinkKeys: Set<String> {
        var keys = Set<String>()
        for turn in turns {
            keys.formUnion(turn.effectiveAllowedLinkKeys)
            if turn.role == .user {
                for url in AskCatbirdLinkRegistry.links(in: turn.text) {
                    keys.insert(AskCatbirdLinkRegistry.key(for: url))
                }
            }
        }
        for url in AskCatbirdLinkRegistry.links(in: activeContext.promptDescription) {
            keys.insert(AskCatbirdLinkRegistry.key(for: url))
        }
        return keys
    }

    @MainActor
    private func handleCopilotURL(_ url: URL) -> OpenURLAction.Result {
        AskCatbirdLinkRouter.open(
            url,
            allowedLinkKeys: conversationAllowedLinkKeys,
            navigate: { destination in
                navigationPath.append(destination)
            }
        )
    }

    @MainActor
    private func routeSource(_ source: CopilotSource) {
        guard let uriString = source.uri?.trimmingCharacters(in: .whitespacesAndNewlines), !uriString.isEmpty else {
            errorMessage = String(localized: "This source does not have a valid link.", comment: "Error when an Ask Catbird citation has no link.")
            return
        }

        if let destination = AskCatbirdLinkRouter.navigationDestination(forRawURI: uriString) {
            navigationPath.append(destination)
            return
        }

        if uriString.hasPrefix("at://") {
            if (try? ATProtocolURI(uriString: uriString)) == nil {
                errorMessage = String(localized: "This source link is invalid.", comment: "Error when an Ask Catbird citation URI cannot be parsed.")
            } else {
                errorMessage = String(localized: "This type of source cannot be opened yet.", comment: "Error when an Ask Catbird citation points to an unsupported ATProto collection.")
            }
            return
        }

        if uriString.hasPrefix("http://") || uriString.hasPrefix("https://") {
            guard let url = URL(string: uriString) else {
                errorMessage = String(localized: "This source link is invalid.", comment: "Error when an Ask Catbird citation URI cannot be parsed.")
                return
            }
            switch AskCatbirdLinkRouter.route(for: url, allowedLinkKeys: AskCatbirdLinkRegistry.keys(from: [source])) {
            case .native(let destination):
                navigationPath.append(destination)
            case .systemBrowser(let externalURL):
                Task { @MainActor in
                    _ = await TileExternalLinkOpener.openInSystemBrowser(externalURL)
                }
            case .rejected:
                errorMessage = String(localized: "This source link cannot be opened.", comment: "Error when an Ask Catbird citation has an unknown URL scheme.")
            }
            return
        }

        errorMessage = String(localized: "This source link cannot be opened.", comment: "Error when an Ask Catbird citation has an unknown URL scheme.")
    }

    private func startNewChat() {
        stopGeneration(restorePrompt: false, preservePartial: false)
        photoLoadTask?.cancel()
        photoLoadTask = nil
        prompt = ""
        manuallyRemovedImageIDs = []
        localImages = []
        lastRecoveryState = nil
        conversationID = UUID()
        conversationAccountDID = appState.userDID
        historySession.activate(accountDID: conversationAccountDID, context: activeContext, conversationID: conversationID)
        turns = []
        isExecutingProposal = false
        errorMessage = nil
        successMessage = nil
        undoableProposal = nil
        contextTrimmedNotice = nil
    }

    @MainActor
    private func loadConversation(_ conversation: CopilotConversation, allowContextSwitch: Bool = false) async {
        guard !Task.isCancelled, activeHistoryIdentity != nil else { return }
        guard conversation.accountDID == appState.userDID, conversation.accountDID == conversationAccountDID else {
            errorMessage = String(localized: "Cannot load conversation from a different account.", comment: "Error when loading an Ask Catbird conversation belonging to another account.")
            return
        }
        let targetContext: CopilotContext
        let needsMigration: Bool
        if conversation.context.matchesHistoryContext(activeContext) {
            targetContext = activeContext
            needsMigration = conversation.context != activeContext
        } else if allowContextSwitch {
            targetContext = conversation.context
            needsMigration = false
        } else {
            errorMessage = String(localized: "Cannot load conversation from a different account.", comment: "Error when loading an Ask Catbird conversation belonging to another account.")
            return
        }
        stopGeneration(restorePrompt: false, preservePartial: false)
        photoLoadTask?.cancel()
        photoLoadTask = nil
        if allowContextSwitch && !conversation.context.matchesHistoryContext(activeContext) {
            hydratedThreadPost = nil
        }
        prompt = ""
        manuallyRemovedImageIDs = []
        localImages = []
        lastRecoveryState = nil
        activeContext = targetContext
        activeContextPreview = targetContext == context ? contextPreview : nil
        conversationID = conversation.id
        conversationAccountDID = conversation.accountDID
        historySession.activate(accountDID: conversation.accountDID, context: targetContext, conversationID: conversation.id)
        turns = conversation.turns
        isExecutingProposal = false
        errorMessage = nil
        successMessage = nil
        undoableProposal = nil
        contextTrimmedNotice = nil

        if needsMigration {
            let migrated = CopilotConversation(
                id: conversation.id,
                accountDID: conversation.accountDID,
                context: targetContext,
                turns: conversation.turns,
                updatedAt: conversation.updatedAt
            )
            guard let identity = activeHistoryIdentity else { return }
            await performHistory(.save(migrated, isMigration: true), identity: identity)
        }
        startThreadHydrationIfNeeded(for: targetContext, accountDID: conversation.accountDID)
    }

    @MainActor
    private func fetchHistorySummaries(filter: CopilotHistoryFilter) async throws -> [CopilotConversationSummary]? {
        guard let identity = activeHistoryIdentity else { return nil }
        let outcome = await historySession.perform(.loadSummaries(filter), identity: identity, store: .live,
            activeAccountDID: { appState.userDID })
        guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return nil }
        switch outcome {
        case .summaries(let summaries):
            return summaries
        case .failed(let message):
            throw NSError(domain: "AskCatbirdHistory", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        case .loaded, .opened, nil:
            return nil
        }
    }

    @MainActor
    private func openHistoryConversation(id: UUID) async {
        guard let identity = activeHistoryIdentity else { return }
        let outcome = await historySession.perform(.openConversation(id), identity: identity, store: .live,
            activeAccountDID: { appState.userDID })
        guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
        switch outcome {
        case .opened(let conversation?):
            await loadConversation(conversation, allowContextSwitch: true)
        case .opened(nil):
            errorMessage = String(localized: "This conversation could not be found.", comment: "Error when a selected Ask Catbird conversation no longer exists.")
        case .failed(let message):
            errorMessage = message
        case .loaded, .summaries, nil:
            break
        }
    }

    @MainActor
    private func deleteHistoryConversation(id: UUID) async {
        guard let identity = activeHistoryIdentity else { return }
        if id == conversationID {
            stopGeneration(restorePrompt: false, preservePartial: false)
        }
        await performHistory(.deleteConversation(id), identity: identity)
        historyRefreshToken &+= 1
    }

    private var activeHistoryIdentity: AskCatbirdHistorySession.Identity? {
        guard let identity = historySession.current,
            identity.context == activeContext, identity.conversationID == conversationID,
            identity.accountDID == conversationAccountDID,
            historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return nil }
        return identity
    }

    @MainActor
    private func performHistory(
        _ operation: AskCatbirdHistorySession.Operation,
        identity: AskCatbirdHistorySession.Identity
    ) async {
        let outcome = await historySession.perform(operation, identity: identity, store: .live,
            activeAccountDID: { appState.userDID })
        guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
        switch outcome {
        case .loaded(let conversations, let reset):
            exactContextConversations = conversations
            if reset { startNewChat() }
        case .failed(let message): errorMessage = message
        case .summaries, .opened, nil: break
        }
    }

    @MainActor
    private func clearAllHistory() async {
        guard let identity = activeHistoryIdentity else { return }
        stopGeneration(restorePrompt: false, preservePartial: false)
        await performHistory(.clear, identity: identity)
        historyRefreshToken &+= 1
    }

    @MainActor
    private func loadInitialConversation(for accountDID: String) async {
        guard !accountDID.isEmpty, let identity = activeHistoryIdentity,
            identity.accountDID == accountDID else { return }
        let outcome = await historySession.perform(.load, identity: identity, store: .live,
            activeAccountDID: { appState.userDID })
        guard historySession.isCurrent(identity, activeAccountDID: appState.userDID) else { return }
        switch outcome {
        case .loaded(let conversations, _):
            exactContextConversations = conversations
            if turns.isEmpty, let latest = conversations.first { await loadConversation(latest) }
        case .failed(let message): errorMessage = message
        case .summaries, .opened, nil: break
        }
    }

    @MainActor
    private func isValidConversationForPersistence(_ turns: [CopilotStoredTurn]) -> Bool {
        guard !turns.isEmpty, turns.count % 2 == 0 else { return false }
        for i in stride(from: 0, to: turns.count, by: 2) {
            let user = turns[i]
            let assistant = turns[i + 1]
            guard user.role == .user, assistant.role == .assistant else { return false }
        }
        return true
    }

    @MainActor
    private func persistCurrentConversation() async {
        guard let identity = activeHistoryIdentity, isValidConversationForPersistence(turns) else { return }
        let conversation = CopilotConversation(
            id: conversationID,
            accountDID: conversationAccountDID,
            context: activeContext,
            turns: turns,
            updatedAt: Date()
        )
        await performHistory(.save(conversation, isMigration: false), identity: identity)
        historyRefreshToken &+= 1
    }

    private func conversationTitle(for conversation: CopilotConversation) -> String {
        if let firstUserTurn = conversation.turns.first(where: { $0.role == .user }), !firstUserTurn.text.isEmpty {
            return String(firstUserTurn.text.prefix(30))
        }
        return conversation.updatedAt.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Guards host-provided action callbacks against confused-deputy execution after
/// `CatbirdCopilotSheet` switches its active context (for example, by opening an
/// unrelated conversation from `AskCatbirdHistorySheet`).
enum AskCatbirdHostCallbackPolicy {
    static func permitsHostCallback(
        initialContext: CopilotContext,
        activeContext: CopilotContext,
        targetOrigin: CopilotProposalTargetInfo.Origin? = nil,
        hasSecondaryTarget: Bool = false
    ) -> Bool {
        guard targetOrigin != .discoveredInTurn, !hasSecondaryTarget else { return false }
        return activeContext.matchesHistoryContext(initialContext)
    }

    /// Resolves the canonical thread root URI when expanding a reply post context to its full thread.
    static func threadAnchorURI(for context: CopilotContext) -> String? {
        guard case .post(let uri, _, _, _, let evidence) = context,
              let selected = evidence?.selectedPost,
              selected.replyToURI != nil || selected.rootURI != nil else {
            return nil
        }
        return selected.rootURI ?? uri
    }
}

/// Preserves native iOS/macOS 26 Liquid Glass sheet translucency in Light and Dim themes while
/// falling back cleanly to opaque `catbirdTheme.surface(.canvas)` in True Black, Reduce Transparency,
/// trailing inspector panes, and pre-26 OS versions.
private struct AskCatbirdSheetSurfaceModifier: ViewModifier {
    let usesLiquidGlassSurface: Bool
    @Environment(\.catbirdTheme) private var theme

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesLiquidGlassSurface {
            content
                .scrollContentBackground(.hidden)
                .modifier(AskCatbirdSoftScrollEdgeModifier())
        } else {
            content
                .background(theme.surface(.canvas))
        }
    }
}

private struct AskCatbirdSoftScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Pins chrome to the top or bottom edge of the transcript. On iOS 26 and macOS
/// 26 it is a safe-area bar, so the scroll edge effect softens the answer text
/// that scrolls beneath the glass context chip and composer instead of showing it
/// through them at full contrast.
struct AskCatbirdEdgeBar<Bar: View>: ViewModifier {
    let edge: VerticalEdge
    let chrome: Bar

    init(edge: VerticalEdge, @ViewBuilder bar: () -> Bar) {
        self.edge = edge
        chrome = bar()
    }

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.safeAreaBar(edge: edge, spacing: 0) { chrome }
        } else {
            content.safeAreaInset(edge: edge, spacing: 0) { chrome }
        }
        #else
        content.safeAreaInset(edge: edge, spacing: 0) { chrome }
        #endif
    }
}

/// Presentation only: stored and streamed model text retains its original identity and offsets.
enum CopilotReferencePresentation {
    /// Older conversations can contain machine identifiers as source labels.
    /// Keep the URI for navigation, but never use it as the visible fallback.
    static func label(for source: CopilotSource) -> String {
        let label = source.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty && !label.localizedCaseInsensitiveContains("at://")
            && !label.localizedCaseInsensitiveContains("did:") {
            return label
        }
        let uri = source.uri?.trimmingCharacters(in: .whitespacesAndNewlines) ?? label
        if uri.hasPrefix("did:") { return "Profile" }
        if let atURI = try? ATProtocolURI(uriString: uri) {
            switch atURI.collection {
            case "app.bsky.feed.post": return "Post"
            case "app.bsky.feed.generator": return "Feed"
            case "app.bsky.graph.list": return "List"
            case "app.bsky.graph.starterpack": return "Starter Pack"
            case "app.bsky.actor.profile": return "Profile"
            default: break
            }
        }
        return "Source"
    }

    /// The longest label a reference may show inside answer prose.
    static let maxInlineLabelLength = 48

    /// A short label for a reference inside answer prose. Source labels carry a
    /// post excerpt for the Sources list; repeated inline, those excerpts become a
    /// wall of link text, so prose shows only who or what the reference is.
    static func inlineLabel(for source: CopilotSource) -> String {
        let full = label(for: source)
        for kind in ["Profile: ", "List: ", "Feed: ", "Starter Pack: ", "Post by "] where full.hasPrefix(kind) {
            let name = String(full.dropFirst(kind.count)).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return shortened(name) }
        }
        if let separator = full.range(of: ": ") {
            let author = String(full[..<separator.lowerBound]).trimmingCharacters(in: .whitespaces)
            let isPost = source.uri.map { $0.hasPrefix("at://") && $0.contains("/app.bsky.feed.post/") } ?? false
            if !author.isEmpty, author.count <= maxInlineLabelLength, author.hasPrefix("@") || isPost {
                return author
            }
        }
        return shortened(full)
    }

    /// Cuts a label at a word boundary so it fits `maxInlineLabelLength`.
    static func shortened(_ label: String) -> String {
        guard label.count > maxInlineLabelLength else { return label }
        let prefix = label.prefix(maxInlineLabelLength - 1)
        var cut = prefix.lastIndex(of: " ").map { prefix[..<$0] } ?? prefix
        while let last = cut.last, last.isWhitespace || ",.;:!?-–—".contains(last) {
            cut = cut.dropLast()
        }
        return String(cut) + "…"
    }

    static func contextLabel(_ context: CopilotContext) -> String {
        let description: String
        switch context {
        case .topic(let name, _, _): description = "Topic: \(name)"
        case .post(_, _, _, let text, _):
            let excerpt = text.trimmingCharacters(in: .whitespacesAndNewlines)
            description = excerpt.isEmpty ? "Post" : "Post: \(excerpt.prefix(100))"
        case .thread: description = "Thread"
        case .profile(_, let handle, let displayName):
            let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let readableName = name.flatMap { $0.isEmpty ? nil : $0 } ?? "@" + handle
            description = "Profile: \(readableName)"
        case .feed(_, let name): description = "Feed: \(name)"
        case .search(let query): description = "Search: \(query)"
        case .smartFilter(_, let name): description = "Smart filter: \(name)"
        case .general: description = "General"
        case .notifications(let filter): description = filter == "mentions" ? "Mentions" : "Notifications"
        case .bookmarks: description = "Bookmarks"
        case .list(_, let name, _): description = "List: \(name)"
        case .starterPack(_, let name, _): description = "Starter pack: \(name)"
        }
        return String(render(description, sources: [], markdown: false).characters)
            .components(separatedBy: .newlines).joined(separator: " ")
    }

    private static let referencePattern: NSRegularExpression? = {
        let identifier = #"(?:at://[^\s\[\]()<>\"`]+|did:[a-z]+:[^\s\[\]()<>\"`]+)"#
        return try? NSRegularExpression(
            pattern: #"\[([^\]\n]*)\]\(("# + identifier + #")\)|\[("# + identifier
                + #")\]\(([^\s()\n<>]+)\)|("# + identifier + ")"
        )
    }()

    private final class AttributedStringBox {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }
    private static let renderCache = NSCache<NSString, AttributedStringBox>()

    static func allowlistDigest(for allowedLinkKeys: Set<String>) -> String {
        guard !allowedLinkKeys.isEmpty else { return "empty" }
        let payload = allowedLinkKeys.sorted().joined(separator: "\u{1E}")
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func sourcesDigest(for sources: [CopilotSource]) -> String {
        guard !sources.isEmpty else { return "empty" }
        let payload = sources.map { "\($0.label)\u{1F}\($0.uri ?? "")" }.joined(separator: "\u{1E}")
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func render(
        _ text: String,
        sources: [CopilotSource],
        allowedLinkKeys: Set<String>? = nil,
        markdown: Bool = true
    ) -> AttributedString {
        let effectiveAllowed = AskCatbirdLinkRegistry.effectiveAllowedKeys(
            explicitKeys: allowedLinkKeys,
            sources: sources
        )
        let cacheKey = "\(text.hashValue)_\(sourcesDigest(for: sources))_\(allowlistDigest(for: effectiveAllowed))_\(markdown)" as NSString
        // Answers carry inline Markdown; labels built from post text stay literal.
        let plain: (String) -> AttributedString = markdown
            ? { AskCatbirdMarkdown.inline($0, allowedLinkKeys: effectiveAllowed) }
            : ChatTextRenderer.attributedString(for:)
        if let cached = renderCache.object(forKey: cacheKey) {
            return cached.value
        }
        
        // Match a complete Markdown reference before bare identifiers so neither
        // its brackets nor a duplicate destination leak into the visible text.
        guard let pattern = referencePattern else {
            let rendered = plain(text)
            renderCache.setObject(AttributedStringBox(rendered), forKey: cacheKey)
            return rendered
        }
        var result = AttributedString()
        var cursor = text.startIndex
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let markdownURI = Range(match.range(at: 2), in: text)
            let wrappedIdentifier = Range(match.range(at: 3), in: text)
            let identifierRange = markdownURI ?? wrappedIdentifier ?? range
            let raw = (markdownURI ?? wrappedIdentifier).map { String(text[$0]) }
                ?? String(text[identifierRange]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
            guard !raw.isEmpty else { continue }
            let referenceEnd = markdownURI != nil || wrappedIdentifier != nil ? range.upperBound
                : text.index(range.lowerBound, offsetBy: raw.count)
            result.append(plain(String(text[cursor..<range.lowerBound])))
            let markdownLabel = Range(match.range(at: 1), in: text).map { String(text[$0]) } ?? ""
            let source = sources.first { $0.uri == raw } ?? CopilotSource(label: markdownLabel, uri: raw)
            var reference = AttributedString(inlineLabel(for: source))
            // Always resolve at:// and did: references to their canonical Bluesky route,
            // ignoring any model-supplied web destination paired with the identifier.
            if raw.hasPrefix("at://") {
                let components = raw.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false)
                if components.count == 3 {
                    if components[1] == "app.bsky.graph.starterpack" {
                        reference.link = URL(string: "https://bsky.app/starter-pack/\(components[0])/\(components[2])")
                    } else {
                        let route: String?
                        switch components[1] {
                        case "app.bsky.feed.post": route = "post"
                        case "app.bsky.feed.generator": route = "feed"
                        case "app.bsky.graph.list": route = "lists"
                        default: route = nil
                        }
                        if let route {
                            reference.link = URL(string: "https://bsky.app/profile/\(components[0])/\(route)/\(components[2])")
                        }
                    }
                }
            } else if raw.hasPrefix("did:") {
                reference.link = URL(string: "https://bsky.app/profile/" + raw)
            }
            result.append(reference)
            cursor = referenceEnd
        }
        result.append(plain(String(text[cursor...])))
        renderCache.setObject(AttributedStringBox(result), forKey: cacheKey)
        return result
    }
}
