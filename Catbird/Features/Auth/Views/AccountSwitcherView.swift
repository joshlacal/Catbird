import AuthenticationServices
import OSLog
import Petrel
import SwiftUI
import NukeUI

// MARK: - Sheet Frame

/// macOS sheets size to their content's ideal size, and a `List` or
/// `ContentUnavailableView` has no intrinsic height, so the sheet collapsed to its
/// title and toolbar. Size both the list inside the navigation stack, so the stack
/// itself reports a usable ideal size, and the stack, so the sheet window gets a
/// minimum. The embedded signed-out screen (no dismiss button) fills its window
/// instead, and iOS uses its own detents.
private struct AccountSwitcherSheetFrame: ViewModifier {
  enum Layer {
    /// The account list inside the navigation stack.
    case content
    /// The navigation stack that is the sheet's root.
    case sheet
  }

  let isSheet: Bool
  let layer: Layer

  @ViewBuilder
  func body(content: Content) -> some View {
    #if os(macOS)
    if isSheet {
      switch layer {
      case .content:
        content.frame(minWidth: 420, idealWidth: 480, minHeight: 320, idealHeight: 440)
      case .sheet:
        content.frame(minWidth: 420, idealWidth: 480, minHeight: 380, idealHeight: 520)
      }
    } else {
      content
    }
    #else
    content
    #endif
  }
}

// MARK: - Add Account Completion Gate

/// Pure completion state machine governing auto-dismissal of `AccountSwitcherView`
/// after an Add Account flow succeeds and the new account becomes active.
struct AccountSwitcherAddAccountCompletionState: Equatable, Sendable {
  private(set) var isAwaitingAddAccount = false
  private(set) var targetDID: String?
  private(set) var hasReloadedAccounts = false

  nonisolated mutating func beginAddAccount() {
    isAwaitingAddAccount = true
    targetDID = nil
    hasReloadedAccounts = false
  }

  /// Called when the Add Account sheet (`LoginView`) closes.
  /// If no new account authenticated, cancels pending auto-dismissal.
  nonisolated mutating func handleAddAccountSheetDismissed() {
    if targetDID == nil {
      isAwaitingAddAccount = false
    }
  }

  /// Records authentication of `did` during an Add Account flow.
  /// Returns `true` the first time a target DID is recorded for this attempt.
  @discardableResult
  nonisolated mutating func recordAuthenticated(did: String) -> Bool {
    guard isAwaitingAddAccount else { return false }
    isAwaitingAddAccount = false
    targetDID = did
    hasReloadedAccounts = false
    return true
  }

  /// Observes an `AuthState` transition during an Add Account flow.
  /// Returns the newly authenticated DID when a fresh authentication succeeds.
  @discardableResult
  nonisolated mutating func handleAuthStateChange(from oldState: AuthState, to newState: AuthState) -> String? {
    guard isAwaitingAddAccount else { return nil }
    guard case .authenticated(let did) = newState else { return nil }
    if case .authenticated(let previousDID) = oldState, previousDID == did {
      return nil
    }
    return recordAuthenticated(did: did) ? did : nil
  }

  nonisolated mutating func markAccountsReloaded(for did: String) {
    guard targetDID == did else { return }
    hasReloadedAccounts = true
  }

  nonisolated func shouldDismiss(
    showsDismissButton: Bool,
    isAddingAccountSheetPresented: Bool,
    isTransitioning: Bool,
    isLifecycleAuthenticated: Bool,
    lifecycleUserDID: String?,
    authStateUserDID: String?
  ) -> Bool {
    guard showsDismissButton,
          !isAddingAccountSheetPresented,
          let targetDID,
          hasReloadedAccounts,
          !isTransitioning,
          isLifecycleAuthenticated,
          lifecycleUserDID == targetDID,
          authStateUserDID == targetDID else {
      return false
    }
    return true
  }

  nonisolated mutating func reset() {
    isAwaitingAddAccount = false
    targetDID = nil
    hasReloadedAccounts = false
  }
}

struct AccountSwitcherView: View {
  // MARK: - Environment
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Environment(\.dismiss) private var dismiss

