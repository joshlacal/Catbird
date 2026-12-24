import SwiftUI
import Petrel
import UserNotifications

struct NotificationSettingsView: View {
  @Environment(AppState.self) private var appState
  let initialFocus: SettingsControlID?
  @State private var isChangingPush = false
  @State private var saveFailure: NotificationSaveFailure?

  init(initialFocus: SettingsControlID? = nil) {
    self.initialFocus = initialFocus
  }

  private var manager: NotificationManager { appState.notificationManager }

  /// Encrypted chat alerts are an iOS control, so other platforms show neither the toggle nor its copy.
  private var showsEncryptedChatAlerts: Bool {
    #if os(iOS)
    true
    #else
    false
    #endif
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      SettingsScopeSection()
      #if os(iOS)
        NotificationStyleSettings(account: appState.userDID).id(appState.userDID)
      #endif
      deviceSection
      if let saveFailure {
        Section {
          NotificationSaveFailureNotice(failure: saveFailure) { self.saveFailure = nil }
        }
        .listRowBackground(Color.clear)
      }
      NotificationPreferencesStatusSection(manager: manager, accountDID: appState.userDID)
      notificationFiltersSection
      Section {
        ForEach(NotificationPreferenceCategory.activity) { category in
          categoryLink(category)
        }
      } header: {
        Text("Activity")
      } footer: {
        Text("Choose what appears in your Notifications tab and which events can send a push alert. Turning off push on this device keeps your in-app activity available.")
      }
      Section("Other Activity") {
        ForEach(NotificationPreferenceCategory.otherActivity) { category in
          categoryLink(category)
        }
      }
      Section {
        if manager.hasConfirmedNotificationPreferences {
          Toggle("Alerts for Direct Messages", isOn: Binding(
            get: { manager.preferences.chat.push },
            set: { enabled in Task { await saveChatPush(enabled) } }
          ))
          .disabled(!manager.canEditNotificationPreferences)
          .settingsControl(.init(rawValue: "notifications.messages"))
        } else {
          Text("Load saved preferences to see message alert settings.").foregroundStyle(.secondary)
            .settingsControl(.init(rawValue: "notifications.messages"))
        }
        if showsEncryptedChatAlerts {
          Toggle("Alerts for Encrypted Chat", isOn: Binding(
            get: { manager.mlsChatNotificationsEnabled },
            set: { manager.mlsChatNotificationsEnabled = $0 }
          ))
          .disabled(!manager.isPushRequested)
          Toggle("Show Encrypted Message Text in Alerts", isOn: Binding(
            get: { manager.mlsChatNotificationPreviewsEnabled },
            set: { manager.mlsChatNotificationPreviewsEnabled = $0 }
          ))
          .disabled(!manager.isPushRequested || !manager.mlsChatNotificationsEnabled)
        }
      } header: {
        Text("Messages")
      } footer: {
        Text(showsEncryptedChatAlerts
          ? "Choose direct message and encrypted chat alerts for this account. Push delivery also needs device permission and a ready connection. Encrypted message text is decrypted on this device; when it is off, alerts say only that a message arrived."
          : "Choose direct message alerts for this account. Push delivery also needs device permission and a ready connection.")
      }
      Section("Activity Alerts") {
        SettingsLink(screen: .activitySubscriptions, systemImage: "bell.badge", family: .notifications)
          .settingsControl(.init(rawValue: "notifications.subscriptions"))
        SettingsLink(screen: .activityPrivacy, systemImage: "person.badge.shield.checkmark", family: .privacy)
          .settingsControl(.init(rawValue: "notifications.activityPrivacy"))
      }
      Section("Moderation") {
        SettingsLink(
          screen: .moderationInboxNotifications,
          summary: String(localized: "Reports, account actions, and labels on your posts", comment: "Summary for Moderation Inbox Notifications link in Notification Settings."),
          systemImage: "tray.full",
          family: .moderation
        )
        .settingsControl(.init(rawValue: "notifications.moderationInbox"))
      }
    }
    .navigationTitle("Notifications")
    .modifier(NotificationSettingsTitleStyle())
    .appFont(AppTextRole.body)
    .appDisplayScale(appState: appState)
    .contrastAwareBackground(appState: appState, defaultColor: .systemBackground)
    .task(id: appState.userDID) {
      let origin = manager
      let did = appState.userDID
      await origin.checkNotificationStatus(expectedAccountDID: did)
      await origin.refreshNotificationPreferences(expectedAccountDID: did)
    }
  }

  private var notificationFiltersSection: some View {
    Section {
      Picker(
        "Filter Automated Accounts",
        selection: Binding(
          get: { manager.preferences.filterAutomatedAccounts },
          set: { value in
            saveFilterPreference { $0.filterAutomatedAccounts = value }
          }
        )
      ) {
        Text(AutomatedAccountFilter.off.localizedTitle).tag(AutomatedAccountFilter.off)
        Text("\(AutomatedAccountFilter.notFollowing.localizedTitle) — Recommended")
          .tag(AutomatedAccountFilter.notFollowing)
        Text(AutomatedAccountFilter.all.localizedTitle).tag(AutomatedAccountFilter.all)
      }
      .accessibilityHint("Accounts you follow are kept with the recommended setting.")
      .settingsControl(.init(rawValue: "notifications.filterAutomatedAccounts"))

      Toggle(
        "Filter Suspected Spam",
        isOn: Binding(
          get: { manager.preferences.filterSuspectedSpam },
          set: { value in
            saveFilterPreference { $0.filterSuspectedSpam = value }
          }
        )
      )
      .accessibilityHint("Hides likely spam from accounts you do not follow.")
      .settingsControl(.init(rawValue: "notifications.filterSuspectedSpam"))
    } header: {
      Text("Activity Filters")
    } footer: {
      Text(
        "Filters apply to push alerts, your Notifications tab, and unread badges. Automated accounts identify themselves as bots. Suspected spam uses Catbird’s labels and excludes accounts you follow. Messages, Circles, and security alerts aren’t filtered."
      )
    }
    .disabled(manager.notificationAccountDID != appState.userDID || !manager.canEditNotificationPreferences)
  }

  private func saveFilterPreference(
    _ update: @escaping (inout NotificationPreferences) -> Void
  ) {
    let origin = manager
    let did = appState.userDID
    guard origin.notificationAccountDID == did, origin.canEditNotificationPreferences else { return }
    Task { @MainActor in
      do {
        _ = try await origin.updatePreferences(update, expectedAccountDID: did)
        guard appState.userDID == did else { return }
        saveFailure = nil
      } catch is CancellationError {
        return
      } catch {
        guard appState.userDID == did else { return }
        // The status section owns retries for a rejected patch, including the original account.
        if case .saveFailed = origin.preferencesState { return }
        saveFailure = NotificationSaveFailure(error: error) {
          guard appState.userDID == did else { return }
          saveFilterPreference(update)
        }
      }
    }
  }

  private var deviceSection: some View {
    Section {
      Toggle("Push Alerts on This Device", isOn: Binding(
        get: { manager.isPushRequested },
        set: { enabled in
          let origin = manager
          let did = appState.userDID
          isChangingPush = true
          Task { @MainActor in
            if enabled { await origin.enableNotifications(expectedAccountDID: did) }
            else { await origin.disableNotifications(expectedAccountDID: did) }
            isChangingPush = false
          }
        }
      ))
      .disabled(isChangingPush || manager.status == .waitingForPermission)
      .settingsControl(.init(rawValue: "notifications.push"))
      LabeledContent("Status", value: devicePushStatusLine)
        .fixedSize(horizontal: false, vertical: true)
      Button("Open Settings", action: openSystemSettings)
        .settingsControl(.init(rawValue: "notifications.systemPermission"))
      if case .registrationFailed(let error) = manager.status {
        Text(UserFacingError.message(for: error, action: "connect push alerts on this device")
          ?? "Couldn’t connect push alerts on this device. Try again.").foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Button("Try Again") {
          let origin = manager
          let did = appState.userDID
          Task { await origin.enableNotifications(expectedAccountDID: did) }
        }
        .disabled(isChangingPush)
      }
      if isChangingPush { ProgressView("Updating push delivery…") }
    } header: {
      Text("On This Device")
    } footer: {
      Text("Push alerts apply to this account on this device. Permission is set in your device’s Settings and applies to Catbird for all your accounts.")
    }
  }

  /// One line that combines the push connection and the system permission.
  private var devicePushStatusLine: String {
    if manager.isPushRequested, manager.systemAuthorizationStatus == .denied {
      return manager.systemPermissionSummary
    }
    return manager.pushDeliverySummary
  }

  @MainActor
  private func saveChatPush(_ enabled: Bool) async {
    let origin = manager
    let did = appState.userDID
    do {
      _ = try await origin.updatePreferences({ preferences in
        preferences.chat = .init(include: preferences.chat.include, push: enabled)
      }, expectedAccountDID: did)
      saveFailure = nil
    } catch is CancellationError {
      return
    } catch {
      saveFailure = NotificationSaveFailure(error: error) { Task { await saveChatPush(enabled) } }
    }
  }

  private func categoryLink(_ category: NotificationPreferenceCategory) -> some View {
    NavigationLink {
      NotificationPreferenceEditorView(category: category, manager: manager, accountDID: appState.userDID)
    } label: {
      NotificationCategoryRow(title: category.title,
        summary: manager.hasConfirmedNotificationPreferences ? category.summary(in: manager.preferences) : String(localized: "Not loaded", comment: "Placeholder when notification category preferences have not loaded yet."))
    }
    .disabled(!manager.canEditNotificationPreferences)
    .settingsControl(.init(rawValue: "notifications.\(category.rawValue)"))
  }

  private func openSystemSettings() {
    #if os(iOS)
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    #elseif os(macOS)
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
      NSWorkspace.shared.open(url)
    }
    #endif
  }
}

