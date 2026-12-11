import SwiftUI

struct SettingsDestinationView: View {
    let target: SettingsTarget
    var body: some View {
        destination
            .modifier(SettingsDestinationInlineTitleModifier())
    }

    @ViewBuilder private var destination: some View {
        switch target.screen {
        case .home: SettingsView(isEmbedded: true)
        case .accountSecurity: AccountSecuritySettingsView(initialFocus: target.control)
        case .accountDetails: AccountSecuritySettingsView(initialFocus: target.control)
        case .automationLabel: AutomationLabelSettingsView()
        case .privacyInteractions: PrivacyInteractionsSettingsView(initialFocus: target.control)
        case .visibility: PrivacySecuritySettingsView(initialFocus: target.control)
        case .notifications: NotificationSettingsView(initialFocus: target.control)
        case .activitySubscriptions: ActivitySubscriptionsView()
        case .activityPrivacy: ActivityPrivacySettingsView(initialFocus: target.control)
        case .messages: ChatSettingsView(initialFocus: target.control, presentation: .navigation)
        case .defaultPostInteractions: DefaultPostInteractionSettingsView(initialFocus: target.control)
        case .feedsDiscovery: FeedsDiscoverySettingsView(initialFocus: target.control)
        case .feedFiltering: FeedFilterSettingsView(initialFocus: target.control)
        case .smartFilters: SmartFiltersManagementView()
        case .threads: ThreadSettingsView(initialFocus: target.control)
        case .discovery: DiscoverySettingsView(initialFocus: target.control)
        case .interests: InterestsSettingsView()
        case .intelligenceOnboarding: IntelligenceOnboardingHubView(initialFocus: target.control)
        case .originalsOnlyAccounts: OriginalsOnlyAccountsView()
        case .feedLibrary: FeedLibrarySettingsView()
        case .verification: VerificationSettingsView()
        case .askCatbird: AskCatbirdSettingsView(initialFocus: target.control)
        case .moderation: ModerationSettingsView(initialFocus: target.control)
        case .moderationInbox: ModerationInboxView()
        case .moderationInboxNotifications: ModerationInboxNotificationSettingsView()
        case .labelers: LabelerSettingsView(initialFocus: target.control)
        case .mutedAccounts: ModeratedAccountsSettingsView(kind: .muted)
        case .mutedThreads: MutedThreadsSettingsView()
        case .blockedAccounts: ModeratedAccountsSettingsView(kind: .blocked)
        case .mediaLinks: MediaLinksSettingsView(initialFocus: target.control)
        case .externalMedia: ExternalMediaPreferencesView(initialFocus: target.control)
        case .language: LanguageSettingsView(initialFocus: target.control)
        case .appearance: AppearanceSettingsView(initialFocus: target.control)
        case .appIcon: AppIconSettingsView()
        case .accessibility: AccessibilitySettingsView(initialFocus: target.control)
        case .textReadability: TextReadabilitySettingsView(initialFocus: target.control)
        case .helpAbout: HelpAboutSettingsView(initialFocus: target.control)
        case .supportCatbird: SupportCatbirdSettingsView(initialFocus: target.control)
        case .help: HelpAboutSettingsView(initialFocus: target.control)
        case .blueskyHelpCenter: HelpAboutSettingsView(initialFocus: .init(rawValue: "support.blueskyHelpCenter"))
        case .about: HelpAboutSettingsView(initialFocus: target.control)
        case .licenses: OpenSourceLicensesView()
        case .advanced: AdvancedSettingsHubView(initialFocus: target.control)
        case .providers: AdvancedSettingsView(initialFocus: target.control)
        case .troubleshooting: ChatTroubleshootingSettingsView(initialFocus: target.control)
        case .systemLogs:
            SystemLogView()
        case .cache: SettingsCacheView(initialFocus: target.control)
        }
    }
}

private struct SettingsDestinationInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

struct SettingsLink: View {
    let screen: SettingsScreenID
    private let customTitleText: LocalizedStringKey?
    private let customTitleString: String?
    private let summaryKey: LocalizedStringKey?
    private let summaryString: String?
    let systemImage: String
    let family: SettingsIconFamily
    var control: SettingsControlID? = nil

    init(
        screen: SettingsScreenID,
        summary: LocalizedStringKey? = nil,
        systemImage: String,
        family: SettingsIconFamily,
        control: SettingsControlID? = nil
    ) {
        self.screen = screen
        self.customTitleText = nil
        self.customTitleString = nil
        self.summaryKey = summary
        self.summaryString = nil
        self.systemImage = systemImage
        self.family = family
        self.control = control
    }

    @_disfavoredOverload
    init(
        screen: SettingsScreenID,
        title: String? = nil,
        summary: String? = nil,
        systemImage: String,
        family: SettingsIconFamily,
        control: SettingsControlID? = nil
    ) {
        self.screen = screen
        self.customTitleText = nil
        self.customTitleString = title
        self.summaryKey = nil
        self.summaryString = summary
        self.systemImage = systemImage
        self.family = family
        self.control = control
    }

    var body: some View {
        NavigationLink(value: SettingsTarget(screen: screen, control: control)) {
            if let customTitleText {
                SettingsNavigationRow(title: customTitleText, summary: summaryKey, systemImage: systemImage, family: family)
            } else if let summaryKey, customTitleString == nil {
                SettingsNavigationRow(title: screen.title, summary: summaryKey, systemImage: systemImage, family: family)
            } else {
                SettingsNavigationRow(title: customTitleString ?? screen.title, summary: summaryString, systemImage: systemImage, family: family)
            }
        }
    }
}
