import SwiftUI
import Observation

/// A destination's stable category color, independent of the user's selected accent.
enum SettingsIconFamily: CaseIterable {
  case account, privacy, notifications, feeds, moderation, media, language, appearance, accessibility, support, advanced

  /// Screens of one family share its hue. Cinnamon is the color of what is new, so only
  /// notifications have it.
  var hue: CatbirdHue {
    switch self {
    case .account, .accessibility: .sky
    case .privacy: .thistle
    case .notifications: .cinnamon
    case .feeds: .goldenrod
    case .moderation: .laurel
    case .media: .mulberry
    case .language: .pond
    case .appearance: .rosehip
    case .support: .bark
    case .advanced: .slate
    }
  }
}

extension SettingsScreenID {
  var systemImage: String {
    switch self {
    case .messages:
      "bubble.left.and.bubble.right"
    case .askCatbird:
      "sparkles"
    case .supportCatbird:
      "heart.fill"
    default:
      switch iconFamily {
      case .account: "person.fill"
      case .privacy: "hand.raised.fill"
      case .notifications: "bell.fill"
      case .feeds: "rectangle.stack.fill"
      case .moderation: "shield.fill"
      case .media: "play.rectangle.fill"
      case .language: "character.bubble.fill"
      case .appearance: "paintbrush.fill"
      case .accessibility: "accessibility"
      case .support: "questionmark.circle.fill"
      case .advanced: "gearshape.2.fill"
      }
    }
  }

  var iconFamily: SettingsIconFamily {
    switch self {
    case .accountSecurity, .accountDetails, .automationLabel:
      .account
    case .privacyInteractions, .visibility, .activityPrivacy, .messages, .defaultPostInteractions:
      .privacy
    case .notifications, .activitySubscriptions:
      .notifications
    case .feedsDiscovery, .feedFiltering, .smartFilters, .threads, .discovery, .interests,
      .intelligenceOnboarding, .originalsOnlyAccounts, .feedLibrary, .askCatbird:
      .feeds
    case .moderation, .moderationInbox, .moderationInboxNotifications, .labelers,
      .mutedAccounts, .mutedThreads, .blockedAccounts, .verification:
      .moderation
    case .mediaLinks, .externalMedia:
      .media
    case .language:
      .language
    case .appearance, .appIcon:
      .appearance
    case .accessibility, .textReadability:
      .accessibility
    case .helpAbout, .supportCatbird, .help, .blueskyHelpCenter, .about, .licenses, .home:
      .support
    case .advanced, .providers, .troubleshooting, .systemLogs, .cache:
      .advanced
    }
  }
}

/// A solid category tile with a white glyph in every theme.
struct SettingsCategoryIcon: View {
  let systemImage: String
  let family: SettingsIconFamily
  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric(relativeTo: .body) private var side = IconSize.xl
  var body: some View {
    Image(systemName: systemImage)
      .symbolVariant(.fill)
      // `side` already follows the text size.
      .appFont(fixedSize: side * 0.56, weight: .semibold)
      .foregroundStyle(CatbirdHue.onFill)
      .frame(width: side, height: side)
      .background(theme.hue(family.hue).fill, in: Radius.sm.shape)
      .accessibilityHidden(true)
  }
}

struct SettingsNavigationRow: View {
    private let titleText: Text
    private let summaryText: Text?
    let systemImage: String
    let family: SettingsIconFamily

    init(title: LocalizedStringKey, summary: LocalizedStringKey? = nil, systemImage: String, family: SettingsIconFamily) {
        self.titleText = Text(title)
        self.summaryText = summary.map { Text($0) }
        self.systemImage = systemImage
        self.family = family
    }

    @_disfavoredOverload
    init(title: LocalizedStringKey, summary: String?, systemImage: String, family: SettingsIconFamily) {
        self.titleText = Text(title)
        self.summaryText = (summary?.isEmpty == false) ? summary.map { Text($0) } : nil
        self.systemImage = systemImage
        self.family = family
    }

  init(localizedTitle: String, summary: LocalizedStringKey, systemImage: String, family: SettingsIconFamily) {
    self.titleText = Text(localizedTitle)
    self.summaryText = Text(summary)
    self.systemImage = systemImage
    self.family = family
  }

  @_disfavoredOverload
  init(localizedTitle: String, summary: String? = nil, systemImage: String, family: SettingsIconFamily) {
    self.titleText = Text(localizedTitle)
    self.summaryText = (summary?.isEmpty == false) ? summary.map { Text($0) } : nil
    self.systemImage = systemImage
    self.family = family
  }

