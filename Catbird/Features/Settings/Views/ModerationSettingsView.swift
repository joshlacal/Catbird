import SwiftUI
import Petrel

struct ModerationSettingsView: View {
  @Environment(AppState.self) private var appState
  let initialFocus: SettingsControlID?
  @State private var isLoading = true
  /// The account this screen last confirmed its preferences for with the server.
  @State private var confirmedAccountDID: String?
  @State private var isSavingPreferences = false
  @State private var showAdultOffConfirmation = false
  @State private var pendingChoice: PendingLabelChoice?
  @State private var loadRequest = UUID()
  @State private var errorMessage: String?

  private static let retryLoadControl = SettingsControlID(rawValue: "moderation.retryLoad")
  private static let adultContentControl = SettingsControlID(rawValue: "moderation.adultContent")

  init(initialFocus: SettingsControlID? = nil) {
    self.initialFocus = initialFocus
  }

  /// The moderation engine's preferences for this account, once this screen has confirmed them with
  /// the server. The screen shows and edits exactly what posts and feeds are moderated with.
  private var confirmedPrefs: ModerationPrefs? {
    let policy = appState.moderationPolicy
    guard confirmedAccountDID == appState.userDID, policy.isConfirmed,
          policy.accountDID == appState.userDID else { return nil }
    return policy.prefs
  }

  /// Only the Sensitive Content section needs the server's preferences. Focus targets inside it
  /// wait for them; everything else is usable straight away.
  private var focusNeedsPrefs: Bool {
    guard let initialFocus else { return false }
    if initialFocus == Self.adultContentControl { return true }
    return ContentFilterSettings.builtinIdentifiers.contains {
      ContentFilterSettings.controlID(for: $0) == initialFocus
    }
  }