  // MARK: - Presentation
  private let showsDismissButton: Bool
  
  // MARK: - Draft Transfer
  /// Immutable source editor snapshot; cancellation never commits this transfer.
  private let composerTransfer: ComposerEditingSnapshot?
  private let onSwitchCompleted: (@MainActor (AccountSwitchOutcome) -> Void)?

  // MARK: - State
  @State private var accounts: [AccountViewModel] = []
  @State private var isAddingAccount = false
  @State private var error: String?
  @State private var isLoading = false
  @State private var isSwitchingAccount = false
  @State private var showConfirmRemove: AccountViewModel?
  @State private var showConfirmSignOut: AccountViewModel?

  @State private var authenticationCancelled = false
  @State private var reauthenticatedTargetDID: String?
  @State private var addAccountCompletion = AccountSwitcherAddAccountCompletionState()
  @State private var registeredSceneContext: SceneNavigationContext?

  // Logger
  private let logger = Logger(subsystem: "blue.catbird", category: "AccountSwitcher")
  
  init(
    showsDismissButton: Bool = true,
    composerTransfer: ComposerEditingSnapshot? = nil,
    onSwitchCompleted: (@MainActor (AccountSwitchOutcome) -> Void)? = nil
  ) {
    self.showsDismissButton = showsDismissButton
    self.composerTransfer = composerTransfer
    self.onSwitchCompleted = onSwitchCompleted
  }

  // Model for account display
  struct AccountViewModel: Identifiable {
    let id: String // Using DID as identifier
    let did: String
    let handle: String
    let displayName: String?
    let avatar: URL?
    let isActive: Bool
    
    /// - Parameters:
    ///   - activeDID: The account whose session is loaded in the app, or nil when no
    ///     account is signed in. Only that account is marked Active.
    ///   - previous: The row this account had before, so a refresh without a fresh
    ///     profile keeps the name and avatar it already showed.
    init(
      from accountInfo: AuthenticationManager.AccountInfo,
      profile: AppBskyActorDefs.ProfileViewDetailed?,
      activeDID: String?,
      previous: AccountViewModel? = nil
    ) {
      self.id = accountInfo.did
      self.did = accountInfo.did
      self.isActive = activeDID != nil && accountInfo.did == activeDID
      // A fresh profile is authoritative, so a removed name or avatar stays removed.
      if let profile {
        self.handle = profile.handle.description
        self.displayName = profile.displayName
        self.avatar = profile.finalAvatarURL()
        return
      }
      // Otherwise: row already shown -> cached data -> stored handle -> shortened DID.
      // Never show the full raw DID
      self.handle = previous?.handle
        ?? accountInfo.cachedHandle
        ?? accountInfo.handle
        ?? Self.shortenedIdentifier(accountInfo.did)
      self.displayName = previous?.displayName
        ?? accountInfo.cachedDisplayName
      self.avatar = previous?.avatar
        ?? accountInfo.cachedAvatarURL
    }

    /// Builds the switcher's rows from the saved accounts, in their saved order.
    /// Accounts no longer saved drop out, and the Active mark follows `activeDID`
    /// rather than the saved list, which can still name an account that is signing out.
    static func rows(
      from accountInfos: [AuthenticationManager.AccountInfo],
      activeDID: String?,
      profiles: [String: AppBskyActorDefs.ProfileViewDetailed] = [:],
      previous: [AccountViewModel] = []
    ) -> [AccountViewModel] {
      let previousByDID = Dictionary(previous.map { ($0.did, $0) }, uniquingKeysWith: { first, _ in first })
      return accountInfos.map { accountInfo in
        AccountViewModel(
          from: accountInfo,
          profile: profiles[accountInfo.did],
          activeDID: activeDID,
          previous: previousByDID[accountInfo.did]
        )
      }
    }

    /// e.g. "did:plc:abcd…wxyz", shown only until the account's handle is known.
    private static func shortenedIdentifier(_ did: String) -> String {
      guard did.count > 20 else { return did }
      return "\(did.prefix(12))…\(did.suffix(4))"
    }
  }

