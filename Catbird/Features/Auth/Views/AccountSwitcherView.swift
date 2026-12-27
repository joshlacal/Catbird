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

// MARK: - Add Account Completion Policy

/// Pure gating rules deciding when `AccountSwitcherView` should auto-dismiss after
/// completing an Add Account sign-in flow.
enum AccountSwitcherAddAccountCompletionPolicy {
  nonisolated static func shouldDismiss(
    showsDismissButton: Bool,
    pendingAddedAccountDID: String?,
    reloadedAddedAccountDID: String?,
    isAddingAccount: Bool,
    isTransitioning: Bool,
    lifecycleIsAuthenticated: Bool,
    lifecycleUserDID: String?,
    authStateUserDID: String?
  ) -> Bool {
    guard showsDismissButton,
          let targetDID = pendingAddedAccountDID,
          !targetDID.isEmpty,
          reloadedAddedAccountDID == targetDID,
          !isAddingAccount,
          !isTransitioning,
          lifecycleIsAuthenticated,
          lifecycleUserDID == targetDID,
          authStateUserDID == targetDID else {
      return false
    }
    return true
  }
}

struct AccountSwitcherView: View {
  // MARK: - Environment
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Environment(\.catbirdTheme) private var theme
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
  @State private var signOutPreflight = SignOutPreflightCoordinator()

  @State private var authenticationCancelled = false
  @State private var reauthenticatedTargetDID: String?
  @State private var pendingAddedAccountDID: String?
  @State private var reloadedAddedAccountDID: String?
  @State private var presentationID = UUID()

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
    let approvingMemberDID: String?
    let approvingMemberHandle: String?

    var isGroupSession: Bool {
      approvingMemberDID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    var groupAttributionText: String? {
      guard isGroupSession else { return nil }
      return GroupSessionPresentation.actingAsLabel(
        groupHandle: handle,
        groupDisplayName: displayName,
        memberHandle: approvingMemberHandle,
        memberDID: approvingMemberDID
      )
    }
    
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
      let normalizedIncomingMemberDID = accountInfo.approvingMemberDID
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .flatMap { $0.isEmpty ? nil : $0 }
      let resolvedMemberDID = normalizedIncomingMemberDID ?? previous?.approvingMemberDID
      self.approvingMemberDID = resolvedMemberDID
      let inheritedMemberHandle: String? =
        if let resolvedMemberDID, previous?.approvingMemberDID == resolvedMemberDID {
          previous?.approvingMemberHandle
        } else {
          nil
        }
      self.approvingMemberHandle =
        GroupSessionPresentation.sanitizedHandle(accountInfo.approvingMemberHandle)
        ?? inheritedMemberHandle
      // A fresh profile is authoritative, so a removed name or avatar stays removed.
      if let profile {
        self.handle = profile.handle.description
        self.displayName = Self.normalizedDisplayName(profile.displayName)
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
        ?? Self.normalizedDisplayName(accountInfo.cachedDisplayName)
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

    private static func normalizedDisplayName(_ rawValue: String?) -> String? {
      guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty else {
        return nil
      }
      return trimmed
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
            onAuthenticationSucceeded: { newDID in
              pendingAddedAccountDID = newDID
            }
          )
          .environment(appStateManager)
        }
        .signOutPreflight(
          coordinator: signOutPreflight,
          appState: appStateManager.lifecycle.appState
        ) {
          Task { @MainActor in
            await loadAccounts()
            if showsDismissButton {
              dismiss()
            }
          }
        }
        .onChange(of: appStateManager.authentication.state, handleAuthStateChange)
        .onChange(of: appStateManager.lifecycle.appState?.pendingReauthenticationRequest, handleReauthRequestChange)
        .onChange(of: isAddingAccount, handleIsAddingAccountChange)
        .onChange(of: appStateManager.lifecycle) { _, _ in
          finishReauthenticationIfReady()
          finishAddAccountIfReady()
        }
        .onChange(of: appStateManager.lifecycle.userDID) { _, _ in
          rebuildRowsFromSavedAccounts()
          finishAddAccountIfReady()
        }
        .onChange(of: appStateManager.isTransitioning) { _, _ in
          finishReauthenticationIfReady()
          finishAddAccountIfReady()
        }
        .onAppear {
          if showsDismissButton {
            sceneContext?.registerPresentedAccountSwitcher(presentationID)
          }
        }
        .onDisappear {
          if showsDismissButton {
            sceneContext?.unregisterPresentedAccountSwitcher(presentationID)
          }
        }
        .task { await loadAccounts() }
    }
    .modifier(AccountSwitcherSheetFrame(isSheet: showsDismissButton, layer: .sheet))
    .interactiveDismissDisabled(isInteractionLocked)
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