  var body: some View {
    let prefs = confirmedPrefs
    let focus = (focusNeedsPrefs && prefs == nil && !isLoading) ? Self.retryLoadControl : initialFocus
    SettingsFocusedForm(initialFocus: focus, isReady: !focusNeedsPrefs || prefs != nil || !isLoading) {
      Section {
        ModerationInboxEntryRow()
      }

      peopleAndWordsSection

      sensitiveContentSection(prefs)

      Section {
        SettingsLink(
          screen: .labelers,
          summary: "Optional services that flag posts, like spam or graphic content",
          systemImage: "checklist", family: .moderation)
          .settingsControl(SettingsControlID(rawValue: "moderation.labelers"))
      } header: {
        Text("Moderation Services")
      }
    }
    .navigationTitle("Moderation")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .appDisplayScale(appState: appState)
    .contrastAwareBackground(appState: appState, defaultColor: Color.systemBackground)
    .task(id: appState.userDID) { await loadPreferences() }
    .refreshable { await loadPreferences() }
    .confirmationDialog(
      "Turn Off Adult Content?", isPresented: $showAdultOffConfirmation, titleVisibility: .visible
    ) {
      Button("Turn Off", role: .destructive) {
        edit(action: "update the adult content setting") { manager, account in
          try await manager.updateAdultContentEnabled(false, expectedAccountDID: account)
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("You can only turn adult content back on at bsky.app in a web browser.")
    }
  }

  // MARK: - People & words

  private var peopleAndWordsSection: some View {
    Section {
      SettingsLink(screen: .mutedAccounts, systemImage: "speaker.slash", family: .moderation)
        .settingsControl(SettingsControlID(rawValue: "moderation.mutedAccounts"))

      SettingsLink(screen: .mutedThreads, systemImage: "bell.slash", family: .moderation)
        .settingsControl(SettingsControlID(rawValue: "moderation.mutedThreads"))

      SettingsLink(screen: .blockedAccounts, systemImage: "person.crop.circle.badge.xmark", family: .moderation)
        .settingsControl(SettingsControlID(rawValue: "moderation.blockedAccounts"))

      NavigationLink {
        MuteWordsSettingsView()
      } label: {
        SettingsNavigationRow(title: "Muted Words & Tags", systemImage: "text.badge.minus", family: .moderation)
      }
      .settingsControl(SettingsControlID(rawValue: "moderation.mutedWords"))

      NavigationLink {
        ListsManagerView(isHostedInSettings: true)
      } label: {
        SettingsNavigationRow(
          title: "Block & Mute Lists", summary: "Shared lists of accounts to block or mute",
          systemImage: "list.bullet.rectangle", family: .moderation)
      }
      .settingsControl(SettingsControlID(rawValue: "moderation.lists"))

      SettingsLink(
        screen: .verification, summary: "Show or hide verified-account badges",
        systemImage: "checkmark.seal", family: .moderation)
    } header: {
      Text("People & Words")
    }
  }

  // MARK: - Sensitive content

  @ViewBuilder
  private func sensitiveContentSection(_ prefs: ModerationPrefs?) -> some View {
    if let prefs {
      Section {
        if isSavingPreferences {
          ProgressView("Saving moderation preferences…")
        }
        adultContentRow(prefs)
        ForEach(ContentFilterSettings.rows(for: prefs)) { row in
          contentFilterRow(row, prefs: prefs)
            .settingsControl(row.controlID)
        }
        if let error = errorMessage {
          CatbirdNotice(tone: .danger, message: Text(error))
        }
      } header: {
        Text("Sensitive Content")
      } footer: {
        Text("Each setting shows how posts with that label appear with your current choice.")
      }
    } else if isLoading {
      Section {
        ProgressView("Loading moderation settings…")
      } header: {
        Text("Sensitive Content")
      }
    } else {
      Section {
        CatbirdNotice(
          tone: .warning,
          message: Text(errorMessage ?? String(localized: "Your moderation settings couldn’t be loaded.", comment: "Error when moderation preferences fail to load.")),
          actionTitle: Text("Try Again"),
          action: { Task { await loadPreferences() } })
          .settingsControl(Self.retryLoadControl)
        .catbirdNoticeRow()
      } header: {
        Text("Sensitive Content")
      }
    }
  }

  /// Adult content can only be turned off here. When it is off, the row says where to turn it on.
  private func adultContentRow(_ prefs: ModerationPrefs) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .center) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("Allow Adult Content")
            .appFont(AppTextRole.headline)
          if prefs.adultContentEnabled {
            Text("Adult posts can appear, following the choices below.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
        CatbirdBadge(prefs.adultContentEnabled ? "On" : "Off", tone: prefs.adultContentEnabled ? .warning : .neutral)
        if prefs.adultContentEnabled {
          Button("Turn Off") { showAdultOffConfirmation = true }
            .buttonStyle(.catbird(.tonal, size: .sm))
            .disabled(isSavingPreferences)
        }
      }
      if !prefs.adultContentEnabled {
        Text("Adult content is off. It can only be turned on at bsky.app in a web browser.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, Space.sm)
    .settingsControl(Self.adultContentControl)
  }

  @ViewBuilder
  private func contentFilterRow(_ row: ContentFilterRow, prefs: ModerationPrefs) -> some View {
    switch row.control {
    case .selectable(let preference):
      LabelPreferenceSelector(
        title: row.name,
        description: row.description,
        outcome: ContentFilterPreview.outcome(for: row.identifier, prefs: prefs),
        selection: Binding(
          get: { pendingChoice?.preference(for: row.identifier) ?? preference },
          set: { saveContentFilter(row.identifier, $0) }))
        .disabled(isSavingPreferences)
    case .hiddenWhileAdultContentOff:
      LabelPreferenceStatusRow(
        title: row.name, description: row.description, value: .hide,
        note: "Hidden while adult content is off.", systemImage: "lock.fill")
    }
  }

  // MARK: - Loading and saving

  private func loadPreferences() async {
    let request = UUID()
    let account = appState.userDID
    let manager = appState.preferencesManager
    loadRequest = request
    if confirmedAccountDID != account { confirmedAccountDID = nil }
    isLoading = true
    isSavingPreferences = false
    pendingChoice = nil
    errorMessage = nil
    defer { if loadRequest == request { isLoading = false } }
    do {
      // A confirmed fetch rebuilds `appState.moderationPolicy` before it returns.
      _ = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
      guard loadRequest == request, manager.accountDID == account, appState.userDID == account else { return }
      confirmedAccountDID = account
    } catch {
      guard loadRequest == request, manager.accountDID == account else { return }
      let action = confirmedAccountDID == account ? "refresh your moderation settings" : "load your moderation settings"
      errorMessage = UserFacingError.message(for: error, action: action)
    }
  }

  private func saveContentFilter(_ identifier: String, _ preference: LabelPreference) {
    let writes = ContentFilterSettings.globalWrites(identifier: identifier, preference: preference)
    edit(pending: PendingLabelChoice(identifier: identifier, preference: preference),
         action: "save this content setting") { manager, account in
      try await manager.updateContentLabelPreferences(writes, expectedAccountDID: account)
    }
  }

  /// Runs one confirmed preference write. A confirmed write rebuilds `appState.moderationPolicy`
  /// before it returns, so the screen needs no local copy of the result.
  private func edit(
    pending: PendingLabelChoice? = nil,
    action: String,
    _ operation: @escaping @MainActor (PreferencesManager, String) async throws -> Void
  ) {
    guard confirmedPrefs != nil, !isLoading, !isSavingPreferences else { return }
    let account = appState.userDID
    let manager = appState.preferencesManager
    let request = loadRequest
    isSavingPreferences = true
    pendingChoice = pending
    errorMessage = nil
    Task { @MainActor in
      defer {
        if loadRequest == request, manager.accountDID == account, appState.userDID == account {
          isSavingPreferences = false
          pendingChoice = nil
        }
      }
      do {
        try await operation(manager, account)
      } catch {
        guard loadRequest == request, manager.accountDID == account, appState.userDID == account else { return }
        confirmedAccountDID = nil
        errorMessage = UserFacingError.message(for: error, action: action)
      }
    }
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { _ in
    NavigationStack {
      ModerationSettingsView()
    }
  }
}
#endif