  var body: some View {
    NavigationStack {
      contentView
        .modifier(AccountSwitcherSheetFrame(isSheet: showsDismissButton, layer: .content))
        .navigationTitle("Accounts")
        .modifier(ToolbarTitleModifier())
        .toolbar { toolbarContent }
        .sheet(isPresented: $isAddingAccount) {
          LoginView(
            isAddingNewAccount: true,
            isPresentedModally: true,
            onAddAccountAuthenticated: { did in
              if addAccountCompletion.recordAuthenticated(did: did) {
                startAddAccountCompletionReload(for: did)
              }
            }
          )
          .environment(appStateManager)
        }
        .alert(
          "Remove Account",
          isPresented: showConfirmRemoveBinding,
          presenting: showConfirmRemove,
          actions: removeAccountAlertActions,
          message: removeAccountAlertMessage
        )
        .alert(
          "Sign Out",
          isPresented: showConfirmSignOutBinding,
          presenting: showConfirmSignOut,
          actions: signOutAccountAlertActions,
          message: signOutAccountAlertMessage
        )
        .onChange(of: appStateManager.authentication.state, handleAuthStateChange)
        .onChange(of: appStateManager.lifecycle.appState?.pendingReauthenticationRequest, handleReauthRequestChange)
        .onChange(of: isAddingAccount, handleIsAddingAccountChange)
        .onChange(of: appStateManager.lifecycle) { _, _ in
          finishReauthenticationIfReady()
          finishAddAccountIfReady()
        }
        .onChange(of: appStateManager.lifecycle.userDID) { _, _ in rebuildRowsFromSavedAccounts() }
        .onChange(of: appStateManager.isTransitioning) { _, _ in
          finishReauthenticationIfReady()
          finishAddAccountIfReady()
        }
        .onAppear { registerSwitcherPresentationIfNeeded() }
        .onChange(of: sceneContext?.activityRegistrationID) { _, _ in
          registerSwitcherPresentationIfNeeded()
        }
        .onDisappear { unregisterSwitcherPresentation() }
        .task { await loadAccounts() }
    }
    .modifier(AccountSwitcherSheetFrame(isSheet: showsDismissButton, layer: .sheet))
    .interactiveDismissDisabled(isSwitchingAccount)
  }

  // MARK: - Body Subviews

  @ViewBuilder
  private var contentView: some View {
    ZStack {
      if isLoading {
        ProgressView("Loading accounts…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        accountsContentView
      }
    }
  }

  private var showConfirmRemoveBinding: Binding<Bool> {
    Binding(
      get: { showConfirmRemove != nil },
      set: { if !$0 { showConfirmRemove = nil } }
    )
  }

  private var showConfirmSignOutBinding: Binding<Bool> {
    Binding(
      get: { showConfirmSignOut != nil },
      set: { if !$0 { showConfirmSignOut = nil } }
    )
  }

  @ToolbarContentBuilder
  private var toolbarContent: some ToolbarContent {
    #if os(iOS)
    if showsDismissButton {
      ToolbarItem(placement: .cancellationAction) {
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark")
        }
        .accessibilityLabel("Close")
        .disabled(isSwitchingAccount)
      }
    }

    ToolbarItem(placement: .primaryAction) {
      EditButton()
        .disabled(isSwitchingAccount)
    }

    ToolbarItem(placement: .primaryAction) {
      Button {
        isAddingAccount = true
      } label: {
        Image(systemName: "plus")
      }
      .accessibilityLabel("Add Account")
      .disabled(isSwitchingAccount)
    }
    #elseif os(macOS)
    if showsDismissButton {
      ToolbarItem(placement: .cancellationAction) {
          Button {
              dismiss()
          } label: {
              Image(systemName: "xmark")
          }
          .accessibilityLabel("Close")
          .disabled(isSwitchingAccount)
      }
    }

    ToolbarItem(placement: .primaryAction) {
      Button {
        isAddingAccount = true
      } label: {
        Image(systemName: "plus")
      }
      .accessibilityLabel("Add Account")
      .disabled(isSwitchingAccount)
    }
    #endif
  }

