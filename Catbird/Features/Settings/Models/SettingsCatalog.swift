import Foundation

/// Stable, non-localized identity for a retained setting, never a preference value.
public struct SettingsControlID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public enum SettingsScreenID: String, CaseIterable, Sendable {
    case home, accountSecurity, accountDetails, automationLabel, privacyInteractions, visibility
    case notifications, activitySubscriptions, activityPrivacy, messages, defaultPostInteractions
    case feedsDiscovery, feedFiltering, smartFilters, threads, discovery, interests, intelligenceOnboarding, originalsOnlyAccounts, feedLibrary, verification, askCatbird
    case moderation, moderationInbox, moderationInboxNotifications, labelers, mutedAccounts, mutedThreads, blockedAccounts
    case mediaLinks, externalMedia, language, appearance, appIcon, accessibility, textReadability
    case helpAbout, supportCatbird, help, blueskyHelpCenter, about, licenses, advanced, providers, troubleshooting, systemLogs, cache

    var title: String {
        switch self {
        case .home: String(localized: "Settings", comment: "Navigation title for the root Settings screen.")
        case .accountSecurity: String(localized: "Account", comment: "Settings category title.")
        case .accountDetails: String(localized: "Account", comment: "Settings screen title.")
        case .automationLabel: String(localized: "Automation Label", comment: "Settings screen title for bot/automation account label.")
        case .privacyInteractions: String(localized: "Privacy", comment: "Settings category title.")
        case .visibility: String(localized: "Profile Visibility", comment: "Settings screen title.")
        case .notifications: String(localized: "Notifications", comment: "Settings category title.")
        case .activitySubscriptions: String(localized: "Activity Alerts", comment: "Settings screen title for post notification subscriptions.")
        case .activityPrivacy: String(localized: "Who Can Get Alerts About Your Posts", comment: "Settings screen title.")
        case .messages: String(localized: "Messages", comment: "Settings category title.")
        case .defaultPostInteractions: String(localized: "Default Replies & Quotes", comment: "Settings screen title.")
        case .feedsDiscovery: String(localized: "Feeds", comment: "Settings category title.")
        case .feedFiltering: String(localized: "Feed Filtering", comment: "Settings screen title.")
        case .smartFilters: String(localized: "Smart Filters", comment: "Settings screen title for Smart Filters management.")
        case .threads: String(localized: "Threads", comment: "Settings screen title.")
        case .discovery: String(localized: "Discovery", comment: "Settings screen title.")
        case .interests: String(localized: "Your Interests", comment: "Settings screen title.")
        case .intelligenceOnboarding: String(localized: "Find Communities", comment: "Settings screen title.")
        case .originalsOnlyAccounts: String(localized: "Hidden Reposts", comment: "Settings screen title.")
        case .feedLibrary: String(localized: "Feed Library", comment: "Settings screen title.")
        case .verification: String(localized: "Verification Badges", comment: "Settings screen title.")
        case .askCatbird: String(localized: "Ask Catbird", comment: "Settings screen title.")
        case .moderation: String(localized: "Moderation", comment: "Settings category title.")
        case .moderationInbox: String(localized: "Moderation Inbox", comment: "Settings screen title for moderation notices, appeals, and account standing.")
        case .moderationInboxNotifications: String(localized: "Moderation Inbox Notifications", comment: "Settings screen title for Moderation Inbox notification preferences.")
        case .labelers: String(localized: "Moderation Services", comment: "Settings screen title.")
        case .mutedAccounts: String(localized: "Muted Accounts", comment: "Settings screen title.")
        case .mutedThreads: String(localized: "Muted Threads", comment: "Settings screen title.")
        case .blockedAccounts: String(localized: "Blocked Accounts", comment: "Settings screen title.")
        case .mediaLinks: String(localized: "Media & Links", comment: "Settings category title.")
        case .externalMedia: String(localized: "External Media Permissions", comment: "Settings screen title.")
        case .language: String(localized: "Language", comment: "Settings category title.")
        case .appearance: String(localized: "Appearance", comment: "Settings category title.")
        case .appIcon: String(localized: "App Icon", comment: "Settings screen title.")
        case .accessibility: String(localized: "Accessibility", comment: "Settings category title.")
        case .textReadability: String(localized: "Text & Readability", comment: "Settings screen title.")
        case .helpAbout: String(localized: "Help & About", comment: "Settings category title.")
        case .supportCatbird: String(localized: "Support Catbird", comment: "Settings screen title for optional tips supporting Catbird.")
        case .help: String(localized: "Get Help", comment: "Settings screen title.")
        case .blueskyHelpCenter: String(localized: "Bluesky Help Center", comment: "Settings screen title.")
        case .about: String(localized: "About", comment: "Settings screen title.")
        case .licenses: String(localized: "Open Source Licenses", comment: "Settings screen title.")
        case .advanced: String(localized: "Advanced", comment: "Settings category title.")
        case .providers: String(localized: "Servers", comment: "Settings screen title.")
        case .troubleshooting: String(localized: "Troubleshooting", comment: "Settings screen title.")
        case .systemLogs: String(localized: "System Logs", comment: "Settings screen title.")
        case .cache: String(localized: "Image & Web Cache", comment: "Settings screen title.")
        }
    }
}

public struct SettingsTarget: Hashable, Sendable {
    public let screen: SettingsScreenID
    public let control: SettingsControlID?
    public init(screen: SettingsScreenID, control: SettingsControlID? = nil) {
        self.screen = screen
        self.control = control
    }
}

