import SwiftUI

/// The single Help & About page: help links, legal links, optional tips, and app info.
struct HelpAboutSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    let initialFocus: SettingsControlID?
    @State private var supportStore: SupportTipStore
    @State private var confirmingWelcomeAgain = false
    @State private var isShowingWelcomeReplay = false
    @State private var isShowingSupportSheet = false

    @MainActor init(initialFocus: SettingsControlID? = nil, supportStore: SupportTipStore? = nil) {
        self.initialFocus = initialFocus
        self._supportStore = State(initialValue: supportStore ?? .shared)
    }

    var body: some View {
        SettingsFocusedForm(initialFocus: initialFocus) {
            helpSection
            legalSection
            SupportCatbirdSection(supportStore: supportStore)
            aboutSection
        }
        .navigationTitle("Help & About")
        .modifier(HelpAboutInlineTitleModifier())
        .task { await supportStore.loadProducts() }
        .refreshable { await supportStore.loadProducts(forceReload: true) }
        .sheet(isPresented: $isShowingSupportSheet) {
            SupportReportSheet(mlsRuntimeAllowed: appState.isMLSRuntimeAllowed)
        }
        .sheet(isPresented: $isShowingWelcomeReplay) {
            WelcomeOnboardingView(isReplay: true, initialStep: 0)
                .applyAppStateEnvironment(appState)
                .environment(sceneContext)
        }
        .confirmationDialog("Show Welcome Again", isPresented: $confirmingWelcomeAgain, titleVisibility: .visible) {
            Button("Show Welcome Now") { isShowingWelcomeReplay = true }
            Button("Show Welcome Next Time I Open Catbird") {
                appState.onboardingManager.resetAllOnboarding(for: appState.userDID)
                appState.toastManager.show(ToastItem(
                    message: String(localized: "The welcome screens will appear the next time you open Catbird.", comment: "Toast shown after choosing to show the welcome screens again."),
                    icon: "sparkles"
                ))
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Show the welcome screens now, or reset them so they appear the next time you open Catbird. This applies to this account and this device.")
        }
    }

    // MARK: - Sections

    private var helpSection: some View {
        Section("Get Help") {
            Button {
                isShowingSupportSheet = true
            } label: {
                SettingsNavigationRow(
                    title: "Report a Problem",
                    summary: "Collect redacted diagnostics and device info",
                    systemImage: "ladybug",
                    family: .support
                )
            }
            .settingsControl(.init(rawValue: "support.reportProblem"))
            if let contactURL {
                externalLinkRow("Contact Catbird Support", summary: "Questions or problems with Catbird", systemImage: "envelope", destination: contactURL)
                    .settingsControl(.init(rawValue: "support.contactSupport"))
            }
            externalLinkRow("Bluesky Help Center", summary: "Answers about using Bluesky", systemImage: "questionmark.bubble", destination: Self.blueskyHelpCenterURL)
                .settingsControl(.init(rawValue: "support.blueskyHelpCenter"))
            externalLinkRow("Contact Bluesky Support", summary: "Account and network problems", systemImage: "lifepreserver", destination: Self.blueskySupportURL)
            if let serviceStatusURL = LegalConfig.serviceStatusURL {
                externalLinkRow("Catbird Service Status", systemImage: "waveform.path.ecg", destination: serviceStatusURL)
            }
            externalLinkRow("Bluesky Network Status", summary: "Check whether Bluesky is having problems", systemImage: "antenna.radiowaves.left.and.right", destination: Self.blueskyStatusURL)
        }
    }

    private var legalSection: some View {
        Section("Legal") {
            externalLinkRow("Terms of Service", systemImage: "doc.text", destination: CommunityStandards.termsOfServiceURL)
                .settingsControl(.init(rawValue: "support.termsOfService"))
            externalLinkRow(
                "Privacy Policy", systemImage: "hand.raised",
                destination: LegalConfig.privacyPolicyURL ?? URL(string: "https://bsky.social/about/support/privacy-policy")!)
                .settingsControl(.init(rawValue: "support.privacyPolicy"))
            externalLinkRow("Bluesky Community Guidelines", systemImage: "person.2", destination: CommunityStandards.communityGuidelinesURL)
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: Bundle.main.appVersionString)
                .settingsControl(.init(rawValue: "support.version"))
            SettingsLink(screen: .licenses, systemImage: "doc.text", family: .support)
            Button { confirmingWelcomeAgain = true } label: {
                SettingsNavigationRow(
                    title: "Show Welcome Again",
                    summary: "Replay the welcome screens",
                    systemImage: "sparkles", family: .support)
            }
            .accessibilityIdentifier("support.rerunWelcomeOnboarding")
            .settingsControl(.init(rawValue: "support.replayTips"))
        } header: {
            Text("About")
        } footer: {
            Text("Catbird is an independent client and is not affiliated with Bluesky PBC.")
        }
    }

    // MARK: - Links

    private static let blueskyHelpCenterURL = URL(string: "https://bsky.social/about/support")!
    private static let blueskySupportURL = URL(string: "https://blueskyweb.zendesk.com/hc/en-us")!
    private static let blueskyStatusURL = URL(string: "https://status.bsky.app")!

    /// A configured support page, or an email link when only an address is configured.
    private var contactURL: URL? {
        if let supportURL = LegalConfig.supportURL { return supportURL }
        guard let email = LegalConfig.supportEmail else { return nil }
        return URL(string: "mailto:\(email)")
    }

    /// A link that leaves Catbird: it shows an external-link glyph, not a navigation chevron.
    private func externalLinkRow(_ title: LocalizedStringKey, summary: LocalizedStringKey? = nil, systemImage: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack {
                SettingsNavigationRow(title: title, summary: summary, systemImage: systemImage, family: .support)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(Color.secondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint("Opens outside Catbird")
    }
}

private struct HelpAboutInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

#Preview {
  AsyncPreviewContent { _ in
    NavigationStack {
      HelpAboutSettingsView()
    }
  }
}