  @ViewBuilder
  private func removeAccountAlertActions(_ account: AccountViewModel) -> some View {
    Button("Remove", role: .destructive) {
      Task {
        await removeAccount(account)
      }
    }
    Button("Cancel", role: .cancel) {
      showConfirmRemove = nil
    }
  }

  @ViewBuilder
  private func removeAccountAlertMessage(_ account: AccountViewModel) -> some View {
    Text(
      "Remove @\(account.handle) from Catbird? This doesn’t delete the account, and you can add it again later.",
      comment: "Confirmation alert message when removing a saved account. Placeholder is the account handle."
    )
  }

  @ViewBuilder
  private func signOutAccountAlertActions(_ account: AccountViewModel) -> some View {
    Button("Sign Out", role: .destructive) {
      Task {
        await signOutActiveAccount()
      }
    }
    Button("Cancel", role: .cancel) {
      showConfirmSignOut = nil
    }
  }

  @ViewBuilder
  private func signOutAccountAlertMessage(_ account: AccountViewModel) -> some View {
    Text(
      "Sign out of @\(account.handle)? You can sign back in anytime.",
      comment: "Confirmation alert message when signing out of the active account from the account switcher. Placeholder is the account handle."
    )
  }

  // MARK: - onChange Handlers

  private func handleAuthStateChange(_ oldValue: AuthState, _ newValue: AuthState) {
    if let addedDID = addAccountCompletion.handleAuthStateChange(from: oldValue, to: newValue) {
      startAddAccountCompletionReload(for: addedDID)
      return
    }
    if case .authenticated = newValue {
      Task {
        await loadAccounts()
      }
    } else {
      // Signing out republishes the saved accounts with none signed in.
      rebuildRowsFromSavedAccounts()
    }
  }

  /// The account whose session is loaded in the app. It is nil from the moment
  /// sign-out starts, before the auth manager has finished revoking the session.
  private var activeAccountDID: String? {
    appStateManager.lifecycle.userDID
  }

  /// Re-reads the saved accounts without a network call, keeping each row's
  /// name and avatar, so the list and its Active mark never lag the app.
  private func rebuildRowsFromSavedAccounts() {
    accounts = AccountViewModel.rows(
      from: appStateManager.authentication.availableAccounts,
      activeDID: activeAccountDID,
      previous: accounts
    )
  }

  private func handleReauthRequestChange(_ oldRequest: AppState.ReauthenticationRequest?, _ newRequest: AppState.ReauthenticationRequest?) {
    guard composerTransfer == nil else {
      if newRequest != nil {
        error = String(
          localized: "Sign in to that account before moving this draft to it.",
          comment: "Error shown when switching accounts with an unsaved draft requires re-authentication."
        )
      }
      return
    }
    Task { @MainActor in
      logger.info("🔔 [REAUTH-ONCHANGE] pendingReauthenticationRequest onChange triggered")
      logger.debug("🔔 [REAUTH-ONCHANGE] Old request: \(oldRequest?.handle ?? "nil") (DID: \(oldRequest?.did ?? "nil"))")
      logger.debug("🔔 [REAUTH-ONCHANGE] New request: \(newRequest?.handle ?? "nil") (DID: \(newRequest?.did ?? "nil"))")

      if let request = newRequest {
        logger.info("🔔 [REAUTH-ONCHANGE] Detected new reauthentication request for \(request.handle)")
        logger.info("🔔 [REAUTH-ONCHANGE] Starting handleReauthentication in Task")
        Task {
          await handleReauthentication(request)
        }
      } else {
        logger.debug("🔔 [REAUTH-ONCHANGE] Request is nil, ignoring")
      }
    }
  }

  private func handleIsAddingAccountChange(_ oldValue: Bool, _ newValue: Bool) {
    if newValue {
      appStateManager.lifecycle.appState?.pendingReauthenticationRequest = nil
      addAccountCompletion.beginAddAccount()
    } else {
      addAccountCompletion.handleAddAccountSheetDismissed()
      finishAddAccountIfReady()
    }
  }

