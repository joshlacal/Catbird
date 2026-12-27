import SwiftUI
import Petrel

struct AdvancedSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.settingsDraftGuard) private var draftGuard
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  
  // Predefined AppView options
  enum AppViewOption: String, CaseIterable, Identifiable, Sendable {
    case blueskyPBC = "Bluesky PBC"
    case blacksky = "Blacksky"
    case eurosky = "Eurosky"
    case custom = "Custom"
    
    var id: String { rawValue }

    var displayName: LocalizedStringResource {
      switch self {
      case .blueskyPBC: LocalizedStringResource("Bluesky", comment: "App server provider option.")
      case .blacksky: LocalizedStringResource("Blacksky", comment: "App server provider option.")
      case .eurosky: LocalizedStringResource("Eurosky", comment: "App server provider option.")
      case .custom: LocalizedStringResource("Custom", comment: "Custom app server provider option.")
      }
    }
    
    var did: String? {
      switch self {
      case .blueskyPBC:
        return "did:web:api.bsky.app#bsky_appview"
      case .blacksky:
        return "did:web:api.blacksky.community#bsky_appview"
      case .eurosky:
        return "did:web:api.eurosky.network#bsky_appview"
      case .custom:
        return nil
      }
    }

    /// Maps a persisted AppView service DID to a preset option or `.custom`.
    static func resolve(did rawDID: String) -> (option: AppViewOption, customDID: String) {
      let trimmed = rawDID.trimmingCharacters(in: .whitespacesAndNewlines)
      if let match = allCases.first(where: { $0.did == trimmed }) {
        return (match, "")
      }
      return (.custom, trimmed)
    }
  }
  
  // Predefined Chat options
  enum ChatOption: String, CaseIterable, Identifiable {
    case blueskyPBC = "Bluesky PBC"
    case custom = "Custom"
    
    var id: String { rawValue }

    var displayName: LocalizedStringResource {
      switch self {
      case .blueskyPBC: LocalizedStringResource("Bluesky PBC", comment: "Chat service provider option.")
      case .custom: LocalizedStringResource("Custom", comment: "Custom chat service provider option.")
      }
    }
    
    var did: String? {
      switch self {
      case .blueskyPBC:
        return "did:web:api.bsky.chat#bsky_chat"
      case .custom:
        return nil
      }
    }
  }
  
  @State private var selectedAppViewOption: AppViewOption = .blueskyPBC
  @State private var selectedChatOption: ChatOption = .blueskyPBC
  @State private var customAppViewDID: String = ""
  @State private var customChatDID: String = ""
  @State private var activeSaveID: UUID?
  private var isSaving: Bool { activeSaveID != nil }
  @State private var showingSaveConfirmation = false
  @State private var saveOutcomeUnconfirmed = false
  @State private var confirmingReload = false
  @State private var error: Error?
  let initialFocus: SettingsControlID?
  @State private var originDID: String?
  @State private var isLoadingProviders = true
  @State private var baseline: ProviderDraft?
  @State private var grantedScopes: Set<String>?
  @State private var confirmingDeparture = false
  private struct ProviderDraft: Equatable {
    let appView: AppViewOption
    let chat: ChatOption
    let customAppView: String
    let customChat: String
  }
  private var currentDraft: ProviderDraft { ProviderDraft(appView: selectedAppViewOption, chat: selectedChatOption, customAppView: customAppViewDID.trimmingCharacters(in: .whitespacesAndNewlines), customChat: customChatDID.trimmingCharacters(in: .whitespacesAndNewlines)) }
  private var hasUnsavedChanges: Bool { baseline.map { $0 != currentDraft } ?? false }

  /// Accepts `did:web:` or `did:plc:` followed by an identifier, with an optional `#fragment`.
  static func serverAddressError(_ raw: String) -> String? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty {
      return String(localized: "Enter a server address.", comment: "Validation error for an empty server address.")
    }
    let pattern = "^did:(web|plc):[A-Za-z0-9._:%-]+(#[A-Za-z0-9._-]+)?$"
    if value.range(of: pattern, options: .regularExpression) == nil {
      return String(localized: "Use an address that starts with did:web: or did:plc:, like did:web:example.com#bsky_appview.", comment: "Validation error for a malformed server address.")
    }
    return nil
  }
  private var appViewAddressError: String? {
    selectedAppViewOption == .custom ? Self.serverAddressError(customAppViewDID) : nil
  }
  private var chatAddressError: String? {
    selectedChatOption == .custom ? Self.serverAddressError(customChatDID) : nil
  }
  /// Returns the kind of custom server blocked from saving under `grantedScopes`, if any.
  /// Default Bluesky app and chat servers are never treated as a custom server mismatch.
  nonisolated static func unsupportedCustomServerKind(
    appViewDID: String,
    chatDID: String,
    grantedScopes: Set<String>?
  ) -> CatbirdOAuthScopes.ServerAudienceKind? {
    guard let grantedScopes,
      let mismatch = CatbirdOAuthScopes.customServerMismatch(
        appViewDID: appViewDID,
        chatDID: chatDID,
        grantedScopes: grantedScopes
      )
    else { return nil }
    if mismatch.appViewUnsupported { return .appView }
    if mismatch.chatUnsupported { return .chat }
    return nil
  }

  private var isAppViewScopeUnsupported: Bool {
    guard selectedAppViewOption == .custom,
      let grantedScopes,
      appViewAddressError == nil,
      !CatbirdOAuthScopes.isDefaultBlueskyServer(customAppViewDID, kind: .appView)
    else { return false }
    return CatbirdOAuthScopes.appViewCoverage(
      forServiceDID: customAppViewDID,
      grantedScopes: grantedScopes
    ) == .unsupported
  }
  private var isChatScopeUnsupported: Bool {
    guard selectedChatOption == .custom,
      let grantedScopes,
      chatAddressError == nil,
      !CatbirdOAuthScopes.isDefaultBlueskyServer(customChatDID, kind: .chat)
    else { return false }
    return CatbirdOAuthScopes.chatCoverage(
      forServiceDID: customChatDID,
      grantedScopes: grantedScopes
    ) == .unsupported
  }
  private var hasUnsupportedCustomServer: Bool {
    isAppViewScopeUnsupported || isChatScopeUnsupported
  }
  private var persistedCustomServerMismatch: CatbirdOAuthScopes.CustomServerAuthorizationMismatch? {
    guard let baseline, let grantedScopes else { return nil }
    return CatbirdOAuthScopes.customServerMismatch(
      appViewDID: baseline.appView.did ?? baseline.customAppView,
      chatDID: baseline.chat.did ?? baseline.customChat,
      grantedScopes: grantedScopes
    )
  }
  private var isDraftValid: Bool {
    appViewAddressError == nil && chatAddressError == nil && !hasUnsupportedCustomServer
  }
  private var isAtBlueskyDefaults: Bool { selectedAppViewOption == .blueskyPBC && selectedChatOption == .blueskyPBC }
  init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }
  
  var body: some View {
    ResponsiveContentView {
      SettingsFocusedForm(initialFocus: initialFocus == nil || baseline != nil ? initialFocus : .init(rawValue: "advanced.providerRetryLoad"), isReady: !isLoadingProviders) {
        SettingsScopeSection(
          explanation:
            "Choose which servers power your timeline, profiles, search, and chat messages. Your choice is saved with this account."
        )
        if isLoadingProviders { Section { ProgressView("Loading servers…") } }
        else if baseline == nil {
          Section {
            Text("Couldn’t load servers. Your current servers are unchanged.").foregroundStyle(.secondary)
            Button("Try Again") { Task { _ = await loadCurrentSettings(); publishDraftGuard() } }
              .settingsControl(.init(rawValue: "advanced.providerRetryLoad"))
          }
        }
        if saveOutcomeUnconfirmed {
          Section("Save Not Confirmed") {
            Text("Catbird couldn’t confirm which servers were saved. Your choices are still here. Reload to check, or try again.")
              .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Reload Saved Servers") { confirmingReload = true }
            Button("Retry These Choices") { Task { await saveChanges() } }
          }
          .disabled(isSaving || isLoadingProviders)
          .settingsControl(.init(rawValue: "advanced.providerRecovery"))
        }
        if !isLoadingProviders, let mismatch = persistedCustomServerMismatch {
          persistedRecoverySection(for: mismatch)
        }
        appViewSection.settingsControl(.init(rawValue: "advanced.appView")).disabled(baseline == nil || isSaving)
        chatSection.settingsControl(.init(rawValue: "advanced.chatProvider")).disabled(baseline == nil || isSaving)
        resetSection.disabled(baseline == nil || isSaving)
        saveSection
        warningSection
      }
    }
    .navigationTitle("Servers")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .appDisplayScale(appState: appState)
    .contrastAwareBackground(appState: appState, defaultColor: Color.systemBackground)
    .task(id: appState.userDID) {
      originDID = appState.userDID
      baseline = nil
      _ = await loadCurrentSettings()
      publishDraftGuard()
    }
    .onChange(of: currentDraft) { _, _ in publishDraftGuard() }
    .interactiveDismissDisabled(hasUnsavedChanges || saveOutcomeUnconfirmed || isSaving)
    .navigationBarBackButtonHidden(hasUnsavedChanges || saveOutcomeUnconfirmed || isSaving)
    .toolbar {
      if hasUnsavedChanges || saveOutcomeUnconfirmed {
        ToolbarItem(placement: .cancellationAction) {
          Button("Back", systemImage: "chevron.backward") { confirmingDeparture = true }.disabled(isSaving)
        }
      }
    }
    .confirmationDialog("Unsaved Server Changes", isPresented: $confirmingDeparture, titleVisibility: .visible) {
      if isDraftValid {
        Button("Save") { Task { if await resolveDraft(save: true) { dismiss() } } }
      }
      Button("Discard Changes", role: .destructive) { Task { if await resolveDraft(save: false) { dismiss() } } }
      Button("Stay", role: .cancel) { }
    }
    .onDisappear { if draftGuard?.accountDID == originDID { draftGuard?.hasChanges = false; draftGuard?.resolve = nil } }
    .confirmationDialog("Reload Saved Servers?", isPresented: $confirmingReload, titleVisibility: .visible) {
      Button("Reload Saved Servers") { Task { _ = await loadCurrentSettings(reconcileRuntime: true); publishDraftGuard() } }
      Button("Keep Typed Choices", role: .cancel) { }
    } message: { Text("Replace your choices with the servers saved to this account.") }
    .alert("Servers Saved", isPresented: $showingSaveConfirmation) {
      Button("OK") {
        showingSaveConfirmation = false
      }
    } message: {
      Text("Your server settings were saved.")
    }
    .alert(error.map { ($0 as NSError).code } == -4 ? "Couldn’t Reload Servers" : "Couldn’t Save Servers", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("OK") {
        error = nil
      }
    } message: {
      if let error {
        let nsError = error as NSError
        let alertMessage: String = if nsError.domain == "AdvancedSettings",
           let customDescription = nsError.userInfo[NSLocalizedDescriptionKey] as? String,
           !customDescription.isEmpty
        {
          customDescription
        } else {
          UserFacingError.message(
            for: error,
            action: String(localized: "save server settings", comment: "Action phrase when saving server settings fails")
          ) ?? String(localized: "Couldn’t save server settings. Try again.", comment: "Fallback error when saving server settings fails")
        }
        Text(alertMessage)
      }
    }
  }
  
  @MainActor private func publishDraftGuard() {
    draftGuard?.accountDID = originDID
    draftGuard?.hasChanges = hasUnsavedChanges || saveOutcomeUnconfirmed || isSaving
    draftGuard?.resolve = { save in await self.resolveDraft(save: save) }
  }
  @MainActor private func resolveDraft(save: Bool) async -> Bool {
    guard !isSaving else { return false }
    guard originDID == appState.userDID && originDID.map(SettingsAccountBoundary.isCurrent) == true else { return false }
    if save {
      let didSave = await saveChanges()
      return didSave && !isSaving && !hasUnsavedChanges && !saveOutcomeUnconfirmed
    }
    if saveOutcomeUnconfirmed {
      let reloaded = await loadCurrentSettings(reconcileRuntime: true)
      publishDraftGuard()
      return reloaded
    }
    guard let baseline else { return false }
    selectedAppViewOption = baseline.appView
    selectedChatOption = baseline.chat
    customAppViewDID = baseline.customAppView
    customChatDID = baseline.customChat
    publishDraftGuard()
    return true
  }

  private var appViewSection: some View {
    Section("App Server") {
      VStack(alignment: .leading, spacing: Space.md) {
        Picker("App Server", selection: $selectedAppViewOption) {
          ForEach(AppViewOption.allCases.filter { $0 != .custom }) { option in
            Text(option.displayName).tag(option)
          }
        }
        .pickerStyle(.segmented)

        Text(appViewDescription)
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
      .padding(.vertical, Space.xs)

      DisclosureGroup(isExpanded: customExpandedBinding($selectedAppViewOption, custom: .custom, preset: .blueskyPBC)) {
        VStack(alignment: .leading, spacing: Space.md) {
          customServerField(
            text: $customAppViewDID, prompt: "did:web:example.com#bsky_appview",
            error: customAppViewDID.isEmpty ? nil : appViewAddressError)
          if isAppViewScopeUnsupported {
            CatbirdNotice(
              tone: .warning,
              title: "Not supported with current sign-in",
              message:
                "This sign-in session only authorizes Bluesky, Blacksky, and Eurosky app servers. Choose a preset above to save."
            )
          }
        }
      } label: {
        Text("Use a different app server")
          .appFont(AppTextRole.body)
      }
    }
  }

  private var chatSection: some View {
    Section("Chat Server") {
      VStack(alignment: .leading, spacing: Space.md) {
        Picker("Chat Server", selection: $selectedChatOption) {
          ForEach(ChatOption.allCases.filter { $0 != .custom }) { option in
            Text(option.displayName).tag(option)
          }
        }
        .pickerStyle(.segmented)

        Text("The chat server handles direct messages.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
      .padding(.vertical, Space.xs)

      DisclosureGroup(isExpanded: customExpandedBinding($selectedChatOption, custom: .custom, preset: .blueskyPBC)) {
        VStack(alignment: .leading, spacing: Space.md) {
          customServerField(
            text: $customChatDID, prompt: "did:web:example.com#bsky_chat",
            error: customChatDID.isEmpty ? nil : chatAddressError)
          if isChatScopeUnsupported {
            CatbirdNotice(
              tone: .warning,
              title: "Not supported with current sign-in",
              message: "This sign-in session only authorizes Bluesky’s chat server. Choose Bluesky PBC above to save."
            )
          }
        }
      } label: {
        Text("Use a different chat server")
          .appFont(AppTextRole.body)
      }
    }
  }

  private func persistedRecoverySection(
    for mismatch: CatbirdOAuthScopes.CustomServerAuthorizationMismatch
  ) -> some View {
    Section {
      CatbirdNotice(
        tone: .warning,
        title: Text("Custom server not supported with current sign-in"),
        message: Text(persistedRecoveryMessage(for: mismatch)),
        actionTitle: Text("Reset to Bluesky")
      ) {
        Task {
          await resetToBlueskyAndSave()
        }
      }
      .catbirdNoticeRow()
    }
    .disabled(isSaving || isLoadingProviders)
    .settingsControl(.init(rawValue: "advanced.customServerRecovery"))
  }

  private func persistedRecoveryMessage(
    for mismatch: CatbirdOAuthScopes.CustomServerAuthorizationMismatch
  ) -> String {
    switch (mismatch.appViewUnsupported, mismatch.chatUnsupported) {
    case (true, true):
      return String(
        localized:
          "Your saved custom app and chat servers aren’t authorized by this sign-in session. Reset to Bluesky to restore timelines and messages.",
        comment:
          "Recovery notice when both saved custom AppView and chat servers are unsupported by the active session."
      )
    case (true, false):
      return String(
        localized:
          "Your saved custom app server isn’t authorized by this sign-in session. Reset to Bluesky or choose a supported preset to restore timelines.",
        comment: "Recovery notice when the saved custom AppView server is unsupported by the active session."
      )
    case (false, true):
      return String(
        localized:
          "Your saved custom chat server isn’t authorized by this sign-in session. Reset to Bluesky to restore direct messages.",
        comment: "Recovery notice when the saved custom chat server is unsupported by the active session."
      )
    case (false, false):
      return ""
    }
  }

  /// Opening the disclosure selects the custom server; closing it goes back to Bluesky.
  private func customExpandedBinding<Option: Equatable>(
    _ selection: Binding<Option>, custom: Option, preset: Option
  ) -> Binding<Bool> {
    Binding(
      get: { selection.wrappedValue == custom },
      set: { selection.wrappedValue = $0 ? custom : preset }
    )
  }

  @ViewBuilder
  private func customServerField(text: Binding<String>, prompt: String, error: String?) -> some View {
    #if os(iOS)
    CatbirdTextField(
      text: text, prompt: prompt, label: "Server address",
      validationError: error, autocorrectionDisabled: true,
      keyboardType: .URL, autocapitalization: .never)
    #else
    CatbirdTextField(
      text: text, prompt: prompt, label: "Server address",
      validationError: error, autocorrectionDisabled: true)
    #endif
  }

  private var resetSection: some View {
    Section {
      Button("Reset to Bluesky", systemImage: "arrow.counterclockwise") {
        resetToDefaults()
      }
      .disabled(isSaving || isAtBlueskyDefaults)
    } footer: {
      Text("Switches both servers back to Bluesky’s. Choose Save Changes to apply it.")
    }
  }

  private var saveSection: some View {
    Section {
      Button {
        Task {
          await saveChanges()
        }
      } label: {
        HStack {
          if isSaving {
            ProgressView()
              .progressViewStyle(.circular)
              #if os(iOS)
              .scaleEffect(0.8)
              #endif
          }
          Text(isSaving ? "Saving…" : "Save Changes")
                .appFont(AppTextRole.body).bold()
        }
        .frame(maxWidth: .infinity)
      }
      .disabled(!hasUnsavedChanges || isSaving || !isDraftValid)
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }

  private var warningSection: some View {
    Section {
      CatbirdNotice(
        tone: .warning,
        title: "Change these only if you know the server",
        message: "App servers can show different views of Bluesky, and some features may not work with every one. If content stops loading, choose Reset to Bluesky.")
      .catbirdNoticeRow()
    }
  }

  private var appViewDescription: String {
    switch selectedAppViewOption {
    case .blueskyPBC:
      return String(localized: "The official app server, run by Bluesky PBC.", comment: "App server provider description.")
    case .blacksky:
      return String(localized: "An app server with its own moderation, run by Blacksky Algorithms Inc.", comment: "App server provider description.")
    case .eurosky:
      return String(localized: "An independent, EU-hosted app server run by Eurosky.", comment: "App server provider description.")
    case .custom:
      return String(localized: "Use an app server you enter yourself. It provides your timeline, profiles, and search.", comment: "Custom app server description.")
    }
  }
  
  private func loadCurrentSettings(reconcileRuntime: Bool = false) async -> Bool {
    let expectedAppState = appState
    let expectedDID = expectedAppState.userDID
    let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
    let token = reconcileRuntime ? SettingsAccountOperationGate.begin(for: expectedDID) : nil
    if reconcileRuntime && token == nil { error = SettingsProviderTransaction.Failure.operationInProgress; return false }
    isLoadingProviders = true
    defer {
      isLoadingProviders = false
      if let token { SettingsAccountOperationGate.end(token: token) }
    }
    guard let client = expectedAppState.atProtoClient,
          SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return false }
    do {
      let account = try await expectedAppState.performSettingsAccountOperation {
        guard SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { throw CancellationError() }
        guard let account = await client.getCurrentAccount(), account.did == expectedDID,
              !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else {
          throw CancellationError()
        }
        if reconcileRuntime {
          await client.updateServiceDIDs(bskyAppViewDID: account.bskyAppViewDID, bskyChatDID: account.bskyChatDID)
          guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { throw CancellationError() }
        }
        return account
      }
      guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return false }

      showSavedServers(of: account)

      baseline = currentDraft
      guard
        await refreshGrantedScopes(
          client: client, account: account, appState: expectedAppState, revision: expectedRevision)
      else { return false }
      if reconcileRuntime { saveOutcomeUnconfirmed = false; error = nil }
      return true
    } catch {
      guard SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return false }
      if reconcileRuntime {
        self.error = NSError(
          domain: "AdvancedSettings", code: -4,
          userInfo: [
            NSLocalizedDescriptionKey: String(
              localized: "Couldn’t reload saved servers. Your choices are still here. Try again.",
              comment: "Error when reloading saved service providers fails.")
          ])
      }
      return false
    }
  }

  /// Reads what this session may reach, for the unsupported-server notices.
  /// Returns false when the account changed while asking.
  private func refreshGrantedScopes(
    client: ATProtoClient, account: Account, appState expectedAppState: AppState, revision: UInt64
  ) async -> Bool {
    if case .gateway = await client.currentAuthMode {
      let resolvedScopes = Set(await expectedAppState.resolveGrantedOAuthScopes())
      guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(account.did, revision: revision) else {
        return false
      }
      grantedScopes = resolvedScopes.isEmpty ? nil : resolvedScopes
    } else {
      grantedScopes = nil
    }
    CatbirdOAuthScopes.updateActiveServerAuthorizationContext(
      accountDID: account.did,
      appViewDID: account.bskyAppViewDID,
      chatDID: account.bskyChatDID,
      grantedScopes: grantedScopes
    )
    return true
  }

  private func showSavedServers(of account: Account) {
    let resolvedAppView = AppViewOption.resolve(did: account.bskyAppViewDID)
    selectedAppViewOption = resolvedAppView.option
    customAppViewDID = resolvedAppView.customDID

    if account.bskyChatDID == "did:web:api.bsky.chat#bsky_chat" {
      selectedChatOption = .blueskyPBC
      customChatDID = ""
    } else {
      selectedChatOption = .custom
      customChatDID = account.bskyChatDID
    }
  }

  private func resetToDefaults() {
    selectedAppViewOption = .blueskyPBC
    selectedChatOption = .blueskyPBC
    customAppViewDID = ""
    customChatDID = ""
    publishDraftGuard()
  }

  @MainActor
  private func resetToBlueskyAndSave() async {
    resetToDefaults()
    await saveChanges()
  }

  private func unsupportedServerError(appViewDID: String, chatDID: String) -> NSError? {
    let kind = Self.unsupportedCustomServerKind(
      appViewDID: appViewDID, chatDID: chatDID, grantedScopes: grantedScopes)
    let code: Int
    let message: String
    switch kind {
    case .appView:
      code = -6
      message = String(
        localized:
          "This sign-in session only authorizes Bluesky, Blacksky, and Eurosky app servers. Choose a preset above to save.",
        comment: "Error when attempting to save an unauthorized custom AppView DID on a granular session.")
    case .chat:
      code = -7
      message = String(
        localized: "This sign-in session only authorizes Bluesky’s chat server. Choose Bluesky PBC above to save.",
        comment: "Error when attempting to save an unauthorized custom chat DID on a granular session.")
    case nil:
      return nil
    }
    return NSError(domain: "AdvancedSettings", code: code, userInfo: [NSLocalizedDescriptionKey: message])
  }

  /// A session signed in with granular permissions holds Bluesky app access for the
  /// Bluesky AppView only. Ask for the chosen preset before switching to it, so the
  /// switch never leaves the account unable to load anything.
  private func ensureAppViewPermission(
    _ permission: GatewayPermission, accountDID: String, revision: UInt64, appState expectedAppState: AppState
  ) async -> Bool {
    do {
      try await AppStateManager.shared.authentication.ensureGatewayPermission(permission) { authURL in
        try await webAuthenticationSession.authenticateCatbird(
          using: authURL,
          callbackRoute: .permissionCallback,
          preferredBrowserSession: .shared
        )
      }
    } catch is CancellationError {
      return false
    } catch GatewayPermissionError.cancelled {
      return false
    } catch {
      self.error = error
      return false
    }
    guard SettingsAccountBoundary.isCurrent(accountDID, revision: revision),
      expectedAppState.userDID == accountDID
    else { return false }
    let refreshedScopes = Set(await expectedAppState.resolveGrantedOAuthScopes())
    if !refreshedScopes.isEmpty {
      grantedScopes = refreshedScopes
    }
    return true
  }

  @discardableResult
  private func saveChanges() async -> Bool {
    // A queued Save or departure resolver cannot mutate the owning save's state.
    guard activeSaveID == nil else { return false }
    let requestedDraft = currentDraft
    let expectedAppState = appState
    let expectedRevision = AppStateManager.shared.settingsAccountContextRevision
    guard let expectedDID = originDID, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision),
      let savedDraft = baseline, expectedAppState.userDID == expectedDID, let client = expectedAppState.atProtoClient
    else {
      error = NSError(
        domain: "AdvancedSettings",
        code: -1,
        userInfo: [
          NSLocalizedDescriptionKey: String(
            localized: "Sign in again to change servers.",
            comment: "Error when saving service providers without an active session.")
        ]
      )
      return false
    }
    
    // Determine final DIDs based on selections
    let finalAppViewDID: String
    if let predefinedDID = requestedDraft.appView.did {
      finalAppViewDID = predefinedDID
    } else {
      finalAppViewDID = requestedDraft.customAppView
    }

    let finalChatDID: String
    if let predefinedDID = requestedDraft.chat.did {
      finalChatDID = predefinedDID
    } else {
      finalChatDID = requestedDraft.customChat
    }
    
    // Validate DIDs
    guard Self.serverAddressError(finalAppViewDID) == nil else {
      error = NSError(
        domain: "AdvancedSettings",
        code: -2,
        userInfo: [NSLocalizedDescriptionKey: String(localized: "Enter a valid app server address. It starts with did:web: or did:plc:.", comment: "Validation error for custom AppView DID.")]
      )
      return false
    }

    guard Self.serverAddressError(finalChatDID) == nil else {
      error = NSError(
        domain: "AdvancedSettings",
        code: -3,
        userInfo: [NSLocalizedDescriptionKey: String(localized: "Enter a valid chat server address. It starts with did:web: or did:plc:.", comment: "Validation error for custom chat DID.")]
      )
      return false
    }

    if let refusal = unsupportedServerError(appViewDID: finalAppViewDID, chatDID: finalChatDID) {
      error = refusal
      return false
    }

    if finalAppViewDID != (savedDraft.appView.did ?? savedDraft.customAppView),
       let permission = GatewayPermission.appViewPermission(forServiceDID: finalAppViewDID),
       case .gateway = await client.currentAuthMode {
      guard
        await ensureAppViewPermission(
          permission, accountDID: expectedDID, revision: expectedRevision, appState: expectedAppState)
      else { return false }
    }

    let saveID = UUID()
    activeSaveID = saveID
    publishDraftGuard()
    defer {
      if activeSaveID == saveID {
        activeSaveID = nil
        publishDraftGuard()
      }
    }
    var didAttemptSDKSave = false

    do {
      // Update and persist the DIDs
      let original = SettingsProviderServiceDIDs(
        appView: savedDraft.appView.did ?? savedDraft.customAppView, chat: savedDraft.chat.did ?? savedDraft.customChat)
      let requested = SettingsProviderServiceDIDs(appView: finalAppViewDID, chat: finalChatDID)
      try await expectedAppState.performSettingsAccountOperation {
        try await SettingsProviderTransaction.apply(accountDID: expectedDID, requested: requested, original: original,
          isCurrent: { SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) },
          persist: { values in
            didAttemptSDKSave = true
            try await client.updateAndPersistServiceDIDs(bskyAppViewDID: values.appView, bskyChatDID: values.chat)
          },
          restoreRuntime: { values in
            await client.updateServiceDIDs(bskyAppViewDID: values.appView, bskyChatDID: values.chat)
          })
      }

      guard activeSaveID == saveID, !Task.isCancelled,
            SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return false }
      baseline = requestedDraft
      CatbirdOAuthScopes.updateActiveServerAuthorizationContext(
        accountDID: expectedDID,
        appViewDID: finalAppViewDID,
        chatDID: finalChatDID,
        grantedScopes: grantedScopes
      )
      saveOutcomeUnconfirmed = false
      publishDraftGuard()
      showingSaveConfirmation = true
      return true
    } catch {
      guard activeSaveID == saveID, SettingsAccountBoundary.isCurrent(expectedDID, revision: expectedRevision) else { return false }
      saveOutcomeUnconfirmed = saveOutcomeUnconfirmed || didAttemptSDKSave
      publishDraftGuard()
      if didAttemptSDKSave {
        self.error = NSError(domain: "AdvancedSettings", code: -5, userInfo: [NSLocalizedDescriptionKey: String(localized: "Catbird couldn’t confirm which servers were saved. Your choices are still here. Reload to check, or try again.", comment: "Error when SDK provider persistence outcome could not be confirmed.")])
      } else {
        self.error = error
      }
    }
    
    return false
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
        AdvancedSettingsView()
      }
  }
}
#endif

