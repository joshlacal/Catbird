import Foundation

/// Canonical Settings destination plus an optional stable control anchor.
public struct SettingsRoute: RawRepresentable, Hashable, Sendable, CaseIterable {
    public let target: SettingsTarget
    public init(target: SettingsTarget) { self.target = target }
    public var rawValue: String { target.screen.rawValue + (target.control.map { "/" + $0.rawValue } ?? "") }
    public init?(rawValue: String) {
        let components = rawValue.split(separator: "/", maxSplits: 1).map(String.init)
        guard let first = components.first, let screen = SettingsScreenID(rawValue: first) else { return nil }
        let control = components.count == 2 ? SettingsControlID(rawValue: components[1]) : nil
        if let control, !SettingsCatalog.entries.contains(where: { $0.target == SettingsTarget(screen: screen, control: control) }) { return nil }
        self.init(target: SettingsTarget(screen: screen, control: control))
    }
    public static var allCases: [SettingsRoute] { SettingsScreenID.allCases.map { SettingsRoute(target: .init(screen: $0)) } }
    public static let home = SettingsRoute(target: .init(screen: .home))
    public static let language = SettingsRoute(target: .init(screen: .language))
    public static let accessibility = SettingsRoute(target: .init(screen: .accessibility))
    public static let appearance = SettingsRoute(target: .init(screen: .appearance))
    public static let account = SettingsRoute(target: .init(screen: .accountSecurity))
    public static let privacyAndSecurity = SettingsRoute(target: .init(screen: .privacyInteractions))
    public static let contentAndMedia = SettingsRoute(target: .init(screen: .mediaLinks))
    public static let about = SettingsRoute(target: .init(screen: .helpAbout))
    public static let support = SettingsRoute(target: .init(screen: .supportCatbird))
    public static let notifications = SettingsRoute(target: .init(screen: .notifications))
    public static let moderation = SettingsRoute(target: .init(screen: .moderation))
    public static let moderationInbox = SettingsRoute(target: .init(screen: .moderationInbox))
    public static let followingFeed = SettingsRoute(target: .init(screen: .feedFiltering))
    public static let savedFeeds = SettingsRoute(target: .init(screen: .feedLibrary))
    public static let interests = SettingsRoute(target: .init(screen: .interests))
    public static let appIcon = SettingsRoute(target: .init(screen: .appIcon))
    public static let appPasswords = SettingsRoute(
        target: .init(screen: .accountSecurity, control: .init(rawValue: "account.appPasswords"))
    )

    public init?(routePath: String) {
        let clean = routePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch clean {
        case "", "intent-controls", "intent": self = .home
        case "app-passwords": self = .appPasswords
        case "privacy-and-security/activity": self.init(target: .init(screen: .activityPrivacy))
        case "notifications/activity": self.init(target: .init(screen: .activitySubscriptions))
        case "privacy-and-security", "privacy": self = .privacyAndSecurity
        case "content-and-media", "content": self = .contentAndMedia
        case "notifications/settings": self = .notifications
        case "following-feed": self = .followingFeed
        case "saved-feeds": self = .savedFeeds
        case "app-icon": self = .appIcon
        case "external-embeds": self.init(target: .init(screen: .externalMedia))
        case "automation-label": self.init(target: .init(screen: .automationLabel))
        case "account": self = .account
        case "about", "help": self = .about
        case "support", "tip-jar", "tips": self = .support
        case "moderation/inbox", "moderation-inbox": self = .moderationInbox
        case "troubleshooting": self.init(target: .init(screen: .troubleshooting))
        default:
            guard let route = SettingsRoute(rawValue: clean) else { return nil }
            self = route
        }
    }
}