  private func startAddAccountCompletionReload(for did: String) {
    Task {
      await loadAccounts()
      addAccountCompletion.markAccountsReloaded(for: did)
      finishAddAccountIfReady()
    }
  }

  private func finishAddAccountIfReady() {
    guard addAccountCompletion.shouldDismiss(
      showsDismissButton: showsDismissButton,
      isAddingAccountSheetPresented: isAddingAccount,
      isTransitioning: appStateManager.isTransitioning,
      isLifecycleAuthenticated: appStateManager.lifecycle.isAuthenticated,
      lifecycleUserDID: appStateManager.lifecycle.userDID,
      authStateUserDID: appStateManager.authentication.state.userDID
    ) else { return }
    addAccountCompletion.reset()
    dismiss()
  }

  private func registerSwitcherPresentationIfNeeded() {
    guard showsDismissButton else { return }
    guard registeredSceneContext !== sceneContext else { return }
    registeredSceneContext?.unregisterAccountSwitcherPresented()
    registeredSceneContext = sceneContext
    registeredSceneContext?.registerAccountSwitcherPresented()
  }

  private func unregisterSwitcherPresentation() {
    registeredSceneContext?.unregisterAccountSwitcherPresented()
    registeredSceneContext = nil
  }

  // MARK: - Account List View

  private var accountsContentView: some View {
    Group {
      if accounts.isEmpty {
        ContentUnavailableView {
          Label("No Accounts", systemImage: "person.crop.circle.badge.exclamationmark")
        } description: {
          Text("You haven’t added any Bluesky accounts yet.")
        } actions: {
          Button {
            isAddingAccount = true
          } label: {
            Label("Add Account", systemImage: "person.crop.circle.badge.plus")
          }
          .buttonStyle(.catbird(.primary, size: .md))
          .disabled(isSwitchingAccount)
          .accessibilityIdentifier("accountSwitcher.empty.addAccount")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          Section {
            ForEach(accounts) { account in
              accountRow(for: account)
            }
            .onMove { source, destination in
              accounts.move(fromOffsets: source, toOffset: destination)
              Task {
                await saveAccountOrder()
              }
            }
          } footer: {
            Text("You can add multiple Bluesky accounts and quickly switch between them. Drag to reorder.")
          }

          Section {
            Button {
              isAddingAccount = true
            } label: {
              Label("Add Account", systemImage: "person.crop.circle.badge.plus")
            }
            .disabled(isSwitchingAccount)
            .accessibilityIdentifier("accountSwitcher.addAccount")
          }

          if let errorMessage = error {
            Section {
              VStack(alignment: .leading, spacing: 8) {
                Text("Error")
                  .appFont(AppTextRole.headline)
                  .foregroundStyle(.red)

                Text(errorMessage)
                  .appFont(AppTextRole.callout)
                  .foregroundStyle(.secondary)

                Button("Dismiss") {
                  error = nil
                }
                .buttonStyle(.catbird(.primary, size: .sm))
              }
              .padding(.vertical, 8)
            }
          }
        }
      }
    }
  }

