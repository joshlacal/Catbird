//
//  StarterPackWizardView.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G57).
//

import SwiftUI
import Petrel
import OSLog

public struct StarterPackWizardView: View {
    public enum WizardMode {
        case create
        /// Creates a pack pre-filled with a list's name, description, and people.
        case createFromList(AppBskyGraphDefs.ListView)
        case edit(existingPack: AppBskyGraphDefs.StarterPackView)
        
        public var title: String {
            switch self {
            case .create, .createFromList:
                return String(localized: "New Starter Pack", comment: "Navigation title when creating a new starter pack.")
            case .edit:
                return String(localized: "Edit Starter Pack", comment: "Navigation title when editing an existing starter pack.")
            }
        }
    }
    
    public enum WizardStep: Int, CaseIterable, Identifiable {
        case details = 0
        case profiles = 1
        case feeds = 2
        
        public var id: Int { rawValue }
        
        public var title: String {
            switch self {
            case .details:
                return String(localized: "Details", comment: "Step title for starter pack name and description in creation wizard.")
            case .profiles:
                return String(localized: "People", comment: "Step title for selecting profiles in starter pack wizard.")
            case .feeds:
                return String(localized: "Feeds", comment: "Step title for selecting custom feeds in starter pack wizard.")
            }
        }
    }
    
    let mode: WizardMode
    var onCompletion: ((ATProtocolURI) -> Void)?
    
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    @State private var currentStep: WizardStep = .details
    @State private var draft: StarterPackDraft = StarterPackDraft()
    @State private var initialDraft: StarterPackDraft = StarterPackDraft()
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var showingErrorAlert: Bool = false
    @State private var showingDiscardConfirmation: Bool = false
    @State private var isPreloadingEdit: Bool = false
    @State private var preloadFailed: Bool = false

    private var isEditMode: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var hasUnsavedChanges: Bool {
        guard !isPreloadingEdit, !preloadFailed else { return false }
        return draft != initialDraft
    }
    
    private let logger = Logger(subsystem: "blue.catbird", category: "StarterPackWizardView")
    
    public init(
        mode: WizardMode = .create,
        initialMember: AppBskyActorDefs.ProfileViewBasic? = nil,
        onCompletion: ((ATProtocolURI) -> Void)? = nil
    ) {
        self.mode = mode
        self.onCompletion = onCompletion
        if case .create = mode, let initialMember {
            let seed = StarterPackDraft(profiles: [initialMember])
            _draft = State(initialValue: seed)
            _initialDraft = State(initialValue: seed)
        }
    }
    
    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Step Indicator Bar
                stepIndicator
                    .padding(.vertical, Space.sm)
                