struct NotificationCategoryRow: View {
  let title: String
  let summary: String
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).appFont(AppTextRole.body)
      Text(summary).appFont(AppTextRole.subheadline).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}

private enum NotificationPreferenceCategory: String, Identifiable {
  case mention, reply, like, follow, repost, quote, likeViaRepost, repostViaRepost
  case subscribedPost, starterpackJoined, verified, unverified
  var id: String { rawValue }
  static let activity: [Self] = [.mention, .reply, .like, .follow, .repost, .quote, .likeViaRepost, .repostViaRepost, .subscribedPost]
  static let otherActivity: [Self] = [.starterpackJoined, .verified, .unverified]
  var title: String {
    switch self {
    case .mention: String(localized: "Mentions", comment: "Notification preference category.")
    case .reply: String(localized: "Replies", comment: "Notification preference category.")
    case .like: String(localized: "Likes", comment: "Notification preference category.")
    case .follow: String(localized: "New Followers", comment: "Notification preference category.")
    case .repost: String(localized: "Reposts", comment: "Notification preference category.")
    case .quote: String(localized: "Quotes", comment: "Notification preference category.")
    case .likeViaRepost: String(localized: "Likes of Your Reposts", comment: "Notification preference category.")
    case .repostViaRepost: String(localized: "Reposts of Your Reposts", comment: "Notification preference category.")
    case .subscribedPost: String(localized: "Posts from Your Subscriptions", comment: "Notification preference category.")
    case .starterpackJoined: String(localized: "Starter Pack Signups", comment: "Notification preference category.")
    case .verified: String(localized: "Account Verified", comment: "Notification preference category.")
    case .unverified: String(localized: "Verification Removed", comment: "Notification preference category.")
    }
  }
  var filterablePath: WritableKeyPath<NotificationPreferences, AppBskyNotificationDefs.FilterablePreference>? {
    switch self {
    case .mention: \.mention
    case .reply: \.reply
    case .like: \.like
    case .follow: \.follow
    case .repost: \.repost
    case .quote: \.quote
    case .likeViaRepost: \.likeViaRepost
    case .repostViaRepost: \.repostViaRepost
    default: nil
    }
  }
  var plainPath: WritableKeyPath<NotificationPreferences, AppBskyNotificationDefs.Preference>? {
    switch self {
    case .subscribedPost: \.subscribedPost
    case .starterpackJoined: \.starterpackJoined
    case .verified: \.verified
    case .unverified: \.unverified
    default: nil
    }
  }
  func summary(in preferences: NotificationPreferences) -> String {
    if let path = filterablePath { return preferences[keyPath: path].summaryDescription }
    if let path = plainPath { return preferences[keyPath: path].summaryDescription }
    return String(localized: "Not loaded", comment: "Placeholder when notification category preferences have not loaded yet.")
  }
}