  private func accountRow(for account: AccountViewModel) -> some View {
    Button {
      guard !account.isActive, !isSwitchingAccount else { return }
      Task {
        await switchToAccount(account)
      }
    } label: {
      accountRowContent(for: account)
    }
    .buttonStyle(.plain)
    .disabled(isSwitchingAccount)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(account.isActive ? .isSelected : [])
    .accessibilityHint(account.isActive ? Text(verbatim: "") : Text("Switches to this account", comment: "Accessibility hint on an inactive account row in the account switcher."))
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if !account.isActive {
        Button(role: .destructive) {
          showConfirmRemove = account
        } label: {
          Label("Remove", systemImage: "person.crop.circle.badge.minus")
        }
      }
    }
    .contextMenu {
      if account.isActive {
        Button(role: .destructive) {
          showConfirmSignOut = account
        } label: {
          Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
        }
      } else {
        Button {
          Task {
            await switchToAccount(account)
          }
        } label: {
          Label("Switch Account", systemImage: "arrow.left.arrow.right")
        }

        Button(role: .destructive) {
          showConfirmRemove = account
        } label: {
          Label("Remove Account", systemImage: "person.crop.circle.badge.minus")
        }
      }
    }
  }

  private func accountRowContent(for account: AccountViewModel) -> some View {
    HStack(spacing: 12) {
      // Avatar
      ProfileAvatarView(url: account.avatar, fallbackText: account.handle.prefix(1).uppercased())
        .frame(width: 36, height: 36)

      // Account info
      VStack(alignment: .leading, spacing: 2) {
        Text(account.displayName ?? "@" + account.handle)
          .appFont(AppTextRole.headline)
          .lineLimit(1)

        Text(verbatim: "@\(account.handle)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer()

      if account.isActive {
        Text("Active")
          .appFont(AppTextRole.caption)
          .padding(6)
          .background(.tint.opacity(0.1))
          .foregroundStyle(.tint)
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
  }

  // MARK: - Data Methods
    
    private func loadAccounts() async {
      // Refresh available accounts list
      await appStateManager.authentication.refreshAvailableAccounts()

      let accountInfos = appStateManager.authentication.availableAccounts

      // Show cached data immediately (no loading spinner for cached data). Always
      // rebuild: a kept list would still show a removed account or a stale Active mark.
      accounts = AccountViewModel.rows(
        from: accountInfos,
        activeDID: activeAccountDID,
        previous: accounts
      )

      // Fetch fresh profiles in the background
      guard let appState = appStateManager.lifecycle.appState,
            let client = appState.atProtoClient,
            !accountInfos.isEmpty else {
        isLoading = false
        return
      }

      let profiles = await appStateManager.authentication.refreshCachedAccountProfiles(using: client)
      if !profiles.isEmpty {
        accounts = AccountViewModel.rows(
          from: appStateManager.authentication.availableAccounts,
          activeDID: activeAccountDID,
          profiles: profiles,
          previous: accounts
        )
      }

      isLoading = false
    }

    private func saveAccountOrder() async {
      // Save the new account order via AuthManager
      let orderedDIDs = accounts.map { $0.did }
      appStateManager.authentication.updateAccountOrder(orderedDIDs)
      logger.info("Saved account order: \(orderedDIDs)")
    }

    @MainActor
    private func switchToAccount(_ account: AccountViewModel) async {
      guard !account.isActive, !isSwitchingAccount else { return }
      isSwitchingAccount = true
      isLoading = true
      error = nil
      defer {
        isSwitchingAccount = false
        isLoading = false
      }

      let outcome = await appStateManager.switchAccount(
        to: account.did, composerTransfer: composerTransfer
      )
      switch outcome {
      case .switched(let accountDID, let reopenID):
        guard accountDID == account.did,
              appStateManager.lifecycle.isAuthenticated,
              appStateManager.lifecycle.userDID == accountDID,
              composerTransfer == nil || reopenID != nil else {
          error = String(
            localized: "That account isn’t ready yet. Your draft is saved.",
            comment: "Error when account switch finishes before the target account state is ready."
          )
          return
        }
        // The captured callback belongs to this exact attempt, even if account content remounts.
        onSwitchCompleted?(outcome)
        dismiss()
      case .unchanged, .cancelled:
        return
      case .busy:
        error = String(
          localized: "Another account is still switching. Try again in a moment.",
          comment: "Error when trying to switch accounts while a switch is already in progress."
        )
      case .blockedBySettings(let message):
        // A local save refusal has already recovered the source; it needs no target reauthentication.
        error = message
      case .failed(let message):
        error = message
      case .needsReauthentication(let expiredDID):
        guard composerTransfer == nil else {
          // A draft can't wait on a browser sign-in; the person signs in from Settings first.
          appStateManager.discardExpiredAccountIfInactive(expiredDID)
          error = String(
            localized: "Sign in to that account again before moving this draft to it.",
            comment: "Error when target account session is expired during a draft transfer."
          )
          return
        }
        if appStateManager.lifecycle.appState != nil {
          // A failed switch from a working account may have removed this picker.
          // Keep the request on the manager so the current scene owns sign-in.
          appStateManager.requestReauthenticationPrompt(for: expiredDID)
        } else {
          // Saved Accounts on the sign-in screen keeps its existing browser flow.
          await requestReauthentication(forAccount: expiredDID)
        }
      }
    }

    private func requestReauthentication(forAccount did: String) async {
      isLoading = true
      error = nil
      let result = await AccountReauthentication.signIn(
        toAccount: did,
        appStateManager: appStateManager,
        webAuthenticationSession: webAuthenticationSession
      )
      await applyReauthenticationResult(result)
    }

    private func removeAccount(_ account: AccountViewModel) async {
      isLoading = true
      defer { isLoading = false }

      do {
        try await appStateManager.authentication.removeAccount(did: account.did)
        // Refresh account list
        await loadAccounts()
      } catch {
        logger.error("Failed to remove account \(account.did): \(error.localizedDescription)")
        self.error = String(
          localized: "Couldn’t remove this account. Try again.",
          comment: "Error when removing an account from the switcher fails."
        )
      }
    }

    @MainActor
    private func signOutActiveAccount() async {
      guard !isSwitchingAccount else { return }
      isSwitchingAccount = true
      isLoading = true
      error = nil
      defer {
        isSwitchingAccount = false
        isLoading = false
      }
      await appStateManager.logout(isManual: true)
      await loadAccounts()
      if showsDismissButton {
        dismiss()
      }
    }

  private func finishReauthenticationIfReady() {
    guard composerTransfer == nil,
          let targetDID = reauthenticatedTargetDID,
          !appStateManager.isTransitioning,
          appStateManager.lifecycle.isAuthenticated,
          appStateManager.lifecycle.userDID == targetDID,
          appStateManager.authentication.state.userDID == targetDID else { return }
    reauthenticatedTargetDID = nil
    dismiss()
  }

  private func handleReauthentication(_ request: AppState.ReauthenticationRequest) async {
    // Clear the pending request to prevent repeated attempts
    appStateManager.lifecycle.appState?.pendingReauthenticationRequest = nil
    isLoading = true
    error = nil
    let result = await AccountReauthentication.complete(
      request,
      appStateManager: appStateManager,
      webAuthenticationSession: webAuthenticationSession
    )
    await applyReauthenticationResult(result)
  }

  private func applyReauthenticationResult(_ result: AccountReauthentication.Result) async {
    defer { isLoading = false }
    switch result {
    case .signedIn(let did):
      authenticationCancelled = false
      error = nil
      await loadAccounts()
      // The auth observer owns readiness; dismiss once the lifecycle shows this account.
      reauthenticatedTargetDID = did
      finishReauthenticationIfReady()
    case .signedInToDifferentAccount:
      error = String(
        localized: "Sign-in finished for a different account. Try again.",
        comment: "Error when re-authentication completes for a different account than expected."
      )
    case .cancelled:
      authenticationCancelled = true
    case .failed(let message):
      error = message
    }
  }
}

// MARK: - Platform Modifiers

private struct ToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.large)
    #else
    content
    #endif
  }
}

struct ProfileAvatarView: View {
  let url: URL?
  let fallbackText: String
  var size: CGFloat = 40
  @Environment(\.catbirdTheme) private var theme
  
  var body: some View {
    ZStack {
      Circle()
        .fill(theme.accentChrome.opacity(0.2))
        .frame(width: size, height: size)
      
      if let url = url {
        LazyImage(url: url) { state in
          if let image = state.image {
            image
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: size, height: size)
              .clipShape(Circle())
          } else {
            Text(fallbackText)
              .appFont(size: size * 0.5)
              .foregroundStyle(theme.accentText)
          }
        }
      } else {
        Text(fallbackText)
          .appFont(size: size * 0.5)
          .foregroundStyle(theme.accentText)
      }
    }
  }
}

#Preview("AccountSwitcherView") {
  NavigationStack {
    AccountSwitcherView()
  }
  .environment(AppStateManager.shared)
  .previewWithAuthenticatedState()
}