struct SettingsSearchEntry: Identifiable {
    let title: String
    let breadcrumb: String
    let scope: String
    let aliases: [String]
    let target: SettingsTarget
    var id: SettingsTarget { target }
}

/// Only retained controls are indexed. Account names, muted words and private list contents are excluded.
enum SettingsCatalog {
    static var homeGroups: [(String, [SettingsScreenID])] {
        [
            (String(localized: "Your Account", comment: "Settings home section header."), [.accountSecurity, .privacyInteractions, .notifications, .messages]),
            (String(localized: "Your Feeds & Safety", comment: "Settings home section header."), [.feedsDiscovery, .askCatbird, .moderation, .mediaLinks]),
            (String(localized: "Look & Feel", comment: "Settings home section header."), [.appearance, .accessibility, .language]),
            (String(localized: "Help", comment: "Settings home section header."), [.supportCatbird, .helpAbout, .advanced])
        ]
    }

    private static var hasAppLanguageControl: Bool {
        #if os(iOS)
        return true
        #else
        return InterfaceLanguagePreferences.availableLanguages().count > 1
        #endif
    }

    static let entries: [SettingsSearchEntry] = {
        let currentAccountScope = String(localized: "Current account", comment: "Settings search scope label.")
        let thisDeviceScope = String(localized: "This device", comment: "Settings search scope label.")
        let appScope = String(localized: "App", comment: "Settings search scope label.")
        let newPostsScope = String(localized: "New posts", comment: "Settings search scope label.")

        var rows: [SettingsSearchEntry] = []
        func add(_ title: String, _ screen: SettingsScreenID, _ control: String?, _ breadcrumb: String, _ scope: String = currentAccountScope, _ aliases: [String] = []) {
            rows.append(SettingsSearchEntry(title: title, breadcrumb: breadcrumb, scope: scope, aliases: aliases,
                target: SettingsTarget(screen: screen, control: control.map { SettingsControlID(rawValue: $0) })))
        }
        for (_, screens) in homeGroups {
            for screen in screens {
                let scope: String
                switch screen {
                case .helpAbout, .supportCatbird: scope = appScope
                case .accountSecurity, .advanced: scope = String(localized: "Account and this device", comment: "Settings search scope label.")
                case .notifications: scope = String(localized: "Account and device permission", comment: "Settings search scope label.")
                case .language: scope = hasAppLanguageControl ? String(localized: "App language on this device; reading for current account", comment: "Settings search scope label for Language.") : currentAccountScope
                case .appearance: scope = String(localized: "Account preferences; app icon on this device", comment: "Settings search scope label.")
                case .accessibility: scope = String(localized: "Account preferences and system accommodations", comment: "Settings search scope label.")
                case .askCatbird: scope = String(localized: "Model & history for current account; Quiet Assists on this device", comment: "Settings search scope label.")
                default: scope = currentAccountScope
                }
                let aliases: [String]
                switch screen {
                case .accountSecurity: aliases = ["Account & Security", "Account Details", "login", "sign in"]
                case .privacyInteractions: aliases = ["Privacy & Interactions", "visibility", "attribution"]
                case .notifications: aliases = ["push", "badge", "alerts"]
                case .messages: aliases = ["Direct Messages & Group Invitations", "Encrypted Chat", "DM", "chat", "invites"]
                case .feedsDiscovery: aliases = ["Feeds & Discovery", "timeline", "threads", "discovery"]
                case .askCatbird: aliases = ["Ask Catbird", "AI", "assistant", "copilot", "Private Cloud Compute", "On Device", "writing tools", "history"]
                case .supportCatbird: aliases = ["Support Catbird", "tip", "tip jar", "donate", "sponsor", "leave a tip", "support developer"]
                case .helpAbout: aliases = ["support", "contact", "about", "get help", "About & Support"]
                case .advanced: aliases = ["servers", "cache", "storage", "troubleshooting"]
                case .language: aliases = ["app language", "interface language", "UI language", "reading languages"]
                default: aliases = []
                }
                add(screen.title, screen, nil, SettingsScreenID.home.title, scope, aliases)
            }
        }
        add(String(localized: "Handle", comment: "Settings search entry for Bluesky handle / username."), .accountSecurity, "account.handle", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Handle", "username"])
    let providerScope = String(localized: "Provider website", comment: "Settings search scope label.")
    add(
      String(localized: "Hosting Provider", comment: "Settings search entry."), .accountSecurity, "account.management",
      SettingsScreenID.accountSecurity.title, providerScope,
      ["Manage Hosted Account", "hosted account", "sign-in codes", "2FA", "change handle"])
    add(
      String(localized: "App Passwords", comment: "Settings search entry."), .accountSecurity, "account.appPasswords",
      SettingsScreenID.accountSecurity.title, providerScope,
      ["app password", "create app password", "revoke app password"])
    add(
      String(localized: "Account Email", comment: "Settings search entry."), .accountSecurity, "account.email",
      SettingsScreenID.accountSecurity.title, providerScope, ["change email", "verification", "verify email"])
    add(
      String(localized: "Reset Password", comment: "Settings search entry."), .accountSecurity, "account.recovery",
      SettingsScreenID.accountSecurity.title, providerScope, ["account recovery", "forgot password", "change password"])
    add(
      String(localized: "Require App Unlock", comment: "Settings search entry."), .accountSecurity, "account.appLock",
      SettingsScreenID.accountSecurity.title, thisDeviceScope,
      [
        "Require App Unlock", "app lock", "Face ID", "Touch ID", "biometrics",
        "passcode", "password", "timeout", "auto-lock", "auto lock", "lock now"
      ])
        add(String(localized: "Chat Backup & Recovery", comment: "Settings search entry."), .accountSecurity, "account.labyrinthBackup", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Chat Backup & Recovery", "Encrypted Chat Backups", "Encrypted Spaces Backup", "Labyrinth Backup & Device Pairing", "Labyrinth", "backup", "passkey", "recovery code", "link device", "restore"])
        add(String(localized: "Devices", comment: "Settings search entry."), .accountSecurity, "account.mlsDevices", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Devices", "Authorized Devices", "devices", "MLS devices", "link device", "approve device", "revoke device"])
        add(SettingsScreenID.automationLabel.title, .automationLabel, nil, SettingsScreenID.accountSecurity.title, currentAccountScope, ["Automation Label", "bot"])
        add(String(localized: "Download Your Posts and Data", comment: "Settings search entry."), .accountSecurity, "account.export", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Download Your Posts and Data", "Export Public Account Data", "export", "CAR", "backup"])
        add(String(localized: "Deactivate Account", comment: "Settings search entry."), .accountSecurity, "account.deactivate", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Deactivate Account", "temporary break", "pause account", "hide account", "deactivate"])
        add(String(localized: "Delete Account", comment: "Settings search entry."), .accountSecurity, "account.delete", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Delete Account", "account deletion options", "remove account", "close account", "erase"])
        add(String(localized: "Sync Drafts with Bluesky", comment: "Settings search entry."), .accountSecurity, "account.draftSync", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Sync Drafts with Bluesky", "drafts", "draft sync", "cloud drafts"])
        add(String(localized: "Erase Catbird Data", comment: "Settings search entry."), .accountSecurity, "account.erase", SettingsScreenID.accountSecurity.title, thisDeviceScope, ["Erase Catbird Data", "erase", "reset app", "clear data", "wipe"])
        add(String(localized: "Sign Out", comment: "Settings search entry."), .accountSecurity, "account.signOut", SettingsScreenID.accountSecurity.title, currentAccountScope, ["Sign Out", "log out", "logout", "sign off"])
        add(SettingsScreenID.defaultPostInteractions.title, .defaultPostInteractions, nil, SettingsScreenID.privacyInteractions.title, newPostsScope, ["Default Replies & Quotes", "reply permissions", "quote permissions"])
        add(String(localized: "Who Can Message You", comment: "Settings search entry."), .messages, "privacy.messages", SettingsScreenID.messages.title, currentAccountScope, ["Who Can Message You", "Direct Messages & Group Invitations", "Chat Settings", "DM", "chat", "invites", "group invitations"])
        add(String(localized: "Encrypted Messages From", comment: "Settings search entry."), .messages, "privacy.encryptedMessages", SettingsScreenID.messages.title, currentAccountScope, ["Encrypted Messages From", "encrypted chat privacy", "MLS message requests", "who can send encrypted messages"])
        add(String(localized: "Encrypted Chat", comment: "Settings search entry."), .messages, "messages.encryptedChat", SettingsScreenID.messages.title, currentAccountScope, ["Encrypted Chat", "Turn Off Encrypted Chat", "Disable MLS Encrypted Chat", "MLS", "end-to-end"])
        add(
            String(localized: "Scan Encrypted Chat Images", comment: "Settings search entry."),
            .messages,
            "messages.sensitiveContentScanning",
            SettingsScreenID.messages.title,
            currentAccountScope,
            [
                "Scan Encrypted Chat Images", "Encrypted Chat Safety", "sensitive content",
                "sensitive", "scan", "blur", "on-device scanning", "encrypted chat images"
            ]
        )
        if ChatSmartReplyPreference.isAvailable {
            add(String(localized: "Smart Reply in Encrypted Chats", comment: "Settings search entry."), .messages, "messages.encryptedSmartReply", SettingsScreenID.messages.title, thisDeviceScope, ["Smart Reply in Encrypted Chats", "Smart Reply", "reply suggestions", "suggested replies", "Apple Intelligence", "keyboard suggestions"])
        }
        add(String(localized: "Chat Checkup", comment: "Settings search entry."), .messages, "messages.chatCheckup", SettingsScreenID.messages.title, thisDeviceScope, ["Chat Checkup", "fix chat", "chat problems", "repair encrypted chat", "chat not working"])
        add(String(localized: "Chat Diagnostics", comment: "Settings search entry."), .troubleshooting, "troubleshooting.chatDiagnostics", SettingsScreenID.troubleshooting.title, thisDeviceScope, ["Chat Diagnostics", "diagnostics", "chat problems", "Export Chat Data"])
        add(String(localized: "Reset Encrypted Chat on This Device", comment: "Settings search entry."), .troubleshooting, "troubleshooting.resetEncryptedChat", SettingsScreenID.troubleshooting.title, thisDeviceScope, ["Reset Encrypted Chat on This Device", "reset", "chat problems", "Delete Chat Account"])
        add(SettingsScreenID.troubleshooting.title, .troubleshooting, nil, SettingsScreenID.advanced.title, thisDeviceScope, ["Troubleshooting", "reset", "diagnostics", "Diagnostics", "App Diagnostics", "chat problems", "fix", "Report a Problem"])
        add(SettingsScreenID.activityPrivacy.title, .activityPrivacy, "privacy.activitySubscriptions", SettingsScreenID.privacyInteractions.title, currentAccountScope, ["Who Can Subscribe to My Posts", "Who Can Subscribe", "post notifications", "activity privacy", "subscribers", "who may subscribe"])
        add(String(localized: "Visible to Signed-Out Visitors", comment: "Settings search entry."), .visibility, "privacy.loggedOutVisibility", "\(SettingsScreenID.privacyInteractions.title) › \(SettingsScreenID.visibility.title)", currentAccountScope, ["Visible to Signed-Out Visitors", "logged out", "public profile"])
        add(String(localized: "Ask Apps to Exclude My Posts from Recommendations", comment: "Settings search entry."), .visibility, "privacy.algorithmicVisibility", "\(SettingsScreenID.privacyInteractions.title) › \(SettingsScreenID.visibility.title)", currentAccountScope, ["Ask Apps to Exclude My Posts from Recommendations", "algorithmic recommendations", "hide posts", "discovery"])
        add(String(localized: "Credit Repost Discovery", comment: "Settings search entry."), .visibility, "privacy.attribution", "\(SettingsScreenID.privacyInteractions.title) › \(SettingsScreenID.visibility.title)", currentAccountScope, ["Credit Repost Discovery", "Visibility & Attribution", "attribution"])
        add(String(localized: "Allow Adult Content", comment: "Settings search entry."), .moderation, "moderation.adultContent", SettingsScreenID.moderation.title, currentAccountScope, ["Adult Content", "Enable Adult Content", "NSFW", "turn off adult content"])
        // Builtin content filters use the names and control ids the Moderation screen shows.
        let contentFilterAliases: [String: [String]] = [
            "porn": ["NSFW", "porn", "explicit", "sexual"], "sexual": ["suggestive", "sexual"],
            "graphic-media": ["gore", "violence", "graphic"], "nudity": ["nudity", "nude", "artistic"]]
        for identifier in ContentFilterSettings.builtinIdentifiers {
            guard let definition = ModerationLabelDefinition.builtin(forLabelValue: identifier) else { continue }
            add(ModerationPresentation.name(for: definition), .moderation, ContentFilterSettings.controlID(for: identifier).rawValue,
                SettingsScreenID.moderation.title, currentAccountScope, contentFilterAliases[identifier] ?? [])
        }
        add(String(localized: "Muted Words & Tags", comment: "Settings search entry."), .moderation, "moderation.mutedWords", SettingsScreenID.moderation.title, currentAccountScope, ["Muted Words & Tags", "mute", "hashtags", "muted words"])
        add(SettingsScreenID.labelers.title, .labelers, "moderation.labelers", SettingsScreenID.moderation.title, currentAccountScope, ["Moderation Services", "labelers", "labels"])
        add(String(localized: "Block & Mute Lists", comment: "Settings search entry."), .moderation, "moderation.lists", SettingsScreenID.moderation.title, currentAccountScope, ["Block & Mute Lists", "Moderation Lists", "moderation lists", "lists", "block list", "mute list"])
        add(SettingsScreenID.moderationInbox.title, .moderationInbox, nil, SettingsScreenID.moderation.title, currentAccountScope, ["Moderation Inbox", "appeal", "strikes", "account standing", "reports", "inbox", "suspension", "notices"])
        add(SettingsScreenID.mutedAccounts.title, .mutedAccounts, nil, SettingsScreenID.moderation.title, currentAccountScope, ["Muted Accounts", "mute people"])
        add(SettingsScreenID.mutedThreads.title, .mutedThreads, nil, SettingsScreenID.moderation.title, currentAccountScope, ["Muted Threads", "mute thread", "unmute thread", "threads", "notifications"])
        add(SettingsScreenID.blockedAccounts.title, .blockedAccounts, nil, SettingsScreenID.moderation.title, currentAccountScope, ["Blocked Accounts", "block people"])
        let feedFilterRows: [(String, String, [String])] = [
            (String(localized: "Hide Replies", comment: "Settings search entry."), "replies", ["Hide Replies", "replies"]),
            (String(localized: "Hide Replies to People You Don’t Follow", comment: "Settings search entry."), "unfollowedReplies", ["Hide Replies to People You Don’t Follow", "unfollowed replies"]),
            (String(localized: "Minimum Likes for Replies", comment: "Settings search entry."), "replyLikeThreshold", ["Minimum Likes for Replies", "reply like threshold"]),
            (String(localized: "Hide Reposts", comment: "Settings search entry."), "reposts", ["Hide Reposts", "reposts"]),
            (String(localized: "Hide Quote Posts", comment: "Settings search entry."), "quotes", ["Hide Quote Posts", "quotes"]),
            (String(localized: "Post Types", comment: "Settings search entry."), "contentType", ["Post Types", "content type", "text only", "media only"]),
            (String(localized: "Hide Link Posts", comment: "Settings search entry."), "hideLinkPosts", ["Hide Link Posts", "links"]),
            (String(localized: "Hide Posts with Blocked Quotes", comment: "Settings search entry."), "hideBlockedQuotes", ["Hide Posts with Blocked Quotes", "blocked quotes", "blocked embeds", "blocked"]),
            (String(localized: "Hide Reply-Gated Posts", comment: "Settings search entry."), "hideReplyGatedPosts", ["Hide Reply-Gated Posts", "reply gated", "reply disabled", "threadgate"]),
            (String(localized: "Hide Repeated Parent Posts", comment: "Settings search entry."), "duplicates", ["Hide Repeated Parent Posts", "duplicate posts"])
        ]
        for (title, id, aliases) in feedFilterRows {
            add(title, .feedFiltering, "feed.\(id)", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.feedFiltering.title)", currentAccountScope, aliases)
        }
        let threadRows: [(String, String, [String])] = [
            (String(localized: "Reply Order", comment: "Settings search entry."), "threadSort", ["Reply Order", "thread sort"]),
            (
                String(localized: "Prioritize Followed Accounts", comment: "Settings search entry."),
                "prioritizeFollowedUsers",
                [
                    "Prioritize Followed Accounts", "prioritize followed", "followed",
                    "followed accounts", "replies from followed", "Prioritize Users I Follow"
                ]
            ),
            (String(localized: "Threaded Reply Layout", comment: "Settings search entry."), "threadLayout", ["Threaded Reply Layout", "thread layout"]),
            (String(localized: "Load Author-Hidden Replies Automatically", comment: "Settings search entry."), "hiddenReplies", ["Load Author-Hidden Replies Automatically", "hidden replies"])
        ]
        for (title, id, aliases) in threadRows { add(title, .threads, "feed.\(id)", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.threads.title)", currentAccountScope, aliases) }
        add(String(localized: "Show Trending Topics", comment: "Settings search entry."), .discovery, "feed.trendingTopics", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.discovery.title)", currentAccountScope, ["Show Trending Topics", "trending"])
        add(String(localized: "Show Trending Videos", comment: "Settings search entry."), .discovery, "feed.trendingVideos", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.discovery.title)", currentAccountScope, ["Show Trending Videos", "trending"])
        if CatbirdFeatures.live {
            add(String(localized: "Show Live Event Banners", comment: "Settings search entry."), .discovery, "feed.liveEventBanners", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.discovery.title)", currentAccountScope, ["Show Live Event Banners", "live events", "live banners", "events"])
        }
        add(SettingsScreenID.interests.title, .interests, nil, "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.discovery.title)", currentAccountScope, ["Your Interests", "topics"])
        add(SettingsScreenID.intelligenceOnboarding.title, .intelligenceOnboarding, nil, SettingsScreenID.feedsDiscovery.title, currentAccountScope, ["Catbird Intelligence", "scene explorer", "onboarding", "communities", "tune feed", "intelligence", "taste duels", "starting lineup"])
        add(String(localized: "Browse Topics and Groups", comment: "Settings search entry."), .intelligenceOnboarding, "intel.sceneExplorer", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.intelligenceOnboarding.title)", currentAccountScope, ["Browse Topics and Groups", "Explore Scenes & Build Lineup", "scenes", "communities", "onboarding"])
        add(String(localized: "Pick Feeds and Accounts", comment: "Settings search entry."), .intelligenceOnboarding, "intel.startingLineup", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.intelligenceOnboarding.title)", currentAccountScope, ["Pick Feeds and Accounts", "starting lineup", "suggestions"])
        add(String(localized: "Browse Feed Directory", comment: "Settings search entry."), .intelligenceOnboarding, "intel.feedStorefront", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.intelligenceOnboarding.title)", currentAccountScope, ["Browse Feed Directory", "feed storefront", "find feeds"])
        add(String(localized: "Tune Your Feed", comment: "Settings search entry."), .intelligenceOnboarding, "intel.tasteCalibration", "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.intelligenceOnboarding.title)", currentAccountScope, ["Tune Your Feed", "Recalibrate Taste & Feed Pace", "taste duels", "pace", "repost tamer"])
        add(SettingsScreenID.originalsOnlyAccounts.title, .originalsOnlyAccounts, nil, "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.feedFiltering.title)", currentAccountScope, ["Hidden Reposts", "Originals-Only Accounts", "repost tamer", "tamed", "originals only", "mute reposts", "muted reposts"])
        add(SettingsScreenID.smartFilters.title, .smartFilters, "feed.smartFilters", SettingsScreenID.feedsDiscovery.title, currentAccountScope, ["Smart Filters", "AI filters", "feed filter rules", "natural language filters"])
    #if os(iOS)
      add(
        String(localized: "Use Classic Following"), .feedsDiscovery, "feed.classicFollowing",
        SettingsScreenID.feedsDiscovery.title, thisDeviceScope,
        ["old following", "classic timeline", "legacy", "new posts"])
      add(
        String(localized: "Use Classic Notifications"), .notifications, "notifications.classicTimeline",
        SettingsScreenID.notifications.title, thisDeviceScope,
        ["old notifications", "classic timeline", "legacy", "mentions", "grouping"])
      add(
        String(
          localized: "Keep My Place",
          comment: "Settings search entry for the reading position in Following and lists."
        ),
        .feedsDiscovery, "feed.keepPlace", SettingsScreenID.feedsDiscovery.title, thisDeviceScope,
        ["Following", "lists", "timeline", "scroll position", "remember", "resume", "pull to refresh"]
      )
    #endif
        add(SettingsScreenID.feedLibrary.title, .feedLibrary, nil, SettingsScreenID.feedsDiscovery.title, currentAccountScope, ["Feed Library", "saved feeds", "pin", "reorder"])
        add(SettingsScreenID.verification.title, .verification, nil, SettingsScreenID.moderation.title, currentAccountScope, ["Verification Badges"])
        add(String(localized: "Default Model", comment: "Settings search entry."), .askCatbird, "askCatbird.modelRoute", SettingsScreenID.askCatbird.title, String(localized: "Current account on this device", comment: "Settings search scope label."), ["Default Model", "Private Cloud Compute", "On Device", "Ask Catbird", "AI"])
        add(String(localized: "Long-Thread Summary Pill", comment: "Settings search entry."), .askCatbird, "askCatbird.threadSummarizePill", SettingsScreenID.askCatbird.title, thisDeviceScope, ["Long-Thread Summary Pill", "summarize", "thread summary", "TL;DR", "Ask Catbird"])
        add(String(localized: "Composer Writing Tools", comment: "Settings search entry."), .askCatbird, "askCatbird.composerWritingTools", SettingsScreenID.askCatbird.title, thisDeviceScope, ["Composer Writing Tools", "writing tools", "draft", "split thread", "Ask Catbird"])
        add(String(localized: "Catch-Up Prompt After Time Away", comment: "Settings search entry."), .askCatbird, "askCatbird.catchUpPrompt", SettingsScreenID.askCatbird.title, thisDeviceScope, ["Catch-Up Prompt After Time Away", "catch up", "digest", "unread", "Ask Catbird"])
        add(String(localized: "Browse All Conversations", comment: "Settings search entry."), .askCatbird, "askCatbird.history", SettingsScreenID.askCatbird.title, String(localized: "Current account on this device", comment: "Settings search scope label."), ["Browse All Conversations", "history", "past chats", "Ask Catbird"])
        add(String(localized: "Clear All History", comment: "Settings search entry."), .askCatbird, "askCatbird.clearHistory", SettingsScreenID.askCatbird.title, String(localized: "Current account on this device", comment: "Settings search scope label."), ["Clear All History", "delete history", "clear chats", "Ask Catbird"])
        for (title, id, aliases) in [
            (String(localized: "Autoplay Videos", comment: "Settings search entry."), "autoplayVideos", ["Autoplay Videos", "playback"]),
            (String(localized: "Open Links In-App", comment: "Settings search entry."), "openLinks", ["Open Links In-App", "browser", "Safari"]),
            (String(localized: "Enable Embedded Players", comment: "Settings search entry."), "embeddedPlayers", ["Enable Embedded Players", "YouTube", "Spotify"])
        ] { add(title, .mediaLinks, "media.\(id)", SettingsScreenID.mediaLinks.title, currentAccountScope, aliases) }
        add(String(localized: "Allow or Block All Providers", comment: "Settings search entry."), .externalMedia, "media.setAll", "\(SettingsScreenID.mediaLinks.title) › \(SettingsScreenID.externalMedia.title)", currentAccountScope, ["Allow or Block All Providers", "all providers", "consent"])
        add(SettingsScreenID.externalMedia.title, .externalMedia, "media.providerPermissions", SettingsScreenID.mediaLinks.title, currentAccountScope, ["External Media Permissions", "YouTube", "Spotify", "consent", "providers"])
        for (providerName, id) in [("YouTube", "youtube"), ("YouTube Shorts", "youtubeShorts"), ("Vimeo", "vimeo"), ("Twitch", "twitch"), ("Spotify", "spotify"), ("Apple Music", "appleMusic"), ("SoundCloud", "soundcloud"), ("GIPHY", "giphy"), ("Tenor", "tenor"), ("Klipy", "klipy"), ("Flickr", "flickr"), ("Bandcamp", "bandcamp")] {
            add(String(localized: "\(providerName) Playback Permission", comment: "Settings search entry for external media provider consent — variable is the provider brand name."), .externalMedia, "media.provider.\(id)", "\(SettingsScreenID.mediaLinks.title) › \(SettingsScreenID.externalMedia.title)", currentAccountScope, [providerName, "\(providerName) Playback Permission", "consent", "allow", "block"])
        }
        let notificationRows: [(String, String, [String])] = [
            (String(localized: "Push Alerts on This Device", comment: "Settings search entry."), "push", ["Push Alerts on This Device", "push notifications"]),
            (String(localized: "Open System Notification Settings", comment: "Settings search entry."), "systemPermission", ["Open System Notification Settings", "system permission"]),
      (
        String(localized: "Automated Accounts", comment: "Settings search entry."), "filterAutomatedAccounts",
        ["Automated Accounts", "bots", "recommended notification filter"]
      ),
      (
        String(localized: "Filter Suspected Spam", comment: "Settings search entry."), "filterSuspectedSpam",
        ["Filter Suspected Spam", "spam notifications", "notification filter"]
      ),
            (String(localized: "Direct Message Push Alerts", comment: "Settings search entry."), "messages", ["Direct Message Push Alerts", "message notifications", "direct messages", "DM"]),
            (String(localized: "Mentions", comment: "Settings search entry."), "mention", ["Mentions"]),
            (String(localized: "Replies", comment: "Settings search entry."), "reply", ["Replies"]),
            (String(localized: "Likes", comment: "Settings search entry."), "like", ["Likes"]),
            (String(localized: "New Followers", comment: "Settings search entry."), "follow", ["New Followers", "follows"]),
            (String(localized: "Reposts", comment: "Settings search entry."), "repost", ["Reposts"]),
            (String(localized: "Quotes", comment: "Settings search entry."), "quote", ["Quotes"]),
            (String(localized: "Likes of Your Reposts", comment: "Settings search entry."), "likeViaRepost", ["Likes of Your Reposts", "likes via repost"]),
            (String(localized: "Reposts of Your Reposts", comment: "Settings search entry."), "repostViaRepost", ["Reposts of Your Reposts", "reposts via repost"]),
            (String(localized: "Posts from Your Subscriptions", comment: "Settings search entry."), "subscribedPost", ["Posts from Your Subscriptions", "subscribed posts"]),
            (String(localized: "Starter Pack Signups", comment: "Settings search entry."), "starterpackJoined", ["Starter Pack Signups", "starter pack joins"]),
            (String(localized: "Account Verified", comment: "Settings search entry."), "verified", ["Account Verified", "verified activity"]),
            (String(localized: "Verification Removed", comment: "Settings search entry."), "unverified", ["Verification Removed", "unverified activity"])
        ]
        for (title, id, aliases) in notificationRows {
            add(title, .notifications, "notifications.\(id)", SettingsScreenID.notifications.title, id == "systemPermission" ? thisDeviceScope : currentAccountScope, ["push", "alerts"] + aliases)
        }
        add(SettingsScreenID.activitySubscriptions.title, .activitySubscriptions, nil, SettingsScreenID.notifications.title, currentAccountScope, ["Activity Alerts", "People I Subscribe To", "post notification subscriptions", "people you subscribe to", "activity alerts"])
        add(SettingsScreenID.moderationInboxNotifications.title, .moderationInboxNotifications, "notifications.moderationInbox", "\(SettingsScreenID.notifications.title) › \(SettingsScreenID.moderationInbox.title)", currentAccountScope, ["Moderation Inbox Notifications", "Inbox Notifications", "moderation alerts", "report notifications", "appeal notifications", "label notifications"])
        for (title, id, englishTitle) in [
            (String(localized: "App Theme", comment: "Settings search entry."), "theme", "App Theme"),
            (String(localized: "Dark Mode Style", comment: "Settings search entry."), "darkMode", "Dark Mode Style"),
            (String(localized: "Accent Color", comment: "Settings search entry."), "accent", "Accent Color"),
            (String(localized: "Reset Appearance", comment: "Settings search entry."), "reset", "Reset Appearance")
        ] {
            add(title, .appearance, "appearance.\(id)", SettingsScreenID.appearance.title, currentAccountScope, [englishTitle])
        }
        for (title, id, englishTitle) in [
            (String(localized: "Font Style", comment: "Settings search entry."), "fontStyle", "Font Style"),
            (String(localized: "App Text Size", comment: "Settings search entry."), "fontSize", "App Text Size"),
            (String(localized: "Line Spacing", comment: "Settings search entry."), "lineSpacing", "Line Spacing"),
            (String(localized: "Letter Spacing", comment: "Settings search entry."), "letterSpacing", "Letter Spacing"),
            (String(localized: "Use System Text Size", comment: "Settings search entry."), "dynamicType", "Use System Text Size"),
            (String(localized: "Maximum Text Size", comment: "Settings search entry."), "maxSize", "Maximum Text Size"),
            (String(localized: "Show Reading Time Estimates", comment: "Settings search entry."), "readingTime", "Show Reading Time Estimates"),
            (String(localized: "Highlight Links", comment: "Settings search entry."), "highlightLinks", "Highlight Links"),
            (String(localized: "Link Style", comment: "Settings search entry."), "linkStyle", "Link Style")
        ] {
            let aliases: [String]
            switch id {
            case "fontStyle": aliases = [englishTitle, "font", "typeface"]
            case "fontSize": aliases = [englishTitle, "font size", "larger text", "text size"]
            case "maxSize": aliases = [englishTitle, "font", "larger text", "text size"]
            case "dynamicType": aliases = [englishTitle, "Dynamic Type", "system text size"]
            case "readingTime": aliases = [englishTitle, "reading time"]
            case "lineSpacing": aliases = [englishTitle, "paragraph spacing"]
            case "letterSpacing": aliases = [englishTitle, "tracking"]
            default: aliases = [englishTitle]
            }
            add(title, .textReadability, "text.\(id)", "\(SettingsScreenID.accessibility.title) › \(SettingsScreenID.textReadability.title)", currentAccountScope, aliases)
        }
        let accessibilityRows: [(String, String, [String])] = [
            (String(localized: "Require Alt Text Before Posting", comment: "Settings search entry."), "altText", ["Require Alt Text Before Posting", "image descriptions", "alt text"]),
            (String(localized: "Display Larger Alt Text Badges", comment: "Settings search entry."), "altBadges", ["Display Larger Alt Text Badges", "image description badges", "alt text badges"]),
            (String(localized: "Reduce Motion in Catbird", comment: "Settings search entry."), "reduceMotion", ["Reduce Motion in Catbird", "animation"]),
            (String(localized: "Prefer Crossfade Transitions", comment: "Settings search entry."), "crossfade", ["Prefer Crossfade Transitions"]),
            (String(localized: "Increase Contrast in Catbird", comment: "Settings search entry."), "increaseContrast", ["Increase Contrast in Catbird"]),
            (String(localized: "Bold Text in Catbird", comment: "Settings search entry."), "boldText", ["Bold Text in Catbird"]),
            (String(localized: "Confirm Social Actions", comment: "Settings search entry."), "confirmActions", ["Confirm Social Actions", "confirm actions"]),
            (String(localized: "Disable Haptic Feedback", comment: "Settings search entry."), "haptics", ["Disable Haptic Feedback", "haptics", "vibration"])
        ]
        for (title, id, aliases) in accessibilityRows {
            add(title, .accessibility, "accessibility.\(id)", SettingsScreenID.accessibility.title, currentAccountScope, aliases)
        }
        add(String(localized: "Interface Sounds", comment: "Settings search entry."), .accessibility, "accessibility.sounds", SettingsScreenID.accessibility.title, thisDeviceScope, ["Interface Sounds", "sound effects", "audio", "mute"])
        let showsAppLanguage = hasAppLanguageControl
        for (title, id) in [
            (String(localized: "App Language", comment: "Settings search entry for Catbird's UI language."), "interface"),
            (String(localized: "Primary Reading Language", comment: "Settings search entry."), "primary"),
            (String(localized: "Preferred Reading Languages", comment: "Settings search entry."), "content"),
            (String(localized: "Hide Posts in Other Languages", comment: "Settings search entry."), "hideOtherLanguages"),
            (String(localized: "Show Language Indicators", comment: "Settings search entry."), "indicators")
        ] where id != "interface" || showsAppLanguage {
            let aliases: [String]
            switch id {
            case "interface": aliases = ["App Language", "Interface Language", "UI language", "per-app language", "system language"]
            case "primary": aliases = ["Primary Reading Language", "primary language"]
            case "content": aliases = ["Preferred Reading Languages", "content languages", "reading languages"]
            case "hideOtherLanguages": aliases = ["Hide Posts in Other Languages", "feed language filter", "filter by language", "hide other languages"]
            case "indicators": aliases = ["Show Language Indicators", "language indicators"]
            default: aliases = []
            }
            add(title, .language, "languages.\(id)", SettingsScreenID.language.title, id == "interface" ? thisDeviceScope : currentAccountScope, aliases)
        }
        add(String(localized: "Who Can Reply", comment: "Settings search entry."), .defaultPostInteractions, "privacy.defaultPostInteractions", "\(SettingsScreenID.privacyInteractions.title) › \(SettingsScreenID.defaultPostInteractions.title)", newPostsScope, ["Who Can Reply", "default reply permissions"])
        add(String(localized: "Allow Quote Posts", comment: "Settings search entry."), .defaultPostInteractions, "privacy.defaultQuotes", "\(SettingsScreenID.privacyInteractions.title) › \(SettingsScreenID.defaultPostInteractions.title)", newPostsScope, ["Allow Quote Posts", "default quote permissions"])
        add(String(localized: "App Server", comment: "Settings search entry."), .providers, "advanced.appView", "\(SettingsScreenID.advanced.title) › \(SettingsScreenID.providers.title)", currentAccountScope, ["App Server", "Feed Server", "AppView Provider", "AppView", "Service Providers", "server", "Server address", "Blacksky", "Eurosky", "content provider"])
        add(String(localized: "Chat Server", comment: "Settings search entry."), .providers, "advanced.chatProvider", "\(SettingsScreenID.advanced.title) › \(SettingsScreenID.providers.title)", currentAccountScope, ["Chat Server", "Chat Provider", "Service Providers", "server", "Server address", "messages"])
        add(SettingsScreenID.appIcon.title, .appIcon, nil, SettingsScreenID.appearance.title, thisDeviceScope, ["App Icon"])
        add(SettingsScreenID.textReadability.title, .textReadability, nil, SettingsScreenID.accessibility.title, currentAccountScope, ["Text & Readability", "font", "larger text", "Dynamic Type"])
        add(String(localized: "Tip Jar", comment: "Settings search entry."), .supportCatbird, "support.tipJar", SettingsScreenID.supportCatbird.title, appScope, ["Support Catbird", "tip", "tip jar", "donate", "sponsor", "leave a tip", "support developer"])
        add(SettingsScreenID.blueskyHelpCenter.title, .helpAbout, "support.blueskyHelpCenter", SettingsScreenID.helpAbout.title, appScope, ["Bluesky Help Center", "FAQ", "Bluesky support", "get help"])
        add(String(localized: "Report a Problem", comment: "Settings search entry."), .helpAbout, "support.reportProblem", SettingsScreenID.helpAbout.title, appScope, ["Report a Problem", "Diagnostics", "Bug Report", "Send Logs", "Support Bundle", "support", "troubleshoot"])
        add(String(localized: "Contact Catbird Support", comment: "Settings search entry."), .helpAbout, "support.contactSupport", SettingsScreenID.helpAbout.title, appScope, ["Contact Catbird Support", "Contact Support", "support", "email", "feedback", "bug report"])
        add(String(localized: "Terms of Service", comment: "Settings search entry."), .helpAbout, "support.termsOfService", "\(SettingsScreenID.helpAbout.title) › \(String(localized: "Legal", comment: "Settings search breadcrumb."))", appScope, ["Terms", "Terms of Service", "legal", "community guidelines"])
        add(String(localized: "Privacy Policy", comment: "Settings search entry."), .helpAbout, "support.privacyPolicy", "\(SettingsScreenID.helpAbout.title) › \(String(localized: "Legal", comment: "Settings search breadcrumb."))", appScope, ["Privacy Policy", "legal", "data"])
        add(String(localized: "Version", comment: "Settings search entry."), .helpAbout, "support.version", SettingsScreenID.helpAbout.title, appScope, ["Version", "build", "about", "app version"])
        add(SettingsScreenID.licenses.title, .licenses, nil, SettingsScreenID.helpAbout.title, appScope, ["Open Source Licenses", "licenses", "acknowledgements"])
        add(String(localized: "Show Welcome Again", comment: "Settings search entry."), .helpAbout, "support.replayTips", SettingsScreenID.helpAbout.title, String(localized: "Current account and this device", comment: "Settings search scope label."), ["Show Welcome Again", "Show Welcome and Tips Again", "Replay Welcome", "Rerun Welcome Onboarding", "Reset Onboarding", "onboarding", "welcome", "setup"])
        add(SettingsScreenID.providers.title, .providers, nil, SettingsScreenID.advanced.title, currentAccountScope, ["Servers", "Service Providers", "server", "Server address", "AppView", "App Server", "Feed Server", "Chat Server", "Blacksky", "Eurosky", "chat"])
        add(SettingsScreenID.systemLogs.title, .systemLogs, nil, SettingsScreenID.advanced.title, thisDeviceScope, ["System Logs", "Diagnostics", "logs", "app logs", "export logs"])
        add(String(localized: "Clear Image & Web Cache", comment: "Settings search entry."), .cache, "advanced.cache", SettingsScreenID.advanced.title, thisDeviceScope, ["Clear Image & Web Cache", "storage", "Nuke", "WKWebView"])
        return rows
    }()
}