private struct NotificationPreferenceEditorView: SettingsFormContent {
  let category: NotificationPreferenceCategory
  let manager: NotificationManager
  let accountDID: String
  @State private var saveFailure: NotificationSaveFailure?
  private var canEdit: Bool { manager.notificationAccountDID == accountDID && manager.canEditNotificationPreferences }

  var body: some View {
    Form {
      if let saveFailure {
        Section {
          NotificationSaveFailureNotice(failure: saveFailure) { self.saveFailure = nil }
        }
        .listRowBackground(Color.clear)
      }
      NotificationPreferencesStatusSection(manager: manager, accountDID: accountDID)
      Section {
        Toggle("Show in Notifications Tab", isOn: channelBinding(push: false))
        Toggle("Send Push Alerts", isOn: channelBinding(push: true))
        if manager.pushDeliverySummary != String(localized: "Push ready", comment: "Push delivery status when registered and active") {
          Text("Push status: \(manager.pushDeliverySummary). Your choices are kept.")
            .appFont(AppTextRole.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      } header: { Text("Where You Hear About It") }
      .disabled(!canEdit)
      if let path = category.filterablePath {
        Section {
          Picker("Activity From", selection: Binding(
            get: { manager.preferences[keyPath: path].include },
            set: { include in
              save { preferences in
                let preference = preferences[keyPath: path]
                preferences[keyPath: path] = .init(
                  include: include, list: preference.list, push: preference.push
                )
              }
            }
          )) {
            Text("Everyone").tag("all")
            Text("People I Follow").tag("follows")
            if !["all", "follows"].contains(manager.preferences[keyPath: path].include) {
              Text("Existing Audience").tag(manager.preferences[keyPath: path].include)
            }
          }
          .pickerStyle(.inline)
        } header: { Text("Audience") }
          footer: { Text("This audience applies to both the Notifications tab and push alerts.") }
          .disabled(!canEdit)
      }
    }
    .navigationTitle(category.title)
    .modifier(NotificationSettingsTitleStyle())
    .appFont(AppTextRole.body)
  }

  private func channelBinding(push: Bool) -> Binding<Bool> {
    Binding(get: {
      if let path = category.filterablePath {
        let preference = manager.preferences[keyPath: path]
        return push ? preference.push : preference.list
      }
      if let path = category.plainPath {
        let preference = manager.preferences[keyPath: path]
        return push ? preference.push : preference.list
      }
      return false
    }, set: { value in
      save { preferences in
        if let path = category.filterablePath {
          let preference = preferences[keyPath: path]
          preferences[keyPath: path] = .init(
            include: preference.include,
            list: push ? preference.list : value,
            push: push ? value : preference.push
          )
        } else if let path = category.plainPath {
          let preference = preferences[keyPath: path]
          preferences[keyPath: path] = .init(
            list: push ? preference.list : value,
            push: push ? value : preference.push
          )
        }
      }
    })
  }

  private func save(_ update: @escaping (inout NotificationPreferences) -> Void) {
    guard canEdit else { return }
    Task { await performSave(update) }
  }

  @MainActor
  private func performSave(_ update: @escaping (inout NotificationPreferences) -> Void) async {
    do {
      _ = try await manager.updatePreferences(update, expectedAccountDID: accountDID)
      saveFailure = nil
    } catch is CancellationError {
      return
    } catch {
      saveFailure = NotificationSaveFailure(error: error) { Task { await performSave(update) } }
    }
  }
}

private struct NotificationPreferencesStatusSection: SettingsFormContent {
  let manager: NotificationManager
  let accountDID: String
  var body: some View {
    switch manager.preferencesState {
    case .loading:
      Section { ProgressView("Loading saved notification preferences…") }
    case .saving:
      Section { ProgressView("Saving notification preferences…") }
    case .loadFailed(let error):
      statusSection(title: "Couldn’t Load Preferences", error: error,
        explanation: "Your saved rules have not been replaced. Load them before making changes.", retry: "Try Loading Again")
    case .saveFailed(let error):
      statusSection(title: "Couldn’t Save Preferences", error: error,
        explanation: "Your last saved rules are shown. Try saving again to apply the changes below.", retry: "Try Saving Again")
    case .unavailable:
      Section { Text("Notification preferences are not connected for this account.").foregroundStyle(.secondary) }
    case .ready:
      EmptyView()
    }
  }
  private func statusSection(title: LocalizedStringKey, error: String, explanation: LocalizedStringKey, retry: LocalizedStringKey) -> some View {
    Section {
      Text(explanation).fixedSize(horizontal: false, vertical: true)
      Text(error).appFont(AppTextRole.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if let pending = manager.pendingNotificationChangesDescription {
        Text(pending).appFont(AppTextRole.caption).fixedSize(horizontal: false, vertical: true)
      }
      Button(retry) { Task { await manager.retryNotificationPreferences(expectedAccountDID: accountDID) } }
        .accessibilityIdentifier("NotificationPreferencesRetry")
    } header: { Text(title) }
    .disabled(manager.notificationAccountDID != accountDID)
  }
}

private struct NotificationSettingsTitleStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

/// A rejected notification change. The manager has already put the last saved value back on screen.
private struct NotificationSaveFailure {
  let message: String
  let retry: () -> Void

  init(error: Error, retry: @escaping () -> Void) {
    self.message = UserFacingError.message(for: error, action: "save that change")
      ?? String(localized: "Couldn’t save that change.", comment: "Notification setting save failure.")
    self.retry = retry
  }
}

private struct NotificationSaveFailureNotice: View {
  let failure: NotificationSaveFailure
  let dismiss: () -> Void

  var body: some View {
    CatbirdNotice(
      tone: .danger,
      title: Text("Change Not Saved"),
      message: Text("\(failure.message) Your last saved setting is shown."),
      actionTitle: Text("Try Again"),
      action: {
        dismiss()
        failure.retry()
      })
  }
}
