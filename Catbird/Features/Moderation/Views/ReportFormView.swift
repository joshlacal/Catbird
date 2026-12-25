import SwiftUI
import Petrel

/// Top-level categories for ATProto/Ozone moderation reporting
enum ReportCategory: String, CaseIterable, Identifiable {
    case misleading = "misleading"
    case harassment = "harassment"
    case violence = "violence"
    case sexual = "sexual"
    case childSafety = "childSafety"
    case selfHarm = "selfHarm"
    case ruleBreaking = "ruleBreaking"
    case other = "other"
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .misleading: return String(localized: "Misleading, Spam, or Scams", comment: "Moderation report category title.")
        case .harassment: return String(localized: "Harassment & Hate", comment: "Moderation report category title.")
        case .violence: return String(localized: "Violence & Physical Harm", comment: "Moderation report category title.")
        case .sexual: return String(localized: "Adult & Sexual Content", comment: "Moderation report category title.")
        case .childSafety: return String(localized: "Child Safety", comment: "Moderation report category title.")
        case .selfHarm: return String(localized: "Self-Harm & Eating Disorders", comment: "Moderation report category title.")
        case .ruleBreaking: return String(localized: "Rule Breaking & Security", comment: "Moderation report category title.")
        case .other: return String(localized: "Other Issue", comment: "Moderation report category title.")
        }
    }
    
    var subtitle: String {
        switch self {
        case .misleading: return String(localized: "Spam, bots, fake accounts, or impersonation", comment: "Moderation report category subtitle.")
        case .harassment: return String(localized: "Bullying, hate speech, threats, or doxxing", comment: "Moderation report category subtitle.")
        case .violence: return String(localized: "Graphic violence, threats, or violent extremism", comment: "Moderation report category subtitle.")
        case .sexual: return String(localized: "Nudity, sexual activity, or non-consensual content", comment: "Moderation report category subtitle.")
        case .childSafety: return String(localized: "Child exploitation, grooming, or abuse (Bluesky Official)", comment: "Moderation report category subtitle.")
        case .selfHarm: return String(localized: "Suicide, self-injury, or eating disorder promotion", comment: "Moderation report category subtitle.")
        case .ruleBreaking: return String(localized: "Malware, prohibited goods, or ban evasion", comment: "Moderation report category subtitle.")
        case .other: return String(localized: "Any other reason not listed above", comment: "Moderation report category subtitle.")
        }
    }
    
    var iconName: String {
        switch self {
        case .misleading: return "exclamationmark.triangle.fill"
        case .harassment: return "hand.raised.fill"
        case .violence: return "bolt.shield.fill"
        case .sexual: return "eye.slash.fill"
        case .childSafety: return "person.badge.shield.checkmark.fill"
        case .selfHarm: return "heart.slash.fill"
        case .ruleBreaking: return "shield.slash.fill"
        case .other: return "ellipsis.circle.fill"
        }
    }
    
    var iconColor: Color {
        switch self {
        case .misleading: return .orange
        case .harassment: return .red
        case .violence: return .red
        case .sexual: return .pink
        case .childSafety: return .blue
        case .selfHarm: return .purple
        case .ruleBreaking: return .gray
        case .other: return .secondary
        }
    }
    
    var reasons: [(reason: ComAtprotoModerationDefs.ReasonType, title: String, description: String)] {
        let entries: [(ComAtprotoModerationDefs.ReasonType, String)]
        switch self {
        case .misleading:
            entries = [
                (.toolsozonereportdefsreasonmisleadingspam, String(localized: "Excessive unwanted posts, mentions, or automated junk", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonmisleadingbot, String(localized: "Automated account operating without disclosure or maliciously", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonmisleadingimpersonation, String(localized: "Pretending to be another person or organization", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonmisleadingscam, String(localized: "Financial scams, phishing, or deceptive links", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonmisleadingelections, String(localized: "False voting dates, polling info, or suppression", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonmisleadingother, String(localized: "Other deceptive behavior", comment: "Moderation report reason description."))
            ]
        case .harassment:
            entries = [
                (.toolsozonereportdefsreasonharassmenttargeted, String(localized: "Persistent bullying, stalking, or targeted abuse", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonharassmenthatespeech, String(localized: "Attacks based on protected identity, race, religion, gender", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonharassmentdoxxing, String(localized: "Posting private personal information without consent", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonharassmenttroll, String(localized: "Inciting mob harassment or coordinated bad-faith attacks", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonharassmentother, String(localized: "Other forms of harassment", comment: "Moderation report reason description."))
            ]
        case .violence:
            entries = [
                (.toolsozonereportdefsreasonviolencethreats, String(localized: "Statements expressing intent to inflict serious harm", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonviolencegraphiccontent, String(localized: "Depictions of severe injury, bloodshed, or death", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonviolenceglorification, String(localized: "Praising or celebrating violent acts", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonviolenceextremistcontent, String(localized: "Promotion of violent extremist groups (Bluesky Official)", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonviolencetrafficking, String(localized: "Trafficking or forced labor", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonviolenceanimal, String(localized: "Abuse or harm directed toward animals", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonviolenceother, String(localized: "Other violent or threatening content", comment: "Moderation report reason description."))
            ]
        case .sexual:
            entries = [
                (.toolsozonereportdefsreasonsexualncii, String(localized: "Intimate photos or videos shared without consent", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonsexualdeepfake, String(localized: "Manipulated sexual imagery or generative explicit media", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonsexualunlabeled, String(localized: "Adult or sexually explicit content posted without adult content labels", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonsexualabusecontent, String(localized: "Depiction or promotion of sexual violence", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonsexualanimal, String(localized: "Sexual acts involving animals", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonsexualother, String(localized: "Other explicit or inappropriate sexual content", comment: "Moderation report reason description."))
            ]
        case .childSafety:
            entries = [
                (.toolsozonereportdefsreasonchildsafetycsam, String(localized: "Zero-tolerance CSAM content (Official Bluesky Moderation)", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonchildsafetygroom, String(localized: "Predatory behavior targeting minors (Official Bluesky Moderation)", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonchildsafetyprivacy, String(localized: "Exposing private details or images of minors", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonchildsafetyharassment, String(localized: "Targeted harassment or bullying of a minor", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonchildsafetyother, String(localized: "Other risks to child safety", comment: "Moderation report reason description."))
            ]
        case .selfHarm:
            entries = [
                (.toolsozonereportdefsreasonselfharmcontent, String(localized: "Encouragement or instruction for self-injury or suicide", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonselfharmed, String(localized: "Promotion or glorification of disordered eating", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonselfharmstunts, String(localized: "Extremely hazardous challenges or stunts", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonselfharmsubstances, String(localized: "Encouraging lethal or high-risk drug abuse", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonselfharmother, String(localized: "Other self-harm concerns", comment: "Moderation report reason description."))
            ]
        case .ruleBreaking:
            entries = [
                (.toolsozonereportdefsreasonrulesitesecurity, String(localized: "Hacking, credential harvesting, malware, or exploits", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonruleprohibitedsales, String(localized: "Illegal sales of drugs, weapons, or regulated items", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonrulebanevasion, String(localized: "Operating an account to evade an active ban", comment: "Moderation report reason description.")),
                (.toolsozonereportdefsreasonruleother, String(localized: "Other violation of platform terms", comment: "Moderation report reason description."))
            ]
        case .other:
            entries = [
                (.comatprotomoderationdefsreasonother, String(localized: "Any other violation or concern", comment: "Moderation report reason description."))
            ]
        }
        return entries.map { (reason: $0.0, title: ModerationInboxCopy.reportReason($0.0), description: $0.1) }
    }
}

/// View for submitting reports for content or users via a multi-step wizard
struct ReportFormView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.catbirdTheme) private var theme
    @Environment(AppState.self) private var appState
    @State private var reportingService: ReportingService
    
    // Wizard step state pushed via NavigationStack path for native Back + swipe-back
    enum WizardStep: Hashable {
        case selectReason(ReportCategory)
        case nciiBranch
        case reviewAndSubmit
        case submitted
    }
    
    @State private var navigationPath: [WizardStep] = []
    @State private var selectedCategory: ReportCategory?
    @State private var selectedReason: ComAtprotoModerationDefs.ReasonType = .comatprotomoderationdefsreasonother
    @State private var selectedReasonTitle: String = ModerationInboxCopy.reportReason(.comatprotomoderationdefsreasonother)
    @State private var customReason: String = ""
    @State private var selectedLabeler: AppBskyLabelerDefs.LabelerViewDetailed?
    @State private var availableLabelers: [AppBskyLabelerDefs.LabelerViewDetailed] = []
    @State private var isLoadingLabelers = false
    @State private var includeVideoTimestamp: Bool = false
    
    // UI state
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var showingLabelerPicker = false
    @State private var didSubmitReport = false
    @State private var didDeliverCompletion = false
    
    // Post-report follow-up (Mute / Block) state
    @State private var reportedProfile: AppBskyActorDefs.ProfileViewBasic?
    @State private var isMutingAuthor = false
    @State private var didMuteAuthor = false
    @State private var didBlockAuthor = false
    @State private var isBlockingAuthorFallback = false
    @State private var followUpError: String?
    @State private var showingBlockSheet = false
    @State private var showingFallbackBlockAlert = false
    
    private let subject: ComAtprotoModerationCreateReport.InputSubjectUnion
    private let contentDescription: String
    private let videoTimestamp: Double?
    private let onComplete: ((Bool) -> Void)?
    private let expectedAccountDID: String?
    
    init(
        reportingService: ReportingService,
        subject: ComAtprotoModerationCreateReport.InputSubjectUnion,
        contentDescription: String,
        videoTimestamp: Double? = nil,
        expectedAccountDID: String? = nil,
        onComplete: ((Bool) -> Void)? = nil
    ) {
        self.subject = subject
        self.contentDescription = contentDescription
        self.expectedAccountDID = expectedAccountDID
        if let videoTimestamp = videoTimestamp {
            self.videoTimestamp = videoTimestamp
        } else if case .comAtprotoRepoStrongRef(let strongRef) = subject {
            let uriString = strongRef.uri.uriString()
            let cidString = strongRef.cid.string
            self.videoTimestamp = VideoPlaybackPositionProvider.shared.getPosition(forSubject: uriString)
                ?? VideoPlaybackPositionProvider.shared.getPosition(forSubject: cidString)
        } else {
            self.videoTimestamp = nil
        }
        self.onComplete = onComplete
        self._reportingService = State(initialValue: reportingService)
    }

    private var reportedAccountDID: String? {
        let did: String?
        switch subject {
        case .comAtprotoAdminDefsRepoRef(let repoRef):
            did = repoRef.did.didString()
        case .comAtprotoRepoStrongRef(let strongRef):
            let authority = strongRef.uri.authority
            did = authority.hasPrefix("did:") ? authority : nil
        case .unexpected:
            did = nil
        }
        guard let did, !did.isEmpty, did != appState.userDID else { return nil }
        return did
    }

    private var reportedAccountLabel: String {
        if let handle = reportedProfile?.handle.description, !handle.isEmpty {
            return "@\(handle)"
        }
        if let atRange = contentDescription.range(of: "@") {
            let tail = contentDescription[atRange.lowerBound...]
            let token = tail.prefix { !$0.isWhitespace && $0 != ")" && $0 != "," }
            if token.count > 1 {
                return String(token)
            }
        }
        return String(localized: "this account", comment: "Fallback account label in post-report Mute/Block buttons")
    }
    
    var body: some View {
    // The last page is built when it opens, and what `body` doesn’t read itself would be out of date there.
    let review = reviewAndSubmitView
        NavigationStack(path: $navigationPath) {
            categorySelectionView
                .scrollContentBackground(.hidden)
                .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
                .navigationTitle("Report")
                .modifier(ReportInlineTitleModifier())
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                        .disabled(isSubmitting)
                    }
                }
                .navigationDestination(for: WizardStep.self) { step in
          destinationView(for: step, review: review)
                        .scrollContentBackground(.hidden)
                        .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
                        .modifier(ReportInlineTitleModifier())
                }
        }
        .sheet(isPresented: $showingLabelerPicker) {
            LabelerPickerView(
                availableLabelers: eligibleLabelers,
                selectedLabeler: $selectedLabeler
            )
            .modifier(ReportLabelerSheetDetentsModifier())
        }
        .sheet(isPresented: $showingBlockSheet) {
            if let profile = reportedProfile {
                BlockAccountView(
                    profile: profile,
                    onConfirmBlock: {
                        await blockReportedAccount(did: profile.did.didString())
                    }
                )
            }
        }
        .alert("Block \(reportedAccountLabel)?", isPresented: $showingFallbackBlockAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Block", role: .destructive) {
                if let targetDID = reportedAccountDID {
                    Task {
                        isBlockingAuthorFallback = true
                        _ = await blockReportedAccount(did: targetDID)
                        isBlockingAuthorFallback = false
                    }
                }
            }
        } message: {
            Text("You won’t see each other’s posts, they won’t be able to follow you, and any shared encrypted chats will be left.")
        }
        .interactiveDismissDisabled(isSubmitting)
        .task {
            await loadLabelers()
        }
        .onDisappear {
            if didSubmitReport && !didDeliverCompletion {
                didDeliverCompletion = true
                onComplete?(true)
            }
        }
    }

    @ViewBuilder
  private func destinationView(for step: WizardStep, review: some View) -> some View {
        switch step {
        case .selectReason(let category):
            reasonSelectionView(category: category)
                .navigationTitle("Select Reason")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        case .nciiBranch:
            nciiBranchView
                .navigationTitle("Intimate Imagery Report")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        case .reviewAndSubmit:
      review
                .navigationTitle("Review & Submit")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(isSubmitting)
                    }
                }
        case .submitted:
            submittedView
                .navigationTitle("Report Submitted")
                .navigationBarBackButtonHidden(true)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { finishReportFlow() }
                    }
                }
        }
    }
    
    // MARK: - Step 1: Category Selection
    
    private var categorySelectionView: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Reporting")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(theme.text(.secondary))
                    Text(contentDescription)
                        .appFont(AppTextRole.headline)
                }
                .padding(.vertical, Space.xs)
            }
            
            Section("Why are you reporting this?") {
                ForEach(ReportCategory.allCases) { category in
                    Button {
                        handleCategoryTap(category)
                    } label: {
                        HStack(spacing: Space.md) {
                            Image(systemName: category.iconName)
                                .appFont(AppTextRole.title3)
                                .foregroundStyle(category.iconColor)
                                .frame(width: IconSize.lg)
                            
                            VStack(alignment: .leading, spacing: Space.hairline) {
                                Text(category.title)
                                    .appFont(AppTextRole.body)
                                    .foregroundStyle(theme.text(.primary))
                                Text(category.subtitle)
                                    .appFont(AppTextRole.caption)
                                    .foregroundStyle(theme.text(.secondary))
                            }
                            
                            Spacer()
                            
                            Image(systemName: "chevron.forward")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(theme.text(.tertiary))
                        }
                        .padding(.vertical, Space.xs)
                        .frame(minHeight: ControlHeight.minHitTarget)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
    }

    private func handleCategoryTap(_ category: ReportCategory) {
        selectedCategory = category
        let reasons = category.reasons
        if reasons.count == 1, let single = reasons.first {
            selectReason(single.reason, title: single.title)
        } else {
            navigationPath.append(.selectReason(category))
        }
    }

    private func selectReason(_ reason: ComAtprotoModerationDefs.ReasonType, title: String) {
        selectedReason = reason
        selectedReasonTitle = title
        if let labeler = selectedLabeler, !isEligible(labeler, for: reason) {
            selectedLabeler = availableLabelers.first { isEligible($0, for: reason) }
        }
        if ReportingService.isNCIIReason(reason) {
            navigationPath.append(.nciiBranch)
        } else {
            if ReportingService.isBlueskyOnlyReason(reason) {
                if let bsky = availableLabelers.first(where: { $0.creator.did.didString() == ReportingService.officialBlueskyDID }) {
                    selectedLabeler = bsky
                }
            }
            navigationPath.append(.reviewAndSubmit)
        }
    }
    
    // MARK: - Step 2: Reason Selection
    
    private func reasonSelectionView(category: ReportCategory) -> some View {
        Form {
            Section(category.title) {
                ForEach(category.reasons, id: \.reason.rawValue) { item in
                    Button {
                        selectReason(item.reason, title: item.title)
                    } label: {
                        HStack(spacing: Space.sm) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text(item.title)
                                    .appFont(AppTextRole.body.weight(.medium))
                                    .foregroundStyle(theme.text(.primary))
                                Text(item.description)
                                    .appFont(AppTextRole.caption)
                                    .foregroundStyle(theme.text(.secondary))
                            }
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(theme.text(.tertiary))
                        }
                        .padding(.vertical, Space.xs)
                        .frame(minHeight: ControlHeight.minHitTarget)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
    }
    
    // MARK: - Step 3: NCII Branching
    
    private var nciiBranchView: some View {
        Form {
            Section("Non-Consensual Intimate Imagery") {
                Text("Are you shown in this image or video, or are you an authorized representative of the person shown?")
                    .appFont(AppTextRole.subheadline)
                    .padding(.vertical, Space.xs)
                
                Button {
                    if let url = URL(string: "https://blueskyweb.zendesk.com/hc/en-us/requests/new?ticket_form_id=24729188849421") {
                        openURL(url)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack {
                            Text("Yes — Open Official Removal Request")
                                .appFont(AppTextRole.body.weight(.semibold))
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                        }
                        Text("Opens the official Bluesky emergency takedown request form.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .padding(.vertical, Space.xs)
                }
                
                Button {
                    navigationPath.append(.reviewAndSubmit)
                } label: {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("No — Report on Behalf of Someone Else")
                            .appFont(AppTextRole.body.weight(.medium))
                        Text("Continue submitting an in-app report for moderator review.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .padding(.vertical, Space.xs)
                }
            }
        }
    }
    
    // MARK: - Step 4: Review & Submit
    
    private var isBlueskyOnly: Bool {
        ReportingService.isBlueskyOnlyReason(selectedReason)
    }
    
    private var reviewAndSubmitView: some View {
        Form {
            Section("Subject") {
                Text(contentDescription)
                    .appFont(AppTextRole.body)
            }
            
            Section("Reason") {
                HStack {
                    Text("Violation")
                    Spacer()
                    Text(selectedReasonTitle)
                        .foregroundStyle(theme.text(.secondary))
                }
            }
            
            Section("Moderation Service") {
                if isBlueskyOnly {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack {
                            Text("Official Bluesky Moderation")
                                .appFont(AppTextRole.body.weight(.medium))
                            Spacer()
                            Image(systemName: "checkmark.shield.fill")
                                .foregroundStyle(theme.accentChrome)
                        }
                        Text("Child safety and violent extremism reports are always routed directly to official Bluesky safety teams.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .padding(.vertical, Space.hairline)
                } else if isLoadingLabelers && availableLabelers.isEmpty {
                    HStack {
                        Text("Loading moderation services…")
                        Spacer()
                        ProgressView()
                    }
                } else if eligibleLabelers.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("Official Bluesky Moderation")
                            .appFont(AppTextRole.body.weight(.medium))
                        Text("Your other moderation services couldn’t be loaded, so this report will go to Bluesky.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .padding(.vertical, Space.hairline)
                    Button("Try Again") {
                        Task { await loadLabelers() }
                    }
                } else {
                    Button {
                        showingLabelerPicker = true
                    } label: {
                        HStack {
                            Text("Service")
                            Spacer()
                            let displayName = selectedLabeler?.creator.handle.description == "moderation.bsky.app"
                                ? String(localized: "Official Bluesky Moderation", comment: "Display name for Bluesky's official moderation service.")
                                : (selectedLabeler?.creator.displayName ?? selectedLabeler?.creator.handle.description ?? String(localized: "Select", comment: "Placeholder to select a moderation service."))
                            Text(displayName)
                                .foregroundStyle(theme.text(.secondary))
                            Image(systemName: "chevron.up.chevron.down")
                                .appFont(AppTextRole.caption2)
                                .foregroundStyle(theme.text(.tertiary))
                        }
                    }
                }
            }
            
            // Video timestamp toggle (if available and >= 1 second, and submitting to official labeler)
            if let timestamp = videoTimestamp, timestamp >= 1.0, (selectedLabeler == nil || selectedLabeler?.creator.did.didString() == ReportingService.officialBlueskyDID) {
                Section("Video Attachment") {
                    Toggle("Include video timestamp (\(formatTimestamp(timestamp)))", isOn: $includeVideoTimestamp)
                        .tint(theme.accentChrome)
                    Text("Helps moderators jump directly to the reported section of the video.")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(theme.text(.secondary))
                }
            }
            
            Section("Additional Details (Optional)") {
                TextField("Add any extra context for moderators (optional)", text: $customReason, axis: .vertical)
                    .lineLimit(3...6)
            }
            
            if let errorMessage = errorMessage {
                Section {
                    CatbirdNotice(tone: .danger, message: Text(errorMessage))
                }
                .listRowBackground(Color.clear)
            }
            
            Section {
                Button {
                    Task {
                        await submitReport()
                    }
                } label: {
                    Text("Submit Report")
                }
                .disabled(!isBlueskyOnly && isLoadingLabelers)
                .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isSubmitting))
                .listRowBackground(Color.clear)
            }
        }
    }

    // MARK: - Step 5: Completion & Optional Mute/Block

    private var submittedView: some View {
        Form {
            Section {
                VStack(alignment: .center, spacing: Space.md) {
                    Image(systemName: "checkmark.circle.fill")
                        .catbirdSymbol(.hero)
                        .foregroundStyle(theme.semantic(.success))
                        .accessibilityHidden(true)

                    Text("Report Submitted")
                        .appFont(AppTextRole.title2.weight(.semibold))
                        .foregroundStyle(theme.text(.primary))
                        .multilineTextAlignment(.center)

                    Text("Thank you for your report. Moderators will review it. You can follow its status in Settings › Moderation › Moderation Inbox.")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(theme.text(.secondary))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Space.lg)
            }

            if let targetDID = reportedAccountDID {
                Section {
                    Button {
                        Task { await muteReportedAccount(did: targetDID) }
                    } label: {
                        HStack(spacing: Space.sm) {
                            Label(
                                didMuteAuthor
                                    ? String(localized: "Muted \(reportedAccountLabel)", comment: "Post-report confirmation label after muting reported user")
                                    : String(localized: "Mute \(reportedAccountLabel)", comment: "Post-report quick action to mute reported user"),
                                systemImage: didMuteAuthor ? "checkmark.circle.fill" : "speaker.slash"
                            )
                            .appFont(AppTextRole.body)
                            .foregroundStyle(didMuteAuthor ? theme.semantic(.success) : theme.text(.primary))
                            Spacer()
                            if isMutingAuthor {
                                ProgressView()
                            }
                        }
                        .frame(minHeight: ControlHeight.minHitTarget)
                    }
                    .disabled(didMuteAuthor || isMutingAuthor || didBlockAuthor)

                    Button(role: .destructive) {
                        if reportedProfile != nil {
                            showingBlockSheet = true
                        } else {
                            showingFallbackBlockAlert = true
                        }
                    } label: {
                        HStack(spacing: Space.sm) {
                            Label(
                                didBlockAuthor
                                    ? String(localized: "Blocked \(reportedAccountLabel)", comment: "Post-report confirmation label after blocking reported user")
                                    : String(localized: "Block \(reportedAccountLabel)", comment: "Post-report quick action to block reported user"),
                                systemImage: didBlockAuthor ? "checkmark.circle.fill" : "person.crop.circle.badge.xmark"
                            )
                            .appFont(AppTextRole.body)
                            .foregroundStyle(didBlockAuthor ? theme.semantic(.success) : theme.semantic(.danger))
                            Spacer()
                            if isBlockingAuthorFallback {
                                ProgressView()
                            }
                        }
                        .frame(minHeight: ControlHeight.minHitTarget)
                    }
                    .disabled(didBlockAuthor || isBlockingAuthorFallback)

                    if let followUpError {
                        CatbirdNotice(tone: .warning, message: Text(followUpError))
                    }
                } header: {
                    Text("Additional Actions")
                } footer: {
                    Text("Muting hides their posts from your feeds. Blocking prevents all interaction and leaves shared encrypted chats.")
                }
                .task(id: targetDID) {
                    await loadReportedProfile(did: targetDID)
                }
            }

            Section {
                Button {
                    finishReportFlow()
                } label: {
                    Text("Done")
                }
                .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
                .listRowBackground(Color.clear)
            }
        }
    }

    private func finishReportFlow() {
        if didSubmitReport && !didDeliverCompletion {
            didDeliverCompletion = true
            onComplete?(true)
        }
        dismiss()
    }

    private func loadReportedProfile(did: String) async {
        guard reportedProfile == nil, let client = appState.atProtoClient else { return }
        do {
            let (code, profile) = try await client.app.bsky.actor.getProfile(
                input: .init(actor: ATIdentifier(string: did))
            )
            if (200..<300).contains(code), let profile {
                reportedProfile = AppBskyActorDefs.ProfileViewBasic(
                    did: profile.did,
                    handle: profile.handle,
                    displayName: profile.displayName,
                    pronouns: profile.pronouns,
                    avatar: profile.avatar,
                    associated: profile.associated,
                    viewer: profile.viewer,
                    labels: profile.labels,
                    createdAt: profile.createdAt,
                    verification: profile.verification,
                    status: profile.status,
                    debug: nil
                )
            }
        } catch {
            // Keep fallback label when profile cannot be fetched.
        }
    }

    private func muteReportedAccount(did: String) async {
        guard !isMutingAuthor, !didMuteAuthor else { return }
        isMutingAuthor = true
        followUpError = nil
        defer { isMutingAuthor = false }
        do {
            let muted = try await appState.graphManager.mute(did: did)
            if muted {
                didMuteAuthor = true
            } else {
                followUpError = String(localized: "Couldn’t mute \(reportedAccountLabel). Try again.", comment: "Error when muting from post-report screen fails")
            }
        } catch {
            followUpError = UserFacingError.message(for: error, action: "mute this account")
                ?? String(localized: "Couldn’t mute \(reportedAccountLabel). Try again.", comment: "Error when muting from post-report screen fails")
        }
    }

    private func blockReportedAccount(did: String) async -> Bool {
        followUpError = nil
        do {
            if let coordinator = appState.mlsBlockCoordinator {
                try await coordinator.block(did: did)
            } else {
                guard try await appState.graphManager.block(did: did) else {
                    followUpError = String(localized: "Couldn’t block \(reportedAccountLabel). Try again.", comment: "Error when blocking from post-report screen fails")
                    return false
                }
            }
            didBlockAuthor = true
            return true
        } catch {
            followUpError = UserFacingError.message(for: error, action: "block this account")
                ?? String(localized: "Couldn’t block \(reportedAccountLabel). Try again.", comment: "Error when blocking from post-report screen fails")
            return false
        }
    }
    
    // MARK: - Helpers & Actions
    
    private func formatTimestamp(_ seconds: Double) -> String {
        let totalSeconds = Int(floor(seconds))
        return Duration.seconds(totalSeconds).formatted(.time(pattern: .minuteSecond))
    }
    
    /// Services that accept this kind of report for this subject. The official Bluesky service
    /// accepts every report; for others, missing `reasonTypes`/`subjectTypes`/`subjectCollections`
    /// means no restriction.
    private var eligibleLabelers: [AppBskyLabelerDefs.LabelerViewDetailed] {
        availableLabelers.filter { isEligible($0, for: selectedReason) }
    }
    
    private func isEligible(
        _ labeler: AppBskyLabelerDefs.LabelerViewDetailed,
        for reason: ComAtprotoModerationDefs.ReasonType
    ) -> Bool {
        if labeler.creator.did.didString() == ReportingService.officialBlueskyDID {
            return true
        }
        if let reasonTypes = labeler.reasonTypes,
           !reasonTypes.contains(where: { $0.rawValue == reason.rawValue }) {
            return false
        }
        
        let subjectType: ComAtprotoModerationDefs.SubjectType
        var collection: String?
        switch subject {
        case .comAtprotoAdminDefsRepoRef:
            subjectType = .account
        case .comAtprotoRepoStrongRef(let strongRef):
            subjectType = .record
            collection = strongRef.uri.collection
        case .unexpected:
            return true
        }
        
        if let subjectTypes = labeler.subjectTypes,
           !subjectTypes.contains(where: { $0.rawValue == subjectType.rawValue }) {
            return false
        }
        if let collections = labeler.subjectCollections, let collection,
           !collections.contains(where: { $0.description == collection }) {
            return false
        }
        return true
    }
    
    private func loadLabelers() async {
        isLoadingLabelers = true
        defer { isLoadingLabelers = false }
        
        availableLabelers = (try? await reportingService.getSubscribedLabelers()) ?? []
        
        if selectedLabeler.map({ !isEligible($0, for: selectedReason) }) ?? true {
            selectedLabeler = eligibleLabelers.first
        }
    }
    
    private func submitReport() async {
        isSubmitting = true
        errorMessage = nil
        
        let timestampSeconds: Int? = (includeVideoTimestamp && videoTimestamp != nil) ? Int(floor(videoTimestamp!)) : nil
        // Bluesky-only reasons, or no reachable alternative service, go to Bluesky's moderators
        let targetLabelerDid: String
        if !isBlueskyOnly, let labeler = selectedLabeler, isEligible(labeler, for: selectedReason) {
            targetLabelerDid = labeler.creator.did.didString()
        } else {
            targetLabelerDid = ReportingService.officialBlueskyDID
        }
        
        do {
            let success = try await reportingService.submitReport(
                subject: subject,
                reasonType: selectedReason,
                reason: customReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : customReason.trimmingCharacters(in: .whitespacesAndNewlines),
                labelerDid: targetLabelerDid,
                videoTimestampSeconds: timestampSeconds,
                expectedAccountDID: expectedAccountDID
            )
            
            if success {
                didSubmitReport = true
                navigationPath.append(.submitted)
            } else {
                errorMessage = String(localized: "Couldn’t send your report. Try again.", comment: "Error when submitting a moderation report fails.")
            }
        } catch {
            errorMessage = UserFacingError.message(for: error, action: "send your report")
        }
        
        isSubmitting = false
    }
}

private struct ReportInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

private struct ReportLabelerSheetDetentsModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.presentationDetents([.medium, .large])
        #else
        content
        #endif
    }
}