  private var isInteractionLocked: Bool {
    isSwitchingAccount || signOutPreflight.isBusy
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
        .disabled(isInteractionLocked)
      }
    }

    ToolbarItem(placement: .primaryAction) {
      EditButton()
        .disabled(isInteractionLocked)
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
          .disabled(isInteractionLocked)
      }
    }
    #endif
  }

  // MARK: - onChange Handlers

  private func handleAuthStateChange(_ oldValue: AuthState, _ newValue: AuthState) {
    if case .authenticated(let authenticatedDID) = newValue {
      if isAddingAccount {
        pendingAddedAccountDID = authenticatedDID
      }
      Task { @MainActor in
        await loadAccounts()
        if pendingAddedAccountDID == authenticatedDID {
          reloadedAddedAccountDID = authenticatedDID
          finishAddAccountIfReady()
        }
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
      pendingAddedAccountDID = nil
      reloadedAddedAccountDID = nil
      appStateManager.lifecycle.appState?.pendingReauthenticationRequest = nil
    } else {
      finishAddAccountIfReady()
    }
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
          .disabled(isInteractionLocked)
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
            .disabled(isInteractionLocked)
            .accessibilityIdentifier("accountSwitcher.addAccount")

            if appStateManager.lifecycle.appState != nil {
              Button(role: .destructive) {
                signOutActiveAccount()
              } label: {
                Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                  .foregroundStyle(theme.semantic(.danger))
              }
              .disabled(isInteractionLocked)
              .accessibilityIdentifier("accountSwitcher.signOut")
            }

            if signOutPreflight.isPreparing { ProgressView("Checking your devices…") }
            if signOutPreflight.isApproving { ProgressView("Approving…") }
            if signOutPreflight.isSigningOut { ProgressView("Signing out…") }
            if signOutPreflight.isRemovingInactiveAccount { ProgressView("Removing account…") }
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
      guard !account.isActive, !isInteractionLocked else { return }
      Task {
        await switchToAccount(account)
      }
    } label: {
      accountRowContent(for: account)
    }
    .buttonStyle(.plain)
    .disabled(isInteractionLocked)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(account.isActive ? .isSelected : [])
    .accessibilityHint(account.isActive ? Text(verbatim: "") : Text("Switches to this account", comment: "Accessibility hint on an inactive account row in the account switcher."))
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if !account.isActive {
        Button(role: .destructive) {
          beginRemoveInactiveAccount(account)
        } label: {
          Label("Remove", systemImage: "person.crop.circle.badge.minus")
        }
        .disabled(isInteractionLocked)
      }
    }
    .contextMenu {
      if account.isActive {
        Button(role: .destructive) {
          signOutActiveAccount()
        } label: {
          Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
        }
        .disabled(isInteractionLocked)
      } else {
        Button {
          Task {
            await switchToAccount(account)
          }
        } label: {
          Label("Switch Account", systemImage: "arrow.left.arrow.right")
        }
        .disabled(isInteractionLocked)

        Button(role: .destructive) {
          beginRemoveInactiveAccount(account)
        } label: {
          Label("Remove Account", systemImage: "person.crop.circle.badge.minus")
        }
        .disabled(isInteractionLocked)
      }
    }
  }

  private func accountRowContent(for account: AccountViewModel) -> some View {
    HStack(spacing: 12) {
      // Avatar
      ProfileAvatarView(
        url: account.avatar,
        fallbackText: account.displayName ?? account.handle,
        size: AvatarSize.md,
        did: account.did
      )
      .frame(width: 36, height: 36)

      // Account info
      accountIdentityColumn(for: account)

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

  private var groupBadge: some View {
    CatbirdBadge(
      Text("Group", comment: "Badge indicating an Atmosphere Group OAuth session in the account switcher."),
      tone: .neutral
    )
  }

  private func accountIdentityColumn(for account: AccountViewModel) -> some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      if let displayName = account.displayName, !displayName.isEmpty {
        HStack(spacing: Space.xs) {
          Text(displayName)
            .appFont(AppTextRole.headline)
            .lineLimit(1)
          if account.isGroupSession {
            groupBadge
          }
        }

        Text(verbatim: "@\(account.handle)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      } else {
        HStack(spacing: Space.xs) {
          Text(verbatim: "@\(account.handle)")
            .appFont(AppTextRole.headline)
            .lineLimit(1)
          if account.isGroupSession {
            groupBadge
          }
        }
      }

      if let attribution = account.groupAttributionText {
        Text(attribution)
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .accessibilityIdentifier("accountSwitcher.groupAttribution.\(account.did)")
      }
    }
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
      guard !account.isActive, !isInteractionLocked else { return }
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

    @MainActor
    private func beginRemoveInactiveAccount(_ account: AccountViewModel) {
      guard !account.isActive, !isInteractionLocked else { return }
      error = nil
      signOutPreflight.beginInactiveAccountRemoval(
        did: account.did,
        handle: account.handle
      ) {
        Task { @MainActor in
          await loadAccounts()
        }
      }
    }

    @MainActor
    private func signOutActiveAccount() {
      guard !isInteractionLocked,
            let appState = appStateManager.lifecycle.appState else { return }
      error = nil
      signOutPreflight.beginSignOut(using: appState)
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

  private func finishAddAccountIfReady() {
    guard AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: showsDismissButton,
      pendingAddedAccountDID: pendingAddedAccountDID,
      reloadedAddedAccountDID: reloadedAddedAccountDID,
      isAddingAccount: isAddingAccount,
      isTransitioning: appStateManager.isTransitioning,
      lifecycleIsAuthenticated: appStateManager.lifecycle.isAuthenticated,
      lifecycleUserDID: appStateManager.lifecycle.userDID,
      authStateUserDID: appStateManager.authentication.state.userDID
    ) else { return }
    pendingAddedAccountDID = nil
    reloadedAddedAccountDID = nil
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
  var size: CGFloat = AvatarSize.md
  var did: String? = nil
  var labels: [ComAtprotoLabelDefs.Label]? = nil

  var body: some View {
    CatbirdAvatar(
      url: url,
      displayName: fallbackText.isEmpty ? nil : fallbackText,
      handle: nil,
      size: size,
      shape: .circle,
      did: did,
      labels: labels
    )
  }
}

#if DEBUG
#Preview("AccountSwitcherView") {
  NavigationStack {
    AccountSwitcherView()
  }
  .environment(AppStateManager.shared)
  .previewWithAuthenticatedState()
}
#endif