                if isPreloadingEdit {
                    VStack(spacing: Space.lg) {
                        ProgressView()
                            .controlSize(.large)
                        Text(loadingMessage)
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if preloadFailed {
                    ContentUnavailableView {
                        Label(preloadFailureTitle, systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(preloadFailureMessage)
                    } actions: {
                        Button("Try Again") {
                            Task { await preloadEditStateIfNeeded() }
                        }
                        .buttonStyle(.catbird(.primary, size: .md))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Step Content
                    Group {
                        switch currentStep {
                        case .details:
                            StarterPackDetailsStep(draft: $draft)
                        case .profiles:
                            StarterPackProfilesStep(draft: $draft)
                        case .feeds:
                            StarterPackFeedsStep(draft: $draft)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                
                // Bottom Action Bar
                bottomBar
            }
            .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
            .navigationTitle(navigationTitle)
            .modifier(StarterPackWizardInlineTitleModifier())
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
                }
            }
            .confirmationDialog(
                isEditMode
                    ? Text("Discard Changes?", comment: "Confirmation dialog title when cancelling edits to a starter pack.")
                    : Text("Discard Starter Pack?", comment: "Confirmation dialog title when cancelling a new starter pack."),
                isPresented: $showingDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("Discard", role: .destructive) {
                    dismiss()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your unsaved starter pack changes will be lost.")
            }
            .alert("Couldn’t Save Starter Pack", isPresented: $showingErrorAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                if let errorMessage {
                    Text(errorMessage)
                } else {
                    Text("Something went wrong. Try again.", comment: "Fallback error message when saving a starter pack fails.")
                }
            }
            .task {
                await preloadEditStateIfNeeded()
            }
        }
    }
    
    private var navigationTitle: String {
        mode.title
    }

    private var loadingMessage: String {
        if case .createFromList = mode {
            return String(localized: "Loading the list’s people…", comment: "Progress message while loading list members to pre-fill a new starter pack.")
        }
        return String(localized: "Loading starter pack details…", comment: "Progress message while loading an existing starter pack for editing.")
    }

    private var preloadFailureTitle: String {
        if case .createFromList = mode {
            return String(localized: "Couldn’t Load List", comment: "Title when loading a list's members to pre-fill a starter pack fails.")
        }
        return String(localized: "Couldn’t Load Starter Pack", comment: "Title when loading an existing starter pack for editing fails.")
    }

    private var preloadFailureMessage: String {
        if case .createFromList = mode {
            return String(localized: "Couldn’t load this list’s people. Check your connection and try again.", comment: "Message when loading a list's members to pre-fill a starter pack fails.")
        }
        return String(localized: "Couldn’t load this starter pack’s people. Check your connection and try again.", comment: "Message when loading an existing starter pack's members fails.")
    }
    
    // MARK: - Step Indicator
    
    /// Shows every step's title when they fit on one line, and only the current step's title when
    /// they don't (large Dynamic Type sizes), so a title never wraps mid-word.
    private var stepIndicator: some View {
        ViewThatFits(in: .horizontal) {
            stepRow(showsAllTitles: true)
            stepRow(showsAllTitles: false)
        }
        .padding(.horizontal, Space.xxl)
    }

    private func canJump(to step: WizardStep) -> Bool {
        guard !isEditStateUnavailable, !isSubmitting else { return false }
        if isEditMode { return true }
        if step.rawValue <= currentStep.rawValue { return true }
        switch step {
        case .details:
            return true
        case .profiles:
            return draft.isNameValid && draft.isDescriptionValid
        case .feeds:
            return draft.isNameValid && draft.isDescriptionValid && draft.isProfilesValid
        }
    }
    
    private func stepRow(showsAllTitles: Bool) -> some View {
        HStack(spacing: Space.md) {
            ForEach(WizardStep.allCases) { step in
                let isCurrent = step == currentStep
                let isCompleted = !isCurrent && step.rawValue < currentStep.rawValue
                let isTappable = canJump(to: step)
                let showsTitle = showsAllTitles || isCurrent
                let stepIcon = isCompleted
                    ? "checkmark.circle.fill"
                    : "\(step.rawValue + 1).circle.fill"

                CatbirdChip(
                    title: showsTitle ? Text(step.title) : Text(step.rawValue + 1, format: .number),
                    systemImage: showsTitle ? stepIcon : nil,
                    isSelected: isCurrent,
                    size: .sm
                ) {
                    Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
                        currentStep = step
                    }
                }
                .disabled(!isTappable)
                .opacity(isTappable ? 1.0 : 0.55)
                .fixedSize()
                .accessibilityLabel(
                    Text(
                        "Step \(step.rawValue + 1) of \(WizardStep.allCases.count), \(step.title)",
                        comment: "VoiceOver label for a tappable starter pack wizard step pill."
                    )
                )

                if step.rawValue < WizardStep.allCases.count - 1 {
                    Capsule()
                        .fill(step.rawValue < currentStep.rawValue ? theme.accentChrome : theme.border(.subtle))
                        .frame(minWidth: Space.lg, maxWidth: .infinity)
                        .frame(height: Space.hairline)
                }
            }
        }
    }

    // MARK: - Bottom Action Bar

    private var bottomBar: some View {
        HStack(spacing: Space.md) {
            if currentStep.rawValue > 0 {
                Button {
                    Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
                        if let prevStep = WizardStep(rawValue: currentStep.rawValue - 1) {
                            currentStep = prevStep
                        }
                    }
                } label: {
                    Text("Back")
                }
                .buttonStyle(.catbird(.tonal, size: .md))
                .disabled(isSubmitting || isEditStateUnavailable)
            }
            
            Spacer()

            if isEditMode {
                if currentStep != .feeds {
                    Button {
                        Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
                            if let nextStep = WizardStep(rawValue: currentStep.rawValue + 1) {
                                currentStep = nextStep
                            }
                        }
                    } label: {
                        Text("Next")
                    }
                    .buttonStyle(.catbird(.tonal, size: .md))
                    .disabled(!isCurrentStepValid || isSubmitting || isEditStateUnavailable)
                }

                Button {
                    Task {
                        await finishWizard()
                    }
                } label: {
                    Text(submitButtonTitle)
                }
                .buttonStyle(.catbird(.primary, size: .md, isLoading: isSubmitting))
                .disabled(!draft.isValid || isSubmitting || isEditStateUnavailable)
            } else if currentStep == .feeds {
                Button {
                    Task {
                        await finishWizard()
                    }
                } label: {
                    Text(submitButtonTitle)
                }
                .buttonStyle(.catbird(.primary, size: .md, isLoading: isSubmitting))
                .disabled(!draft.isValid || isSubmitting || isEditStateUnavailable)
            } else {
                Button {
                    Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
                        if let nextStep = WizardStep(rawValue: currentStep.rawValue + 1) {
                            currentStep = nextStep
                        }
                    }
                } label: {
                    Text("Next")
                }
                .buttonStyle(.catbird(.primary, size: .md))
                .disabled(!isCurrentStepValid || isEditStateUnavailable)
            }
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.md)
        .background(theme.surface(.canvas))
        .overlay(alignment: .top) {
            CatbirdHairline()
        }
    }
    
    private var submitButtonTitle: String {
        switch mode {
        case .create, .createFromList:
            return String(localized: "Create Starter Pack", comment: "Action button to publish a new starter pack.")
        case .edit:
            return String(localized: "Save Changes", comment: "Action button to save edits to an existing starter pack.")
        }
    }
    
    /// Editing is blocked until the existing pack's people have loaded, so saving can never
    /// remove members just because they failed to load.
    private var isEditStateUnavailable: Bool {
        isPreloadingEdit || preloadFailed
    }

    private var isCurrentStepValid: Bool {
        switch currentStep {
        case .details:
            return draft.isNameValid && draft.isDescriptionValid
        case .profiles:
            return draft.isProfilesValid
        case .feeds:
            return draft.isFeedsValid
        }
    }
    
    // MARK: - Preloading for Edit Mode
    
    private func preloadEditStateIfNeeded() async {
        switch mode {
        case .create:
            return
        case .createFromList(let list):
            await preloadFromList(list)
        case .edit(let pack):
            await preloadFromExistingPack(pack)
        }
    }

    /// Seeds a new pack from a list. The list's first 150 people are included, the most a
    /// starter pack can hold.
    private func preloadFromList(_ list: AppBskyGraphDefs.ListView) async {
        guard let client = appState.atProtoClient else { return }

        isPreloadingEdit = true
        preloadFailed = false
        defer { isPreloadingEdit = false }

        do {
            let items = try await StarterPackService.shared.fetchAllMembers(client: client, listUri: list.uri)
            var seen = Set<String>()
            let profiles = items
                .filter { $0.subjectOptedOut != true }
                .map { Self.basicProfile(from: $0.subject) }
                .filter { seen.insert($0.did.didString()).inserted }
            let loadedDraft = StarterPackDraft(
                name: String(list.name.prefix(StarterPackDraft.maxNameLength)),
                description: String((list.description ?? "").prefix(StarterPackDraft.maxDescriptionLength)),
                profiles: Array(profiles.prefix(StarterPackDraft.maxProfilesCount)),
                feeds: []
            )
            self.draft = loadedDraft
            self.initialDraft = loadedDraft
        } catch {
            logger.error("Failed to load list members for a new starter pack: \(error.localizedDescription)")
            preloadFailed = true
        }
    }

    private func preloadFromExistingPack(_ pack: AppBskyGraphDefs.StarterPackView) async {
        guard let client = appState.atProtoClient else { return }
        
        isPreloadingEdit = true
        preloadFailed = false
        defer { isPreloadingEdit = false }
        
        // Extract metadata
        var initialName = ""
        var initialDesc = ""
        if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self) {
            initialName = starterpack.name
            initialDesc = starterpack.description ?? ""
        }
        
        let initialFeeds: [AppBskyFeedDefs.GeneratorView] = pack.feeds ?? []
        var initialProfiles: [AppBskyActorDefs.ProfileViewBasic] = []
        var optedOutDIDs: Set<DID> = []
        
        // Fetch all list items
        if let listUri = pack.list?.uri {
            do {
                let items = try await StarterPackService.shared.fetchAllMembers(client: client, listUri: listUri)
                optedOutDIDs = Set(items.filter { $0.subjectOptedOut == true }.map { $0.subject.did })
                initialProfiles = items.filter { !optedOutDIDs.contains($0.subject.did) }
                    .map { Self.basicProfile(from: $0.subject) }
            } catch {
                logger.error("Failed to preload starter pack members: \(error.localizedDescription)")
                preloadFailed = true
                return
            }
        }
        
        var loadedDraft = StarterPackDraft(
            name: initialName,
            description: initialDesc,
            profiles: initialProfiles,
            feeds: initialFeeds
        )
        loadedDraft.optedOutDIDs = optedOutDIDs
        self.draft = loadedDraft
        self.initialDraft = loadedDraft
    }

    private static func basicProfile(from subject: AppBskyActorDefs.ProfileView) -> AppBskyActorDefs.ProfileViewBasic {
        AppBskyActorDefs.ProfileViewBasic(
            did: subject.did,
            handle: subject.handle,
            displayName: subject.displayName,
            pronouns: subject.pronouns,
            avatar: subject.avatar,
            associated: subject.associated,
            viewer: subject.viewer,
            labels: subject.labels,
            createdAt: subject.createdAt,
            verification: subject.verification,
            status: subject.status,
            debug: subject.debug
        )
    }
    
    // MARK: - Submission
    
    private func finishWizard() async {
        guard let client = appState.atProtoClient else {
            errorMessage = String(
                localized: "You’re signed out. Sign in and try again.",
                comment: "Error when trying to save a starter pack while signed out."
            )
            showingErrorAlert = true
            return
        }
        let accountDID = appState.userDID
        guard draft.isValid else {
            errorMessage = draft.validationError
                ?? String(localized: "Check the starter pack’s details and try again.", comment: "Fallback validation error when saving a starter pack.")
            showingErrorAlert = true
            return
        }
        
        isSubmitting = true
        errorMessage = nil
        
        do {
            switch mode {
            case .create, .createFromList:
                logger.info("Creating starter pack...")
                let packUri = try await StarterPackService.shared.createStarterPack(
                    client: client,
                    draft: draft,
                    accountDID: accountDID
                )
                onCompletion?(packUri)
                dismiss()
                
            case .edit(let existingPack):
                logger.info("Updating starter pack...")
                try await StarterPackService.shared.updateStarterPack(
                    client: client,
                    starterPack: existingPack,
                    draft: draft,
                    accountDID: accountDID
                )
                onCompletion?(existingPack.uri)
                dismiss()
            }
        } catch {
            logger.error("Failed to save starter pack: \(error.localizedDescription)")
            errorMessage = UserFacingError.message(for: error, action: "save this starter pack")
                ?? String(localized: "Something went wrong. Try again.", comment: "Fallback error message when saving a starter pack fails.")
            showingErrorAlert = true
            isSubmitting = false
        }
    }
}

private struct StarterPackWizardInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}