    var body: some View {
        HStack(alignment: .center, spacing: Space.md) {
            SettingsCategoryIcon(systemImage: systemImage, family: family)
            VStack(alignment: .leading, spacing: Space.xs) {
                // Concrete colors: inside a Button label, hierarchical styles pick up the button tint.
                titleText.appFont(AppTextRole.body).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                if let summaryText { summaryText.appFont(AppTextRole.subheadline).foregroundStyle(Color.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension EnvironmentValues {
    @Entry var settingsFocusCoordinator: SettingsFocusCoordinator? = nil
}

struct SettingsFocusedForm<Content: View>: View {
    let initialFocus: SettingsControlID?
    var isReady: Bool = true
    @ViewBuilder let content: () -> Content
    @State private var focusCoordinator = SettingsFocusCoordinator()
    var body: some View {
        let request = SettingsFocusRequest(target: initialFocus, isReady: isReady)
        ScrollViewReader { proxy in
      SettingsForm { content() }
                .environment(\.settingsFocusCoordinator, focusCoordinator)
                .task(id: request) {
                    guard !Task.isCancelled else { return }
                    focusCoordinator.begin(request)
                    guard request.isReady, request.target != nil else { return }
                    if focusCoordinator.canScroll(request) {
                        await Task.yield()
                        guard !Task.isCancelled, focusCoordinator.markScrolled(request), let target = request.target else { return }
                        proxy.scrollTo(target, anchor: .center)
                    }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    focusCoordinator.scheduleVoiceOver(request)
                }
        }
    }
}

private struct SettingsControlAnchor: ViewModifier {
    let control: SettingsControlID
    @Environment(\.settingsFocusCoordinator) private var coordinator
    @AccessibilityFocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.id(control).accessibilityIdentifier(control.rawValue).accessibilityFocused($focused)
            .task(id: coordinator?.requestedFocus) {
                guard !Task.isCancelled, coordinator?.consumeVoiceOver(for: control) == true else { return }
                focused = true
            }
    }
}

extension View {
    func settingsControl(_ control: SettingsControlID) -> some View { modifier(SettingsControlAnchor(control: control)) }
}

struct SettingsScopeSection: View {
  @Environment(AppState.self) private var appState
  var scope: String = "Current account"
  /// What the page is for, in a sentence or two.
  var explanation: LocalizedStringKey?

  var body: some View {
    if let explanation {
      Section {
        scopeRow
      } footer: {
        Text(explanation)
      }
    } else {
      Section {
        scopeRow
      }
    }
  }

  private var scopeRow: some View {
    LabeledContent {
      if let handle = currentHandle {
        Text(verbatim: "@\(handle)")
      } else {
        Text(localizedScope)
      }
    } label: {
      Text(
        "Applies to",
        comment: "Settings row label indicating whether a setting applies to the current account or this device.")
    }
  }

  private var currentHandle: String? {
    guard scope == "Current account" else { return nil }
    return AppStateManager.shared.authentication.getCachedProfileData(for: appState.userDID)?.handle
  }

  private var localizedScope: String {
    switch scope {
    case "Current account":
      String(
        localized: "Current account", comment: "Scope value indicating a setting applies to the signed-in account.")
    case "This device":
      String(
        localized: "This device", comment: "Scope value indicating a setting applies to all accounts on this device.")
    case "Current account on this device":
      String(
        localized: "Current account on this device",
        comment: "Scope value indicating a setting applies to this account on the current device only.")
    case "New posts for this account":
      String(
        localized: "New posts for this account",
        comment: "Scope value indicating a setting applies to future posts composed on this account.")
    default:
      scope
    }
  }
}

/// Lets a staged editor participate in the Settings sheet's explicit departure flow.
@MainActor @Observable
final class SettingsDraftGuard {
    var accountDID: String?
    var hasChanges = false
    var resolve: ((Bool) async -> Bool)?
}

extension EnvironmentValues {
    @Entry var settingsDraftGuard: SettingsDraftGuard? = nil
}

@MainActor enum SettingsAccountBoundary {
    /// AppState instances survive account switches; the lifecycle is the active account authority.
    static func isCurrent(_ did: String) -> Bool {
        AppStateManager.shared.lifecycle.userDID == did
    }
    static func isCurrent(_ did: String, revision: UInt64) -> Bool {
        isCurrent(did) && AppStateManager.shared.settingsAccountContextRevision == revision
    }
}

/// Presents the shared unsaved-settings confirmation dialog and save error alert
/// backed by `SettingsDepartureCoordinator`.
struct SettingsDepartureAlertsModifier<Action>: ViewModifier {
  @Bindable var coordinator: SettingsDepartureCoordinator<Action>
  let dialogMessage: LocalizedStringKey
  let onResolve: (Bool) -> Void

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        "Unsaved Settings",
        isPresented: $coordinator.showingDeparture,
        titleVisibility: .visible
      ) {
        Button("Save") { onResolve(true) }
        Button("Discard Changes", role: .destructive) { onResolve(false) }
        Button("Stay", role: .cancel) { coordinator.cancelDeparture() }
      } message: {
        Text(dialogMessage)
      }
      .alert(
        "Settings Couldn’t Be Saved",
        isPresented: Binding(
          get: { coordinator.departureError != nil },
          set: { if !$0 { coordinator.departureError = nil } }
        )
      ) {
        Button("OK", role: .cancel) { coordinator.departureError = nil }
      } message: {
        Text(coordinator.departureError ?? "")
      }
  }
}
