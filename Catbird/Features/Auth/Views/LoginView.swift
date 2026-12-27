import AuthenticationServices
import OSLog
import Petrel
import SwiftUI

/// Source-account recovery must not finish a different account's sign-in.
enum LoginAuthenticationCompletionPolicy {
    nonisolated static func accepts(_ state: AuthState, reauthenticationDID: String?) -> Bool {
        guard case .authenticated(let did) = state else { return false }
        return reauthenticationDID == nil || did == reauthenticationDID
    }
}

struct LoginView: View {
    // MARK: - Properties
    /// Indicates if this LoginView is being used to add a new account (vs initial login or re-authentication)
    let isAddingNewAccount: Bool
    /// Shows a Cancel button when presented as a sheet, so there's an explicit way out.
    let isPresentedModally: Bool
    /// Invoked when modal add-account sign-in succeeds with the newly authenticated DID.
    let onAuthenticationSucceeded: (@MainActor (String) -> Void)?
    
    // MARK: - Environment
    @Environment(AppStateManager.self) private var appStateManager
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
    @Environment(\.scenePhase) private var scenePhase

    private var reduceMotion: Bool {
        accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
    }
    @Environment(\.skyAnimationPaused) private var skyAnimationPaused
    @Environment(\.dismiss) private var dismiss
    @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Shared static fallback so text field shake animations do not allocate a new
    /// AppSettings model and observers on every keystroke when signed out.
    @MainActor static let signedOutFallback = AppSettings()
    // MARK: - Initialization
    init(
        isAddingNewAccount: Bool = false, initialAuthMode: AuthMode = .selection, isPresentedModally: Bool = false,
        arrivesFromLoadingScreen: Bool = false,
        onAuthenticationSucceeded: (@MainActor (String) -> Void)? = nil
    ) {
        self.isAddingNewAccount = isAddingNewAccount
        self.isPresentedModally = isPresentedModally
        self.onAuthenticationSucceeded = onAuthenticationSucceeded
        self._authMode = State(initialValue: initialAuthMode)
        self._arrivesFromLoadingScreen = State(initialValue: arrivesFromLoadingScreen)
        self._launchHandoffProgress = State(initialValue: arrivesFromLoadingScreen ? 0 : 1)
    }

    // MARK: - Hand-off from the loading screen
    /// Whether this screen replaced the loading screen. Fixed when the screen is created.
    @State private var arrivesFromLoadingScreen: Bool
    /// 0 while the screen still looks like the loading screen (bird centred, no sky), 1 once settled.
    @State private var launchHandoffProgress: CGFloat
    @State private var signInBirdIsLive = false
    @State private var loginBirdEmote: BirdEmoteTrigger?
    @State private var hasGreetedStarterPack = false
    
    // MARK: - State
    @State private var handle = ""
    /// The address typed for "Another Account Host" on the create-account step.
    @State private var pdsURL = ""
    /// Where a new account will be created. Bluesky is preselected.
    @State private var providerChoice: AccountProviderChoice = .featured(.bluesky)
    @State private var isLoggingIn = false
    @State private var error: String?
    @State private var validationError: String?
    @State private var showInvalidAnimation = false
    @State private var authenticationCancelled = false
    @State private var showAdvancedOptions = false
    @State private var showLoginProviderPicker = false
    @State private var authMode: AuthMode = .selection
    @State private var loginProgress: LoginProgress = .idle
    @State private var showDebugInfo = false
    @State private var biometricAuthAvailable = false
    @State private var showSavedAccounts = false
  @State private var showQRDeviceLogin = false
    @State private var hasEnteredSignedOutAccountSwitcher = false
    @State private var expiredSessionHandle: String?
    @State private var authModeAwaitingAgreement: AuthMode?
  @State var supportSheetRequest: SupportSheetRequest?
    // Advisory-only custom-domain handle probing; never gates or alters sign-in.
    @State private var domainResolution: HandleResolutionState = .idle
    @State private var showResolvedServerDetails = false
    @State private var domainProber = LiveHandleDomainProber()
    @AppStorage(CommunityStandards.acceptedAgreementVersionKey) private var acceptedAgreementVersion = 0
    
    // Advanced AppView configuration
    @State private var customAppViewDID = "did:web:api.bsky.app#bsky_appview"
    @State private var customChatDID = "did:web:api.bsky.chat#bsky_chat"
    @State private var showAppViewAdvancedOptions = false
    
    // Task cancellation support
    @State private var authenticationTask: Task<Void, Never>?
    // Track if we've already started re-authentication to prevent multiple OAuth prompts
    @State private var hasStartedReAuthentication = false
    // Capture the intended account independently of mutable global expiry state.
    @State private var reauthenticationTargetDID: String?
    
    enum LoginProgress {
        case idle
        case startingAuth
        case authenticating
        case processingCallback
        case completing
    }
    
    enum AuthMode {
        case selection
        case login
        case signup
        case advanced
        case expiredSession
    }
    
    enum Field: Hashable {
        case username
        case pdsurl
        case appviewdid
        case chatdid
    }
    @FocusState private var focusedField: Field?

    // Logger
    private let logger = Logger(subsystem: "blue.catbird", category: "Auth")
    
    private var shouldPresentEmbeddedAccountSwitcher: Bool {
        guard !isAddingNewAccount,
              !isPresentedModally,
              StarterPackOnboardingManager.shared.pendingContext == nil,
              authMode == .selection,
              !isLoggingIn else {
            return false
        }
        // Keep the signed-out account switcher mounted once entered while accounts exist
        // so in-flight switches or re-authentication owned by the switcher aren't torn down.
        if hasEnteredSignedOutAccountSwitcher {
            return appStateManager.authentication.hasRegisteredAccounts
        }
        return appStateManager.authentication.hasRegisteredAccounts
            && appStateManager.authentication.expiredAccountInfo == nil
            && appStateManager.authentication.pendingAuthAlert == nil
    }

    var body: some View {
        Group {
            if shouldPresentEmbeddedAccountSwitcher {
                AccountSwitcherView(showsDismissButton: false)
                    .environment(appStateManager)
                    .onAppear {
                        hasEnteredSignedOutAccountSwitcher = true
                    }
                    .onChange(of: appStateManager.authentication.hasRegisteredAccounts) { _, hasAccounts in
                        if !hasAccounts {
                            hasEnteredSignedOutAccountSwitcher = false
                        }
                    }
            } else {
                loginFlowBody
            }
        }
    }

    private var loginFlowBody: some View {
        GeometryReader { geometry in
            ZStack {
                SkyView(animated: !reduceMotion && scenePhase == .active && !isLoggingIn && !showSavedAccounts && !skyAnimationPaused && (isPresentedModally || StarterPackOnboardingManager.shared.activeFlowID == nil))
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
                legalFooterScrim
                if arrivesFromLoadingScreen {
                    LaunchHandoffBackdrop(progress: launchHandoffProgress)
                }

        // Main content scroll view
        ScrollView {
          VStack(spacing: adaptiveSpacing(geometry)) {
            if authMode == .selection {
              Spacer(minLength: 0)
                .frame(maxHeight: welcomeHeadroom(geometry))
            }
            // Logo/Header Area
            ZStack(alignment: .topLeading) {
              // Center logo and text
              VStack(spacing: adaptiveSpacing(geometry, factor: 0.4)) {
                // The perch stays at rest as the bird reacts to touch.
                BirdSpinner(
                  size: birdSize(geometry),
                  role: .companion,
                  perchWidth: geometry.size.width,
                  mood: loginBirdMood,
                  emote: loginBirdEmote,
                  attention: loginBirdAttention,
                  greetsOnAppear: !arrivesFromLoadingScreen,
                  // The launch art already shows him perched. Otherwise he flies in.
                  arrival: arrivesFromLoadingScreen ? .perched : .fliesIn,
                  onAwake: {
                    signInBirdIsLive = true
                    finishLaunchHandoffIfReady()
                    greetStarterPackIfReady()
                  }
                )
                .accessibilityHidden(true)
                .launchHandoffBird(
                  active: arrivesFromLoadingScreen,
                  progress: launchHandoffProgress,
                  screenMidY: screenMidY(geometry)
                )
                            
                            VStack(spacing: 3) {
                                Text(verbatim: "Catbird")
                                    .font(catbirdTitleFont(geometry: geometry))
                                    .foregroundStyle(.primary)
                                
                  Text(
                    "\(Text("for Bluesky", comment: "Subtitle below the Catbird brand title on the sign-in screen."))*"
                  )
                                    .font(catbirdSubtitleFont(geometry: geometry))
                  // Anything softer turns muddy over the sky.
                  .foregroundStyle(.primary)
                            }
                            .opacity(launchHandoffProgress)
                        }
                        .frame(maxWidth: .infinity) // Center the VStack
                    }
            // With little height the bird moves up beside the back button.
            .padding(.top, hasLittleHeight(geometry) ? -Space.xl : adaptiveSpacing(geometry, factor: 0.2))
                    .padding(.bottom, adaptiveSpacing(geometry, factor: 0.3))
                    
                    // Authentication Options
                    VStack(spacing: adaptiveSpacing(geometry, factor: 0.7)) {
                        if let pendingContext = StarterPackOnboardingManager.shared.pendingContext {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(Color.accentColor)
                                Group {
                                    if let packName = pendingContext.name, !packName.isEmpty {
                                        Text("Joining \(packName)", comment: "Banner on sign-in screen when joining via a named starter pack. Placeholder is the starter pack name.")
                                    } else {
                                        Text("Joining Starter Pack", comment: "Banner on sign-in screen when joining via an unnamed starter pack.")
                                    }
                                }
                                    .appFont(AppTextRole.subheadline)
                                    .fontWeight(.medium)
                                    .foregroundStyle(.primary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                .catbirdGlass(.clear)
                            .padding(.bottom, Space.xs)
                        }

                        // Selection Mode - Vertically stacked buttons
                        if authMode == .selection {
                            authSelectionButtons
                                .frame(maxWidth: min(geometry.size.width * 0.9, 400))
                        }

                        // Expired Session Mode - Explicit status with cancel and switch escapes
                        if authMode == .expiredSession {
                            expiredSessionSection(geometry: geometry)
                        }
                        
                        // Username field or provider picker (for login mode)
                        if authMode == .login {
                            if showLoginProviderPicker {
                                loginProviderSection(geometry: geometry)

                                if providerChoice == .custom {
                                    advancedPDSField(geometry: geometry, onSubmit: handleProviderLogin)
                                }
                            } else {
                                Text("Sign in to your account")
                                    .appFont(AppTextRole.headline)
                                    .frame(maxWidth: min(geometry.size.width * 0.9, 400), alignment: .leading)
                                    .padding(.bottom, Space.xs)
                                
                                validatingTextFieldWithBackground(geometry: geometry)

                                loginIdentifierGuidance(geometry: geometry)

                                handleDomainStatus(geometry: geometry)
                            }

                            loginProviderToggleButton(geometry: geometry)
                            
                            #if DEBUG
                            // Advanced AppView options toggle for login (developer builds only)
                            Button {
                                Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
                                    showAppViewAdvancedOptions.toggle()
                                }
                            } label: {
                                HStack {
                                    Image(systemName: showAppViewAdvancedOptions ? "chevron.down" : "chevron.forward")
                                        .imageScale(.small)
                                    Text(verbatim: "Advanced Service Configuration")
                                        .appFont(AppTextRole.footnote)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .modifier(SkyLinkStyle())
                            .disabled(isLoggingIn)
                            .padding(.top, 8)
                            
                            // Advanced AppView fields
                            if showAppViewAdvancedOptions {
                                appViewAdvancedFields(geometry: geometry)
                            }
                            #endif
                        }
                        
                        // Provider choices (create-account step)
                        if authMode == .signup || authMode == .advanced {
                            signupProviderSection(geometry: geometry)
                        }

                        // Account host address field (when "Another Account Host" is chosen)
                        if authMode == .advanced {
                            advancedPDSField(geometry: geometry, onSubmit: handleAdvancedSignup)
                        }

                        // Action button
                        if authMode != .selection && authMode != .expiredSession {
                            actionButtonView(geometry: geometry)
                        }
                    }
            // The next step's fields come in below the name, not across it.
            .geometryGroup()
                    .padding(.horizontal)
                    .opacity(launchHandoffProgress)
                    
                    // Error Display (expiredSession renders errors inline inside its own card)
                    if let errorMessage = error, authMode != .expiredSession {
                        VStack(spacing: adaptiveSpacing(geometry, factor: 0.3)) {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .symbolEffect(.pulse, isActive: !reduceMotion)
                                Text(appStateManager.authentication.expiredAccountInfo != nil ? "Session Expired" : "Couldn’t Sign In")
                                    .appFont(AppTextRole.headline)
                                Spacer()
                                CatbirdIconButton(
                                    systemImage: "xmark",
                                    label: Text("Dismiss Error"),
                                    kind: .muted,
                                    size: .sm
                                ) {
                                    error = nil
                                    // Clear expired account info when dismissing error
                                    appStateManager.authentication.clearExpiredAccountInfo()
                                }
                            }

                            Group {
                                if let expiredAccount = appStateManager.authentication.expiredAccountInfo {
                                    if let loginHandle = expiredAccount.loginHandle, !loginHandle.isEmpty {
                                        Text("Your session for \(loginHandle) has expired.", comment: "Message shown when a saved account's session expired. Placeholder is the account handle.")
                                    } else {
                                        Text("Your session for this account has expired.", comment: "Message shown when a saved account's session expired and no handle is available.")
                                    }
                                } else {
                                    Text(errorMessage)
                                }
                            }
                                .appFont(AppTextRole.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)

                signInErrorActions(
                  errorMessage: errorMessage,
                  hasExpiredAccount: appStateManager.authentication.expiredAccountInfo != nil
                ) {
                                if let expiredAccount = appStateManager.authentication.expiredAccountInfo {
                                    Task {
                                        await startReAuthenticationForExpiredAccount(expiredAccount)
                                    }
                                } else {
                                    error = nil
                                    appStateManager.authentication.resetError()
                                }
                            }
                        }
                        .padding()
                        .frame(maxWidth: min(geometry.size.width * 0.9, 400))
                        .catbirdCard(.panel)
                        .padding(.horizontal)
                    }
                    
                    // Auth cancelled toast with option to go back
                    if authenticationCancelled {
                        VStack(spacing: 8) {
                            HStack {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                                Text("Sign-in canceled")
                                    .appFont(AppTextRole.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            
                            Button(action: returnToSignInOptions) {
                                Text("Back to Sign-In Options")
                            }
                            .modifier(SecondaryAuthButtonModifier(size: .md))
                            .disabled(isLoggingIn)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color.systemBackground.opacity(0.9))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.1), radius: 1, x: 0, y: 1)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onAppear {
                            // Reset the cancelled state after 6 seconds
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                                Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
                                    self.authenticationCancelled = false
                                }
                            }
                        }
                    }
                    
                    Spacer(minLength: adaptiveSize(geometry, base: 40, min: 20))
                    legalFooter
                        .opacity(launchHandoffProgress)
                    
                }
                .frame(minHeight: geometry.size.height)
                .padding(.horizontal)
          // The keyboard changes the height at once, so the page would jump.
          .catbirdAnimation(Motion.enter, reducedFallback: nil, value: hasLittleHeight(geometry))
            }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .toolbar { loginToolbar }
        .modifier(LoginNavigationContainer())
        .modifier(LoginSheetFrame(isPresentedModally: isPresentedModally))
        .sheet(isPresented: $showSavedAccounts) {
            AccountSwitcherView()
                .environment(appStateManager)
        }
    .sheet(isPresented: $showQRDeviceLogin) {
      QRDeviceLoginSheet(
        onContinueWithStandardSignIn: { did in
          handle = did
          showLoginProviderPicker = false
          enterAuthModeAfterAgreement(.login)
        }
      )
    }
    .sheet(item: $supportSheetRequest) { supportReportSheet(for: $0) }
        .sheet(isPresented: isShowingAgreement) {
            CommunityStandardsAgreementView(
                onAgree: {
                    CommunityStandards.recordAcceptanceBeforeSignIn()
                    let mode = authModeAwaitingAgreement
                    authModeAwaitingAgreement = nil
                    if let mode {
                        enterAuthMode(mode)
                    }
                },
                onCancel: { authModeAwaitingAgreement = nil }
            )
        }
        .onChange(of: handle) { _, _ in
            if validationError != nil {
                validationError = nil
            }
        }
        .onChange(of: pdsURL) { _, _ in
            if validationError != nil {
                validationError = nil
            }
        }
        .onChange(of: appStateManager.authentication.state) { _, newValue in
            // Update local error state based on auth manager errors
            if case .error(let message) = newValue {
                error = message
                isLoggingIn = false
                loginProgress = .idle
                // Cancel authentication task on error
                authenticationTask?.cancel()
                authenticationTask = nil
            } else if case .authenticated(let authenticatedDID) = newValue {
                guard LoginAuthenticationCompletionPolicy.accepts(
                    newValue, reauthenticationDID: reauthenticationTargetDID
                ) else { return }
                // Centralized auth state observation in AppStateManager handles transitionToAuthenticated and error recovery.
                isLoggingIn = false
                loginProgress = .idle
                // Clear any cancelled state from previous attempts - we succeeded
                authenticationCancelled = false
                error = nil
                // Cancel authentication task on success
                authenticationTask?.cancel()
                authenticationTask = nil
                if isAddingNewAccount && isPresentedModally {
                    onAuthenticationSucceeded?(authenticatedDID)
                    dismiss()
                }
            } else if case .authenticating(let progress) = newValue {
                // Update local progress based on detailed auth progress
                isLoggingIn = true

                // Map detailed progress to our local progress enum if needed
                switch progress {
                case .initializingClient, .resolvingHandle, .fetchingMetadata, .generatingAuthURL:
                    loginProgress = .startingAuth
                case .openingBrowser:
                    loginProgress = .authenticating
                case .waitingForCallback:
                    loginProgress = .authenticating
                case .exchangingTokens, .creatingSession:
                    loginProgress = .processingCallback
                case .finalizing:
                    loginProgress = .completing
                case .retrying:
                    // Keep current progress state during retries
                    break
                }
            }
        }
        .onDisappear {
            // Clean up authentication task when view disappears, but only if not actively authenticating
            // to avoid cancelling the task when ASWebAuthenticationSession opens a browser
            if !isLoggingIn {
                authenticationTask?.cancel()
                authenticationTask = nil
            }
            // Reset the re-authentication flag so it can trigger again if the user returns to this view
            hasStartedReAuthentication = false
        }
        // This screen stutters for its first half second while the sky, the glass
        // and the 3D bird set up. The bird rises once he is live and the scene is
        // active, so the rise is not eaten by that work.
        .onAppear {
            finishLaunchHandoffIfReady()
            greetStarterPackIfReady()
        }
        .onChange(of: scenePhase) { _, _ in finishLaunchHandoffIfReady() }
        .onChange(of: launchHandoffProgress) { _, _ in greetStarterPackIfReady() }
        .onChange(of: StarterPackOnboardingManager.shared.pendingContext != nil) { _, hasContext in
            if hasContext {
                greetStarterPackIfReady()
            } else {
                hasGreetedStarterPack = false
            }
        }
        .task {
            // If the 3D bird never loads, do not hold the sign-in screen back.
            try? await Task.sleep(for: .seconds(Self.launchHandoffTimeout))
            signInBirdIsLive = true
            finishLaunchHandoffIfReady()
        }
        .modifier(DebugInfoTapGesture(showDebugInfo: $showDebugInfo))
        .task {
            // Entry points that open straight into sign-in or sign-up still ask for the
            // Community Standards agreement first, or carry forward the device's acceptance.
            if authMode != .selection {
                if acceptedAgreementVersion < CommunityStandards.agreementVersion {
                    authModeAwaitingAgreement = authMode
                    authMode = .selection
                } else {
                    CommunityStandards.recordAcceptanceBeforeSignIn()
                }
            }

            // Check biometric authentication availability
            biometricAuthAvailable = (appStateManager.authentication.biometricType != .none)

            // Load saved accounts so the Saved Accounts button reflects what the switcher can show.
            if !isAddingNewAccount {
                await appStateManager.authentication.refreshAvailableAccounts()
            }

            // If there's an expired account, switch out of `.selection` into an explicit
            // expired-session view (or manual `.login` if no handle was cached).
            if let expiredAccount = appStateManager.authentication.expiredAccountInfo {
                await handleExpiredAccountIfNeeded(expiredAccount)
            }
        }
        .onChange(of: appStateManager.authentication.expiredAccountInfo?.did) { oldValue, newValue in
            // React to expiredAccountInfo changes - trigger re-authentication when it's newly set
            // This handles the case where the user is logged out due to session expiry while using the app
            guard newValue != nil,
                  oldValue == nil, // Only trigger when newly set (nil -> value)
                  let expiredAccount = appStateManager.authentication.expiredAccountInfo else {
                return
            }

            Task {
                await handleExpiredAccountIfNeeded(expiredAccount)
            }
        }
    }

    @MainActor
    private func handleExpiredAccountIfNeeded(_ expiredAccount: AuthenticationManager.AccountInfo) async {
        guard !hasStartedReAuthentication,
              !isLoggingIn,
              !isAddingNewAccount,
              !appStateManager.authentication.state.isAuthenticating else {
            return
        }

        if let loginHandle = expiredAccount.loginHandle, !loginHandle.isEmpty {
            logger.info("Expired account detected, switching to expired-session recovery for @\(loginHandle)")
            handle = loginHandle
            expiredSessionHandle = loginHandle
            authMode = .expiredSession
            hasStartedReAuthentication = true
            await startReAuthenticationForExpiredAccount(expiredAccount)
        } else {
            logger.warning("Expired account has no saved handle; entering manual login and focusing handle field")
            expiredSessionHandle = nil
            authMode = .login
            error = String(
                localized: "Your session expired. Enter your handle to sign in again.",
                comment: "Message shown on sign-in screen when an expired account has no saved handle."
            )
            focusedField = .username
        }
    }

    private func expiredSessionSection(geometry: GeometryProxy) -> some View {
        let displayHandle = expiredSessionHandle
            ?? appStateManager.authentication.expiredAccountInfo?.loginHandle
            ?? (handle.isEmpty ? nil : handle)

        return VStack(alignment: .leading, spacing: Space.md) {
            HStack(spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .catbirdSymbol(.inline)
                    .foregroundStyle(catbirdTheme.semantic(.warning))
                Text(
                    displayHandle.map {
                        String(
                            localized: "Session Expired for @\($0)",
                            comment: "Heading shown when a saved account's session expired. Placeholder is the account handle."
                        )
                    } ?? String(
                        localized: "Session Expired",
                        comment: "Heading shown when a saved account's session expired and no handle is known."
                    )
                )
                .appFont(AppTextRole.headline)
                .foregroundStyle(catbirdTheme.text(.primary))
            }

            if isLoggingIn {
                HStack(spacing: Space.sm) {
                    ProgressView()
                        .controlSize(.small)

                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(authModeActionText())
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(catbirdTheme.text(.primary))

                        let progressText = loginProgressDescription()
                        if !progressText.isEmpty {
                            Text(progressText)
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(catbirdTheme.text(.secondary))
                        }
                    }

                    Spacer()

                    Button {
                        cancelExpiredSessionReauthentication()
                    } label: {
                        Text("Cancel")
                    }
                    .buttonStyle(.catbird(.muted, size: .sm))
                    .accessibilityIdentifier("login.expired.cancel")
                }
            } else {
                Text(
                    error ?? String(
                        localized: "Sign in again to continue using this account, or switch to another saved account.",
                        comment: "Subtitle on the expired session recovery card."
                    )
                )
                .appFont(AppTextRole.callout)
                .foregroundStyle(error != nil ? catbirdTheme.semantic(.danger) : catbirdTheme.text(.secondary))
                .fixedSize(horizontal: false, vertical: true)

                Button {
                    retryExpiredSessionSignIn()
                } label: {
                    Text("Sign In Again")
                }
                .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
                .accessibilityIdentifier("login.expired.signInAgain")
            }

      // One below the other: side by side, "Use Another Account" is cut off.
      VStack(spacing: Space.sm) {
                if !isAddingNewAccount && appStateManager.authentication.hasRegisteredAccounts {
                    Button {
                        if isLoggingIn {
                            cancelExpiredSessionReauthentication()
                        }
                        showSavedAccounts = true
                    } label: {
                        Text("Switch Account")
                    }
                    .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
                    .accessibilityIdentifier("login.expired.switchAccount")
                }

                Button {
                    exitExpiredSessionToSelection()
                } label: {
                    Text("Use Another Account")
                }
                .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
                .accessibilityIdentifier("login.expired.useAnother")
            }

      expiredSessionReportProblemButton(errorContext: error)
        }
        .padding(Space.lg)
        .frame(maxWidth: min(geometry.size.width * 0.9, 400), alignment: .leading)
        .catbirdCard(.panel, radius: .lg)
    }

    private func cancelExpiredSessionReauthentication() {
        cancelAuthenticationTaskAndPendingAttempt()
        isLoggingIn = false
        loginProgress = .idle
        hasStartedReAuthentication = false
        authenticationCancelled = true
        appStateManager.authentication.resetError()
    }

    private func retryExpiredSessionSignIn() {
        error = nil
        authenticationCancelled = false
        if let expiredAccount = appStateManager.authentication.expiredAccountInfo,
           let loginHandle = expiredAccount.loginHandle,
           !loginHandle.isEmpty {
            handle = loginHandle
            expiredSessionHandle = loginHandle
            hasStartedReAuthentication = true
            Task {
                await startReAuthenticationForExpiredAccount(expiredAccount)
            }
        } else if !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            authMode = .login
            handleLogin()
        } else {
            authMode = .login
            focusedField = .username
        }
    }

    private func exitExpiredSessionToSelection() {
        if isLoggingIn {
            cancelAuthenticationTaskAndPendingAttempt()
            isLoggingIn = false
            loginProgress = .idle
        }
        hasStartedReAuthentication = false
        expiredSessionHandle = nil
        appStateManager.authentication.clearExpiredAccountInfo()
        appStateManager.authentication.resetError()
        returnToSignInOptions()
    }
    
    // MARK: - Navigation

    @ToolbarContentBuilder
    private var loginToolbar: some ToolbarContent {
        if authMode != .selection {
            ToolbarItem(placement: .navigation) {
                Button(action: {
                    if authMode == .expiredSession {
                        exitExpiredSessionToSelection()
                    } else {
                        returnToSignInOptions()
                    }
                }) {
                    Label("Back", systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(isLoggingIn && authMode != .expiredSession)
                .accessibilityIdentifier("login.back")
            }
        }
        if isPresentedModally {
            ToolbarItem(placement: modalCancelPlacement) {
                Button(action: cancelAndDismiss) {
                    Text("Cancel")
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("login.cancel")
            }
        }
    }

    private var modalCancelPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .cancellationAction
        #endif
    }

    private func returnToSignInOptions() {
        guard !isLoggingIn else { return }
        focusedField = nil
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
            authMode = .selection
            showAdvancedOptions = false
            showLoginProviderPicker = false
            providerChoice = .featured(.bluesky)
            showAppViewAdvancedOptions = false
            error = nil
            validationError = nil
            authenticationCancelled = false
        }
    }

    // MARK: - Computed Properties
    
    private func validatingTextFieldWithBackground(geometry: GeometryProxy) -> some View {
        return Group {
#if os(iOS)
            ValidatingTextField(
                text: $handle,
                prompt: "username.bsky.social",
                icon: "at",
                label: String(localized: "Handle", comment: "Text field label for the user's Bluesky handle on the sign-in screen."),
                validationError: validationError,
                isDisabled: isLoggingIn,
                keyboardType: .URL,
                textContentType: .username,
                submitLabel: .go,
                onSubmit: {
                    handleLogin()
                }
            )
#elseif os(macOS)
            ValidatingTextField(
                text: $handle,
                prompt: "username.bsky.social",
                icon: "at",
                label: String(localized: "Handle", comment: "Text field label for the user's Bluesky handle on the sign-in screen."),
                validationError: validationError,
                isDisabled: isLoggingIn,
                submitLabel: .go,
                onSubmit: {
                    handleLogin()
                }
            )
#endif
        }
        .focused($focusedField, equals: Field.username)
        .shake(animatableParameter: showInvalidAnimation, appSettings: appStateManager.lifecycle.appState?.appSettings ?? LoginView.signedOutFallback)
        .frame(maxWidth: min(geometry.size.width * 0.9, 400))
        .transition(AnyTransition.asymmetric(
            insertion: AnyTransition.scale(scale: 0.95).combined(with: AnyTransition.opacity),
            removal: AnyTransition.scale(scale: 1.05).combined(with: AnyTransition.opacity)
        ))
    }
    
    @ViewBuilder
    private var authSelectionButtons: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: 16) {
                authSelectionButtonContent
            }
        } else {
            authSelectionButtonContent
        }
    }

    private var authSelectionButtonContent: some View {
        VStack(spacing: 16) {
            // Login Button
            Button {
                guard authMode == .selection, !isLoggingIn else { return }
                enterAuthModeAfterAgreement(.login)
            } label: {
                Text("Sign In", comment: "Primary button to begin signing in to an existing Bluesky account.")
            }
            .modifier(PrimaryButtonModifier())
            .accessibilityIdentifier("login.signIn")
            
            // Sign Up Button
      Button {
        guard authMode == .selection, !isLoggingIn else { return }
        enterAuthModeAfterAgreement(.signup)
      } label: {
        Text("Create Account")
      }
      .modifier(SecondaryAuthButtonModifier(size: .lg, fullWidth: true))
      .accessibilityIdentifier("login.createAccount")

      // Sign In with Another Device (P2 QR Rendezvous)
      Button {
        guard authMode == .selection, !isLoggingIn else { return }
        showQRDeviceLogin = true
      } label: {
        Label(
          String(
            localized: "Sign In with Another Device",
            comment: "Button on sign-in screen to pair and log in by displaying a QR code for an existing device"
          ),
          systemImage: "qrcode"
        )
      }
      .modifier(SecondaryAuthButtonModifier(size: .lg, fullWidth: true))
      .disabled(isLoggingIn || appStateManager.authentication.state.isAuthenticating)
      .accessibilityIdentifier("login.signInWithAnotherDevice")
            
            // Only offer Saved Accounts when the switcher has accounts to show.
            if !isAddingNewAccount && !appStateManager.authentication.availableAccounts.isEmpty {
                Button { showSavedAccounts = true } label: {
                    Text("Saved Accounts")
                }
                .modifier(SecondaryAuthButtonModifier(size: .lg, fullWidth: true))
                .disabled(isLoggingIn || appStateManager.authentication.state.isAuthenticating)
                .accessibilityIdentifier("login.savedAccounts")
            }
        }
        .disabled(isLoggingIn)
    }

    /// The provider whose policies the footer links: the named provider chosen on the
    /// create-account step. Everywhere else the footer links Catbird's own.
    private var footerProvider: AccountProvider? {
        authMode == .signup ? providerChoice.provider : nil
    }

    private var legalFooter: some View {
        VStack(spacing: 0) {
            if let provider = footerProvider {
                Text("Policies for \(provider.name) accounts", comment: "Caption above the legal links on the create-account step. The placeholder is the chosen account provider's name, like Bluesky.")
                    .appFont(AppTextRole.caption)
                    .accessibilityIdentifier("login.policiesCaption")
            }
            ViewThatFits(in: .horizontal) {
        HStack(spacing: 0) { legalLinks }
                VStack(spacing: 0) { legalLinks }
            }
      Text(
        """
        * Catbird is an independent client for the Bluesky social network. \
        It is neither developed by nor affiliated with Bluesky Social, PBC.
        """,
        comment: "Sign-in footnote explaining the asterisk after Bluesky. Keep the company name unchanged."
      )
      .appFont(AppTextRole.caption)
      .frame(maxWidth: 400)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("login.independentClientDisclosure")
        }
        .appFont(AppTextRole.footnote)
        .multilineTextAlignment(.center)
        // The links sit on the animated sky, which can drift a white cloud behind
        // them; white text over `legalFooterScrim` reads on clouds and deep blue.
        .modifier(SkyLinkStyle())
        .padding(.bottom, 8)
    }

    /// Darkens the bottom of the sky, behind the legal links.
    private var legalFooterScrim: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(0.16), location: 0.45),
                .init(color: .black.opacity(0.42), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 200)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var legalLinks: some View {
        let policies = PolicyLinks.forSignIn(provider: footerProvider)
    legalLink("Terms of Service", destination: policies.termsOfService)
      .accessibilityIdentifier("login.terms")
    if let privacyURL = policies.privacyPolicy {
      legalLink("Privacy Policy", destination: privacyURL)
        .accessibilityIdentifier("login.privacy")
    }
    if let guidelinesURL = policies.communityGuidelines {
      legalLink("Community Guidelines", destination: guidelinesURL)
                .accessibilityIdentifier("login.communityGuidelines")
        }
    helpFooterButton(errorContext: error)
    }

    /// Parsed representation of the text currently typed into the handle field.
    private var parsedIdentifier: SignInIdentifierResult {
        SignInIdentifierParser.parse(handle)
    }

    /// The featured provider offered in email guidance or provider-direct sign-in.
    private var selectedSignInProvider: AccountProvider {
        providerChoice.provider ?? .bluesky
    }

    /// Inline guidance below the handle field: email format notice with one-tap provider
    /// sign-in, or a one-tap `.bsky.social` chip for bare usernames.
    @ViewBuilder
    private func loginIdentifierGuidance(geometry: GeometryProxy) -> some View {
        let maxFieldWidth = min(geometry.size.width * 0.9, 400)
        switch parsedIdentifier {
        case .email:
            CatbirdNotice(
                tone: .info,
                title: Text("Use your handle, not your email", comment: "Title of inline notice shown when the user types an email address into the handle sign-in field."),
                message: Text("Catbird signs in with your handle (like name.bsky.social). To sign in with your email, continue directly on \(selectedSignInProvider.name).", comment: "Body of inline notice shown when the user types an email address into the handle sign-in field. Placeholder is the provider name."),
                actionTitle: Text("Sign In on \(selectedSignInProvider.name)", comment: "Action button inside the email notice to start OAuth sign-in directly on the provider. Placeholder is the provider name.")
            ) {
                startProviderLogin(pdsURL: selectedSignInProvider.serviceURL)
            }
      // The notice's own tint is see-through, and its text would drown in the sky.
      .background(catbirdTheme.surface(.canvas), in: Radius.md.shape)
            .frame(maxWidth: maxFieldWidth)
            .accessibilityIdentifier("login.emailNotice")
        case .bareUsername(_, let suggestedHandle):
            HStack(spacing: Space.sm) {
        Button {
                    applySuggestedHandleAndSignIn(suggestedHandle)
        } label: {
          Label {
            Text(verbatim: suggestedHandle).truncationMode(.middle)
          } icon: {
            Image(systemName: "sparkles")
          }
                }
        .modifier(SecondaryAuthButtonModifier(size: .sm))
                .accessibilityLabel(
                    Text("Use \(suggestedHandle) and sign in", comment: "Accessibility label for the suggested Bluesky handle chip. Placeholder is the full handle.")
                )
                .accessibilityIdentifier("login.handleSuggestionChip")
                Spacer(minLength: 0)
            }
            .frame(maxWidth: maxFieldWidth, alignment: .leading)
        case .empty, .handle, .invalid:
            EmptyView()
        }
    }

    // MARK: - Custom-domain handle probe (advisory)

    /// Probes a typed custom-domain handle for its account server and signing-key type and shows
    /// a status pill. Purely informational: sign-in always goes through `handleLogin()` with the
    /// typed handle, regardless of probe outcome, timeout, or failure.
    @ViewBuilder
    private func handleDomainStatus(geometry: GeometryProxy) -> some View {
        let maxFieldWidth = min(geometry.size.width * 0.9, 400)
        VStack(alignment: .leading, spacing: Space.sm) {
            switch domainResolution {
            case .idle, .defaultBsky:
                EmptyView()
            case .resolving(let domain):
                HStack(spacing: Space.sm) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Checking \(domain)…", comment: "Status shown while Catbird looks up the account server for a custom-domain handle. Placeholder is the domain.")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(catbirdTheme.text(.secondary))
                }
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.sm)
                .catbirdGlass(.regular)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("login.domainProbing")
            case .verifiedCustomPDS(_, _, let pdsEndpoint, let signingKeyType):
                domainStatusPill(
                    systemImage: "checkmark.seal.fill",
                    tint: catbirdTheme.semantic(.success),
                    title: Text("Server: \(pdsEndpoint.host() ?? pdsEndpoint.absoluteString)", comment: "Pill showing the verified account server host for a custom-domain handle. Placeholder is the host name."),
                    identifier: "login.verifiedServerPill"
                )
                if showResolvedServerDetails {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("Resolved \(pdsEndpoint.absoluteString)", comment: "Detail line with the full resolved account server address. Placeholder is the URL.")
                        Text("Signing key: \(signingKeyType)", comment: "Detail line with the handle's signing key type. Placeholder is the key type, like ES256K.")
                    }
                    .appFont(AppTextRole.caption2)
                    .foregroundStyle(catbirdTheme.text(.secondary))
                    .padding(.horizontal, Space.md)
                    .accessibilityIdentifier("login.verifiedServerDetails")
                }
            case .unverifiedOrFallback(let domain, _):
                domainStatusPill(
                    systemImage: "globe",
                    tint: catbirdTheme.text(.secondary),
                    title: Text("Custom domain: \(domain)", comment: "Pill shown when a custom-domain handle's server could not be pre-checked; sign-in still works. Placeholder is the domain."),
                    identifier: "login.customDomainPill"
                )
            }
        }
        .frame(maxWidth: maxFieldWidth, alignment: .leading)
        .task(id: handle) {
            await refreshDomainResolution()
        }
        .onChange(of: domainResolution) { _, newValue in
            if case .verifiedCustomPDS = newValue { return }
            showResolvedServerDetails = false
        }
    }

    private func domainStatusPill(systemImage: String, tint: Color, title: Text, identifier: String) -> some View {
        Button {
            Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
                showResolvedServerDetails.toggle()
            }
        } label: {
            HStack(spacing: Space.sm) {
                Image(systemName: systemImage)
                    .catbirdSymbol(.inline)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                title
                    .appFont(AppTextRole.caption.weight(.semibold))
                    .foregroundStyle(catbirdTheme.text(.primary))
                    .lineLimit(1)
            }
            .padding(.horizontal, Space.md)
            .frame(minHeight: ControlHeight.minHitTarget)
            .catbirdGlass(.regular)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func refreshDomainResolution() async {
        // Only plain handles are probed: never emails, DIDs, or bare usernames.
        guard case .handle = parsedIdentifier, !handle.lowercased().hasPrefix("did:") else {
            domainResolution = .idle
            return
        }
        guard case .customDomain(let domain) = LiveHandleDomainProber.classifyLocalInput(handle) else {
            domainResolution = .idle
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion, reducedFallback: nil) {
            domainResolution = .resolving(domain: domain)
        }
        let probed = await domainProber.probeHandle(handle)
        guard !Task.isCancelled else { return }
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
            domainResolution = probed
        }
    }

    /// Toggle in `.login` mode to switch between handle sign-in and PDS-direct provider sign-in.
    private func loginProviderToggleButton(geometry: GeometryProxy) -> some View {
        Button {
            Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
                showLoginProviderPicker.toggle()
                validationError = nil
                error = nil
                if showLoginProviderPicker {
                    focusedField = providerChoice == .custom ? .pdsurl : nil
                } else {
                    focusedField = .username
                }
            }
        } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: showLoginProviderPicker ? "at" : "server.rack")
                    .catbirdSymbol(.inline)
                    .accessibilityHidden(true)
                if showLoginProviderPicker {
                    Text("Sign in with a handle instead", comment: "Toggle button on the sign-in screen to return from provider selection to handle entry.")
                } else {
                    Text("Sign in with a provider", comment: "Toggle button on the sign-in screen to pick Bluesky, Blacksky, Eurosky, or a custom PDS directly.")
                }
            }
        }
    // With very large text the label needs the whole width and a second line.
    .modifier(SecondaryAuthButtonModifier(size: .sm, fullWidth: dynamicTypeSize.isAccessibilitySize))
        .disabled(isLoggingIn)
        .frame(maxWidth: min(geometry.size.width * 0.9, 400), alignment: .center)
        .accessibilityIdentifier("login.toggleProviderPicker")
    }

    /// The provider choices on the sign-in step. Choosing "Another Account Host"
    /// reveals the custom PDS address field below them.
    private func loginProviderSection(geometry: GeometryProxy) -> some View {
        AccountProviderPicker(selection: loginProviderSelection, mode: .signIn, isDisabled: isLoggingIn)
            .frame(maxWidth: min(geometry.size.width * 0.9, 400))
    }

    private var loginProviderSelection: Binding<AccountProviderChoice> {
        Binding(
            get: { providerChoice },
            set: { choice in
                guard choice != providerChoice, !isLoggingIn else { return }
                Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
                    providerChoice = choice
                    validationError = nil
                    error = nil
                    focusedField = choice == .custom ? .pdsurl : nil
                }
            }
        )
    }

    /// The provider choices on the create-account step. Choosing "Another Account Host"
    /// reveals the address field below them.
    private func signupProviderSection(geometry: GeometryProxy) -> some View {
        AccountProviderPicker(selection: providerSelection, mode: .signUp, isDisabled: isLoggingIn)
            .frame(maxWidth: min(geometry.size.width * 0.9, 400))
    }

    /// The longest the screen waits for the 3D bird before showing itself anyway.
    private static let launchHandoffTimeout: TimeInterval = 2

    /// Lets the bird rise from the loading screen's centre to his place while the
    /// sky and the controls fade in, once he is live and the scene is active.
    /// With Reduce Motion the screen simply appears.
    private var loginBirdMood: BirdMood {
        if arrivesFromLoadingScreen && launchHandoffProgress < 1 { return .neutral }
        if error != nil || authenticationCancelled { return .neutral }
        if isLoggingIn || loginProgress != .idle { return .thinking }
        if focusedField != nil { return .curious }
        if StarterPackOnboardingManager.shared.pendingContext != nil { return .curious }
        return .neutral
    }

    private var loginBirdAttention: BirdAttentionTarget? {
        guard !(arrivesFromLoadingScreen && launchHandoffProgress < 1),
              error == nil,
              !authenticationCancelled,
              !isLoggingIn,
              loginProgress == .idle,
              focusedField != nil else {
            return nil
        }
        return .below
    }

    private func greetStarterPackIfReady() {
        guard !hasGreetedStarterPack,
              launchHandoffProgress >= 1,
              signInBirdIsLive,
              error == nil,
              !authenticationCancelled,
              !isLoggingIn,
              StarterPackOnboardingManager.shared.pendingContext != nil else {
            return
        }
        hasGreetedStarterPack = true
        loginBirdEmote = .fire(.greet)
    }

    private func finishLaunchHandoffIfReady() {
        guard launchHandoffProgress < 1, scenePhase == .active, signInBirdIsLive || reduceMotion else { return }
        Motion.withAnimation(Motion.emphasis, reduceMotion: reduceMotion, reducedFallback: nil) {
            launchHandoffProgress = 1
        }
    }

    /// The middle of the whole screen, safe areas included, in global coordinates:
    /// where the launch screen and the loading screen centre the bird.
    private func screenMidY(_ geometry: GeometryProxy) -> CGFloat {
        let insets = geometry.safeAreaInsets
        return geometry.frame(in: .global).midY + (insets.bottom - insets.top) / 2
    }

  /// The room above the bird on the welcome step. At the signed-out root of
  /// the phone, the empty bar already gives most of it.
  private func welcomeHeadroom(_ geometry: GeometryProxy) -> CGFloat {
    #if os(iOS)
      if !isPresentedModally { return geometry.size.height * 0.01 }
    #endif
    return geometry.size.height * 0.08
  }

  /// The bird steps back when choosing a provider so the provider list, the
  /// action button and the policy links all fit on one screen. He steps back
  /// further while the keyboard is up, so it covers neither the field nor the
  /// hint below it.
  private func birdSize(_ geometry: GeometryProxy) -> CGFloat {
    if hasLittleHeight(geometry) { return adaptiveSize(geometry, base: 112, min: 96) }
    let isChoosingProvider =
      authMode == .signup
      || authMode == .advanced
      || (authMode == .login && showLoginProviderPicker)
    return adaptiveSize(geometry, base: isChoosingProvider ? 180 : 300, min: isChoosingProvider ? 96 : 156)
  }

  /// The keyboard is up, or the phone lies on its side. The welcome step has
  /// nothing to type into and keeps its big bird.
  private func hasLittleHeight(_ geometry: GeometryProxy) -> Bool {
    authMode != .selection && geometry.size.height < 560
  }

    private var providerSelection: Binding<AccountProviderChoice> {
        Binding(
            get: { providerChoice },
            set: { choice in
                guard choice != providerChoice, !isLoggingIn else { return }
                Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
                    providerChoice = choice
                    showAdvancedOptions = choice == .custom
                    authMode = choice == .custom ? .advanced : .signup
                    validationError = nil
                    error = nil
                    focusedField = choice == .custom ? .pdsurl : nil
                }
            }
        )
    }
    
    // MARK: - View Functions
    
    private func advancedPDSField(geometry: GeometryProxy, onSubmit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Group {
#if os(iOS)
                ValidatingTextField(
                    text: $pdsURL,
                    prompt: String(localized: "Host address, like https://bsky.social", comment: "Placeholder in custom account host address text field."),
                    icon: "link",
                    label: String(localized: "Host Address", comment: "Accessibility label for custom account host address text field."),
                    validationError: validationError,
                    isDisabled: isLoggingIn,
                    shape: .rounded(.xl),
                    elevation: .raised,
                    keyboardType: .URL,
                    textContentType: .URL,
                    submitLabel: .go,
                    onSubmit: onSubmit
                )
#elseif os(macOS)
                ValidatingTextField(
                    text: $pdsURL,
                    prompt: String(localized: "Host address, like https://bsky.social", comment: "Placeholder in custom account host address text field."),
                    icon: "link",
                    label: String(localized: "Host Address", comment: "Accessibility label for custom account host address text field."),
                    validationError: validationError,
                    isDisabled: isLoggingIn,
                    shape: .rounded(.xl),
                    elevation: .raised,
                    submitLabel: .go,
                    onSubmit: onSubmit
                )
#endif
            }
            .focused($focusedField, equals: Field.pdsurl)
            .shake(animatableParameter: showInvalidAnimation, appSettings: appStateManager.lifecycle.appState?.appSettings ?? LoginView.signedOutFallback)
            .frame(maxWidth: min(geometry.size.width * 0.9, 400))
            .transition(AnyTransition.opacity.combined(with: AnyTransition.move(edge: .top)))
        }
    }
    
    private var loginAppViewPresetBinding: Binding<AdvancedSettingsView.AppViewOption> {
        Binding(
            get: { AdvancedSettingsView.AppViewOption.resolve(did: customAppViewDID).option },
            set: { option in
                if let presetDID = option.did {
                    customAppViewDID = presetDID
                }
            }
        )
    }

    private var advancedAppViewFormatError: String? {
        let trimmed = customAppViewDID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return AdvancedSettingsView.serverAddressError(trimmed)
    }

    private var advancedChatFormatError: String? {
        let trimmed = customChatDID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return AdvancedSettingsView.serverAddressError(trimmed)
    }

    private var isAdvancedAppViewUnsupported: Bool {
        advancedAppViewFormatError == nil
            && !CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(customAppViewDID, kind: .appView)
    }

    private var isAdvancedChatUnsupported: Bool {
        advancedChatFormatError == nil
            && !CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(customChatDID, kind: .chat)
    }

    private var hasInvalidAdvancedServiceDIDs: Bool {
        guard showAppViewAdvancedOptions else { return false }
        return advancedAppViewFormatError != nil
            || advancedChatFormatError != nil
            || isAdvancedAppViewUnsupported
            || isAdvancedChatUnsupported
    }

    private func appViewAdvancedFields(geometry: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            Text(verbatim: "Configure custom service endpoints")
                .appFont(AppTextRole.caption)
                .foregroundStyle(catbirdTheme.text(.secondary))
                .frame(maxWidth: min(geometry.size.width * 0.9, 400), alignment: .leading)

            VStack(alignment: .leading, spacing: Space.xs) {
                Text("App Server")
                    .appFont(AppTextRole.caption2)
                    .foregroundStyle(catbirdTheme.text(.secondary))

                Picker("App Server", selection: loginAppViewPresetBinding) {
                    ForEach(AdvancedSettingsView.AppViewOption.allCases.filter { $0 != .custom }) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isLoggingIn)
            }
            
            // AppView DID field
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(verbatim: "Bluesky AppView DID")
                    .appFont(AppTextRole.caption2)
                    .foregroundStyle(catbirdTheme.text(.secondary))
                
                Group {
#if os(iOS)
                    ValidatingTextField(
                        text: $customAppViewDID,
                        prompt: "did:web:api.bsky.app#bsky_appview",
                        icon: "server.rack",
                        validationError: advancedAppViewFormatError,
                        isDisabled: isLoggingIn,
                        keyboardType: .URL,
                        submitLabel: .next,
                        onSubmit: {
                            focusedField = .chatdid
                        }
                    )
#elseif os(macOS)
                    ValidatingTextField(
                        text: $customAppViewDID,
                        prompt: "did:web:api.bsky.app#bsky_appview",
                        icon: "server.rack",
                        validationError: advancedAppViewFormatError,
                        isDisabled: isLoggingIn,
                        submitLabel: .next,
                        onSubmit: {
                            focusedField = .chatdid
                        }
                    )
#endif
                }
                .focused($focusedField, equals: .appviewdid)
                .frame(maxWidth: min(geometry.size.width * 0.9, 400))

                if isAdvancedAppViewUnsupported {
                    CatbirdNotice(
                        tone: .warning,
                        title: "Not supported with current sign-in",
                        message: "Sign-in only authorizes Bluesky, Blacksky, and Eurosky app servers. Choose a preset above to continue."
                    )
                }
            }
            
            // Chat DID field
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(verbatim: "Bluesky Chat DID")
                    .appFont(AppTextRole.caption2)
                    .foregroundStyle(catbirdTheme.text(.secondary))
                
                Group {
#if os(iOS)
                    ValidatingTextField(
                        text: $customChatDID,
                        prompt: "did:web:api.bsky.chat#bsky_chat",
                        icon: "bubble.left.and.bubble.right",
                        validationError: advancedChatFormatError,
                        isDisabled: isLoggingIn,
                        keyboardType: .URL,
                        submitLabel: .go,
                        onSubmit: {
                            handleLogin()
                        }
                    )
#elseif os(macOS)
                    ValidatingTextField(
                        text: $customChatDID,
                        prompt: "did:web:api.bsky.chat#bsky_chat",
                        icon: "bubble.left.and.bubble.right",
                        validationError: advancedChatFormatError,
                        isDisabled: isLoggingIn,
                        submitLabel: .go,
                        onSubmit: {
                            handleLogin()
                        }
                    )
#endif
                }
                .focused($focusedField, equals: .chatdid)
                .frame(maxWidth: min(geometry.size.width * 0.9, 400))

                if isAdvancedChatUnsupported {
                    CatbirdNotice(
                        tone: .warning,
                        title: "Not supported with current sign-in",
                        message: "Sign-in only authorizes Bluesky’s chat server. Reset to Bluesky to continue."
                    )
                }
            }
            
            // Reset to defaults button
            Button {
                Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
                    customAppViewDID = CatbirdOAuthScopes.defaultBlueskyAppViewDID
                    customChatDID = CatbirdOAuthScopes.defaultBlueskyChatDID
                }
            } label: {
                Text("Reset to Bluesky")
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
        }
        .padding()
        .catbirdCard(.panel)
        .frame(maxWidth: min(geometry.size.width * 0.9, 400))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
    
    private func actionButtonView(geometry: GeometryProxy) -> some View {
        Group {
            if isLoggingIn {
                loadingButtonView(geometry: geometry)
            } else {
                actionButton(geometry: geometry)
            }
        }
    }
    
    private func loadingButtonView(geometry: GeometryProxy) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(authModeActionText())
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(.primary)
                    
                    Text(loginProgressDescription())
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(.secondary)
                    
                    // Show technical details in debug mode if available
                    if showDebugInfo, let technicalDescription = loginTechnicalDescription() {
                        Text(verbatim: technicalDescription)
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                }
                
                Spacer()
                
                // Cancel button
                Button {
                    cancelAuthentication()
                } label: {
                    Text("Cancel")
                }
                .modifier(SecondaryAuthButtonModifier(size: .sm))
                .accessibilityIdentifier("login.cancelAuthentication")
            }
        }
        .frame(maxWidth: min(geometry.size.width * 0.9, 400))
        .padding()
        .catbirdCard(.panel)
    }
    
    private func actionButton(geometry: GeometryProxy) -> some View {
        Button {
            handleActionButtonTap()
        } label: {
            Label {
                Text(authModeActionButtonText())
            } icon: {
                Image(systemName: authModeActionIcon())
            }
        }
        .modifier(PrimaryButtonModifier())
        .frame(maxWidth: min(geometry.size.width * 0.9, 400))
        .disabled(isButtonDisabled() || isLoggingIn)
        .accessibilityIdentifier("login.continue")
    }
    
    private var isShowingAgreement: Binding<Bool> {
        Binding(
            get: { authModeAwaitingAgreement != nil },
            set: { if !$0 { authModeAwaitingAgreement = nil } }
        )
    }

    /// Signing in and creating an account both require the current Community Standards
    /// agreement; it is asked for once per agreement version on this device.
    private func enterAuthModeAfterAgreement(_ mode: AuthMode) {
        if acceptedAgreementVersion >= CommunityStandards.agreementVersion {
            CommunityStandards.recordAcceptanceBeforeSignIn()
            enterAuthMode(mode)
        } else {
            authModeAwaitingAgreement = mode
        }
    }

    private func enterAuthMode(_ mode: AuthMode) {
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
            authMode = mode
            if mode == .login {
                focusedField = .username
            }
        }
    }

    private func handleActionButtonTap() {
        switch authMode {
        case .login:
            if showLoginProviderPicker {
                handleProviderLogin()
            } else {
                handleLogin()
            }
        case .signup:
            handleSignup()
        case .advanced:
            handleAdvancedSignup()
        case .selection, .expiredSession:
            break // Should never happen
        }
    }
    
    // MARK: - Font Helpers
    
    private func catbirdTitleFont(geometry: GeometryProxy) -> Font {
        let size = adaptiveSize(geometry, base: 34, min: 28)
        return .customSystemFont(
            size: size,
            weight: .bold,
            width: 120,
            design: .default,
            relativeTo: .largeTitle
        )
    }
    
    private func catbirdSubtitleFont(geometry: GeometryProxy) -> Font {
        let size = adaptiveSize(geometry, base: 20, min: 16)
        return .customSystemFont(
            size: size,
            weight: .medium,
            width: 120,
            design: .default,
            relativeTo: .title
        )
    }
    
    // MARK: - Helper Methods
    
    /// Cancels the current authentication task
    private func cancelAuthentication() {
        logger.warning("User cancelled authentication")
        
        // Cancel the authentication task and invalidate any prepared exchange attempt.
        cancelAuthenticationTaskAndPendingAttempt()
        
        // Reset state
        isLoggingIn = false
        loginProgress = .idle
        // Only show authenticationCancelled if user explicitly cancelled, not on errors
        // This prevents "Authentication cancelled" from appearing on auth failures
        authenticationCancelled = true

        // Reset the auth manager error state
        appStateManager.authentication.resetError()
    }
    
    /// Stops any sign-in in progress and closes the sheet.
    private func cancelAndDismiss() {
        if isLoggingIn {
            cancelAuthenticationTaskAndPendingAttempt()
            isLoggingIn = false
            loginProgress = .idle
            appStateManager.authentication.resetError()
        }
        dismiss()
    }
    
    private func authModeActionText() -> String {
        switch authMode {
        case .login, .expiredSession:
            return String(localized: "Signing in…", comment: "Status label shown while signing in to an account.")
        case .signup:
            return String(localized: "Creating account…", comment: "Status label shown while creating a new account.")
        case .advanced:
            return String(localized: "Connecting to your provider…", comment: "Status label shown while connecting to a custom PDS provider.")
        case .selection:
            return "" // Should never be used
        }
    }
    
    private func loginProgressDescription() -> String {
        // Check if we have detailed progress from auth manager
        if let authProgress = appStateManager.authentication.state.authProgress {
            return authProgress.userDescription
        }

        // Fallback to old progress descriptions
        switch loginProgress {
        case .idle:
            return ""
        case .startingAuth:
            return String(localized: "Starting sign-in", comment: "Progress step when preparing sign-in.")
        case .authenticating:
            return String(localized: "Opening a secure sign-in page", comment: "Progress step when opening OAuth browser page.")
        case .processingCallback:
            return String(localized: "Finishing sign-in", comment: "Progress step when completing OAuth callback.")
        case .completing:
            return String(localized: "Almost done", comment: "Progress step when sign-in is nearly complete.")
        }
    }

    private func loginTechnicalDescription() -> String? {
        // Return technical description if available for debugging
        return appStateManager.authentication.state.authProgress?.technicalDescription
    }
    
    private func authModeActionButtonText() -> String {
        switch authMode {
        case .login:
            if showLoginProviderPicker {
                if let provider = providerChoice.provider {
                    return String(localized: "Sign In on \(provider.name)", comment: "Action button to sign in directly on the chosen provider. Placeholder is the provider name, like Bluesky.")
                }
                return String(localized: "Sign In with Provider", comment: "Action button to sign in directly on a custom PDS host.")
            }
            return String(localized: "Sign In", comment: "Action button to submit handle and sign in.")
        case .expiredSession:
            return String(localized: "Sign In", comment: "Action button to submit handle and sign in.")
        case .signup:
            let providerName = (providerChoice.provider ?? .bluesky).name
            return String(localized: "Create Account on \(providerName)", comment: "Action button to create a new account. The placeholder is the chosen account provider's name, like Bluesky.")
        case .advanced:
            return String(localized: "Create Account", comment: "Action button to create a new account on a custom provider.")
        case .selection:
            return "" // Should never be used
        }
    }
    
    private func authModeActionIcon() -> String {
        switch authMode {
        case .login:
            if showLoginProviderPicker && providerChoice == .custom {
                return "server.rack"
            }
            return "bird.fill"
        case .expiredSession:
            return "bird.fill"
        case .signup:
            return "person.badge.plus.fill"
        case .advanced:
            return "server.rack"
        case .selection:
            return "" // Should never be used
        }
    }
    
    private func isButtonDisabled() -> Bool {
        switch authMode {
        case .login:
            if hasInvalidAdvancedServiceDIDs {
                return true
            }
            if showLoginProviderPicker {
                if providerChoice == .custom {
                    return SignInIdentifierParser.parsePDSURL(pdsURL) == nil
                }
                return false
            }
            return handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .signup:
            return false // Always enabled for signup with default PDS
        case .advanced:
            return SignInIdentifierParser.parsePDSURL(pdsURL) == nil
        case .selection, .expiredSession:
            return false // Should never be used
        }
    }
    
    private func applySuggestedHandleAndSignIn(_ suggestedHandle: String) {
        guard !isLoggingIn else { return }
        handle = suggestedHandle
        validationError = nil
        error = nil
        startLogin(target: .handle(suggestedHandle))
    }

    private func handleLogin() {
        guard !isLoggingIn else { return }

        switch SignInIdentifierParser.parse(handle) {
        case .handle(let normalizedHandle):
            validationError = nil
            startLogin(target: .handle(normalizedHandle))
        case .bareUsername(_, let suggestedHandle):
            applySuggestedHandleAndSignIn(suggestedHandle)
        case .email:
            // Never strip internal `@` characters or call AuthenticationManager.login(handle:) for an email.
            // The inline CatbirdNotice explains handle format and offers direct provider sign-in.
            validationError = nil
            triggerInvalidFieldShake()
        case .empty, .invalid:
            logger.warning("Invalid handle format submitted")
            validationError = String(
                localized: "Enter your full handle, like name.bsky.social.",
                comment: "Validation error when handle does not include a domain."
            )
            triggerInvalidFieldShake()
        }
    }

    private func handleProviderLogin() {
        guard !isLoggingIn else { return }
        switch providerChoice {
        case .featured(let provider):
            validationError = nil
            startProviderLogin(pdsURL: provider.serviceURL)
        case .custom:
            guard let url = SignInIdentifierParser.parsePDSURL(pdsURL) else {
                validationError = String(
                    localized: "Enter a full web address, like https://example.com.",
                    comment: "Validation error when custom PDS URL is malformed."
                )
                triggerInvalidFieldShake()
                return
            }
            validationError = nil
            startProviderLogin(pdsURL: url)
        }
    }

    private func startProviderLogin(pdsURL: URL) {
        guard !isLoggingIn else { return }
        validationError = nil
        startLogin(target: .pds(pdsURL))
    }

    private func triggerInvalidFieldShake() {
        showInvalidAnimation = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            self.showInvalidAnimation = false
        }
    }
    
    private func handleSignup() {
        guard !isLoggingIn else { return }
        // Sign-up starts on the chosen provider's own account server.
        startSignup(pdsURL: (providerChoice.provider ?? .bluesky).serviceURL)
    }
    
    private func handleAdvancedSignup() {
        guard !isLoggingIn else { return }
        // Validate PDS URL
        guard let url = SignInIdentifierParser.parsePDSURL(pdsURL) else {
            validationError = String(
                localized: "Enter a full web address, like https://example.com.",
                comment: "Validation error when custom PDS URL is malformed."
            )
            triggerInvalidFieldShake()
            return
        }
        
        // Start signup process with custom PDS URL
        startSignup(pdsURL: url)
    }
    
    /// The advanced options' service DIDs; an empty field falls back to Bluesky's default.
    private var chosenServiceDIDs: AuthenticationManager.SignInServiceDIDs {
        let appView = customAppViewDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let chat = customChatDID.trimmingCharacters(in: .whitespacesAndNewlines)
        return AuthenticationManager.SignInServiceDIDs(
            appView: appView.isEmpty ? "did:web:api.bsky.app#bsky_appview" : appView,
            chat: chat.isEmpty ? "did:web:api.bsky.chat#bsky_chat" : chat
        )
    }

    private enum LoginTarget {
        case handle(String)
        case pds(URL)
    }

    private func startLogin(target: LoginTarget) {
        if hasInvalidAdvancedServiceDIDs {
            triggerInvalidFieldShake()
            return
        }
        switch target {
        case .handle(let normalizedHandle):
            logger.info("Starting login for handle: \(normalizedHandle)")
        case .pds(let pdsURL):
            logger.info("Starting PDS-direct login for host: \(pdsURL.host ?? pdsURL.absoluteString)")
        }
        reauthenticationTargetDID = nil
        
        // Cancel any existing authentication task
        authenticationTask?.cancel()
        
        // Update state
        isLoggingIn = true
        loginProgress = .startingAuth
        error = nil
        
        // Service DIDs chosen under advanced options are saved on the account this sign-in
        // completes for. With the options closed, the account keeps its saved DIDs.
        appStateManager.authentication.signInServiceDIDs = showAppViewAdvancedOptions
            ? chosenServiceDIDs
            : nil

        // Create and store the authentication task
        authenticationTask = Task { @MainActor in
            do {
                // Get auth URL
                let authURL: URL
                switch target {
                case .handle(let normalizedHandle):
                    authURL = try await appStateManager.authentication.login(handle: normalizedHandle)
                case .pds(let pdsURL):
                    authURL = try await appStateManager.authentication.login(pdsURL: pdsURL)
                }
                
                // Check for cancellation after getting auth URL
                try Task.checkCancellation()
                
                // Update progress
                loginProgress = .authenticating
                
                // Open web authentication session
                do {
                    let callbackURL = try await webAuthenticationSession.authenticateCatbird(
                        using: authURL,
                        callbackRoute: .oauthCallback,
                        preferredBrowserSession: .ephemeral
                    )

                    // Check for cancellation after web authentication
                    try Task.checkCancellation()
                    
                    logger.info("Authentication session completed successfully")

                    // Update progress
                    loginProgress = .processingCallback

                    // Process callback
                    try await appStateManager.authentication.handleGatewayCallback(callbackURL)

                    // Check for cancellation after callback processing
                    try Task.checkCancellation()

                    // Update progress
                    loginProgress = .completing

                    // Success is handled via onChange of authState

                } catch let authSessionError as ASWebAuthenticationSessionError {
                    await appStateManager.authentication.cancelGatewayOAuthFlow()
                    // User cancelled authentication
                    logger.notice("Authentication was cancelled by user: \(authSessionError._nsError.localizedDescription)")
                    // Only set authenticationCancelled for explicit user cancellation
                    authenticationCancelled = true
                    isLoggingIn = false
                    loginProgress = .idle
                    // Reset auth state to prevent getting stuck
                    appStateManager.authentication.resetError()
                } catch is CancellationError {
                    // Task was cancelled (e.g., auth state changed to authenticated
                    // before this task finished cleanup) — not a real error
                    logger.notice("Authentication task cancelled (auth may have already succeeded)")
                    isLoggingIn = false
                    loginProgress = .idle
                } catch {
                    // Other authentication errors (including timeout)
                    logger.error("Authentication error: \(error.localizedDescription)")
                    // Don't show authenticationCancelled for errors, use error state instead
                    self.error = AuthenticationManager.userFacingMessage(for: error)
                    authenticationCancelled = false
                    isLoggingIn = false
                    loginProgress = .idle
                }
                
            } catch {
                // Error starting login flow (including timeout and cancellation)
                logger.error("Error starting login: \(error.localizedDescription)")
                
                // Check for specific cancellation errors
                let isCancellationError = error is CancellationError ||
                    (error as NSError).code == NSURLErrorCancelled ||
                    error.localizedDescription.contains("cancelled") ||
                    error.localizedDescription.contains("canceled")
                
                // Don't show cancellation errors as user-facing errors
                if !isCancellationError {
                    self.error = AuthenticationManager.userFacingMessage(for: error)
                }
                
                isLoggingIn = false
                loginProgress = .idle
            }
            
            // Clean up the task reference
            authenticationTask = nil
        }
    }
    
    private func startReAuthenticationForExpiredAccount(_ expiredAccount: AuthenticationManager.AccountInfo) async {
        reauthenticationTargetDID = expiredAccount.did
        guard let loginHandle = expiredAccount.loginHandle, !loginHandle.isEmpty else {
            logger.warning("Cannot automatically re-authenticate expired account without a saved handle")
            authMode = .login
            error = String(
                localized: "Your session expired. Enter your handle to sign in again.",
                comment: "Message shown on sign-in screen when an expired account has no saved handle."
            )
            focusedField = .username
            hasStartedReAuthentication = false
            isLoggingIn = false
            loginProgress = .idle
            return
        }

        handle = loginHandle
        expiredSessionHandle = loginHandle
        authMode = .expiredSession
        logger.info("Starting re-authentication for expired account: \(loginHandle)")

        // Cancel any existing authentication task
        authenticationTask?.cancel()

        // Update state
        isLoggingIn = true
        loginProgress = .startingAuth
        error = nil

        // Create and store the authentication task
        authenticationTask = Task { @MainActor in
            do {
                // Get auth URL for the expired account
                let authURL = try await appStateManager.authentication.startOAuthFlowForExpiredAccount()

                guard let authURL else {
                    logger.error("Failed to get auth URL for expired account re-authentication")
                    error = String(
                        localized: "Couldn’t start signing in. Try again.",
                        comment: "Error shown when re-authentication URL cannot be created."
                    )
                    isLoggingIn = false
                    hasStartedReAuthentication = false
                    return
                }

                // Check for cancellation after getting auth URL
                try Task.checkCancellation()

                // Update progress
                loginProgress = .authenticating

                // Open web authentication session
                do {
                    let callbackURL = try await webAuthenticationSession.authenticateCatbird(
                        using: authURL,
                        callbackRoute: .oauthCallback,
                        preferredBrowserSession: .ephemeral
                    )

                    // Check for cancellation after web authentication
                    try Task.checkCancellation()

                    logger.info("Re-authentication session completed successfully")

                    // Update progress
                    loginProgress = .processingCallback

                    // Process callback
                    try await appStateManager.authentication.handleGatewayCallback(callbackURL)

                    // Check for cancellation after callback processing
                    try Task.checkCancellation()

                    // Update progress
                    loginProgress = .completing

                    // Success is handled via onChange of authState

                } catch let authSessionError as ASWebAuthenticationSessionError {
                    await appStateManager.authentication.cancelGatewayOAuthFlow()
                    // User cancelled authentication
                    logger.notice("Re-authentication was cancelled by user: \(authSessionError._nsError.localizedDescription)")
                    // Only set authenticationCancelled for explicit user cancellation
                    authenticationCancelled = true
                    isLoggingIn = false
                    loginProgress = .idle
                    hasStartedReAuthentication = false

                    // Clear expired account info to prevent automatic retry loop
                    await appStateManager.authentication.clearExpiredAccountInfo()

                    // Reset auth state to prevent getting stuck
                    appStateManager.authentication.resetError()
                } catch {
                    // Other authentication errors (including timeout)
                    logger.error("Re-authentication error: \(error.localizedDescription)")
                    // Don't show authenticationCancelled for errors, use error state instead
                    self.error = AuthenticationManager.userFacingMessage(for: error)
                    authenticationCancelled = false
                    isLoggingIn = false
                    loginProgress = .idle
                    hasStartedReAuthentication = false
                }

            } catch {
                // Error starting re-authentication flow (including timeout and cancellation)
                logger.error("Error starting re-authentication: \(error.localizedDescription)")

                // Check for specific cancellation errors
                let isCancellationError = error is CancellationError ||
                    (error as NSError).code == NSURLErrorCancelled ||
                    error.localizedDescription.contains("cancelled") ||
                    error.localizedDescription.contains("canceled")

                // Don't show cancellation errors as user-facing errors
                if !isCancellationError {
                    self.error = AuthenticationManager.userFacingMessage(for: error)
                }

                isLoggingIn = false
                loginProgress = .idle
                hasStartedReAuthentication = false
            }

            // Clean up the task reference
            authenticationTask = nil
        }
    }

    private func startSignup(pdsURL: URL) {
        logger.info("Starting signup with PDS URL: \(pdsURL.absoluteString)")
        reauthenticationTargetDID = nil
        // New accounts get the welcome flow once they're signed in; existing accounts don't.
        NewAccountOnboardingMarker.markSignupStarted()
        
        // Cancel any existing authentication task
        authenticationTask?.cancel()
        
        // Update state
        isLoggingIn = true
        error = nil
        
        // Create and store the authentication task
        authenticationTask = Task { @MainActor in
            do {
                // Get auth URL for signup
                let authURL = try await appStateManager.authentication.startSignUp(pdsURL: pdsURL)

                // Check for cancellation after getting auth URL
                try Task.checkCancellation()

                // Open web authentication session
                do {
                    let callbackURL = try await webAuthenticationSession.authenticateCatbird(
                        using: authURL,
                        callbackRoute: .oauthCallback,
                        preferredBrowserSession: .ephemeral
                    )

                    // Check for cancellation after web authentication
                    try Task.checkCancellation()

                    logger.info("Signup authentication session completed successfully")

                    // Process callback
                    try await appStateManager.authentication.handleGatewayCallback(callbackURL)

                    // Check for cancellation after callback processing
                    try Task.checkCancellation()

                    // Success is handled via onChange of authState

                } catch let authSessionError as ASWebAuthenticationSessionError {
                    await appStateManager.authentication.cancelGatewayOAuthFlow()
                    // User cancelled authentication
                    logger.notice("Signup was cancelled by user: \(authSessionError._nsError.localizedDescription)")
                    // Only set authenticationCancelled for explicit user cancellation
                    authenticationCancelled = true
                    isLoggingIn = false
                    // Reset auth state to prevent getting stuck
                    appStateManager.authentication.resetError()
                } catch {
                    // Other authentication errors (including timeout)
                    logger.error("Signup authentication error: \(error.localizedDescription)")
                    
                    // Don't show authenticationCancelled for errors, use error state instead
                    self.error = AuthenticationManager.userFacingMessage(for: error)
                    authenticationCancelled = false
                    isLoggingIn = false
                }
                
            } catch {
                // Error starting signup flow (including timeout and cancellation)
                logger.error("Error starting signup: \(error.localizedDescription)")
                
                // Check for specific cancellation errors
                let isCancellationError = error is CancellationError ||
                    (error as NSError).code == NSURLErrorCancelled ||
                    error.localizedDescription.contains("cancelled") ||
                    error.localizedDescription.contains("canceled")
                
                // Don't show cancellation errors as user-facing errors
                if !isCancellationError {
                    self.error = AuthenticationManager.userFacingMessage(for: error)
                }
                
                isLoggingIn = false
            }
            
            // Clean up the task reference
            authenticationTask = nil
        }
    }

    private func cancelPendingAttemptBeforeCallback() async {
        await appStateManager.authentication.cancelGatewayOAuthFlow()
    }

    private func cancelAuthenticationTaskAndPendingAttempt() {
        authenticationTask?.cancel()
        authenticationTask = nil
        Task { @MainActor in
            await cancelPendingAttemptBeforeCallback()
        }
    }

    // MARK: - Adaptive Layout Helpers
    // (Kept the same as original)
    
    /// Returns spacing that adapts to screen size
    private func adaptiveSpacing(_ geometry: GeometryProxy, factor: CGFloat = 1.0) -> CGFloat {
        let baseSpacing: CGFloat = 24.0
        let minSpacing: CGFloat = 16.0
        
        let screenWidth = geometry.size.width
        let isCompact = horizontalSizeClass == .compact
        
        // Adjust spacing based on screen size and size class
        if screenWidth < 375 {
            // For small screens like iPhone SE
            return max(minSpacing, baseSpacing * 0.6) * factor
        } else if isCompact {
            // For medium screens with compact size class
            return max(minSpacing, baseSpacing * 0.8) * factor
        } else {
            // For large screens
            return baseSpacing * factor
        }
    }
    
    /// Returns a size that adapts to screen dimensions
    private func adaptiveSize(_ geometry: GeometryProxy, base: CGFloat, min: CGFloat) -> CGFloat {
        let screenWidth = geometry.size.width
        let isCompact = horizontalSizeClass == .compact
        
        // Scale size based on screen width while respecting minimum
        if screenWidth < 375 {
            return min
        } else if isCompact {
            let scaleFactor = screenWidth / 428 > 1.0 ? 1.0 : screenWidth / 428
            return max(min, base * scaleFactor)
        } else {
            return base
        }
    }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { _ in
    // Preview provider for LoginView
    
        LoginView()
  }
}
#endif

// MARK: - View Modifiers

/// Developer builds only: tapping the sign-in background five times shows technical sign-in progress.
private struct DebugInfoTapGesture: ViewModifier {
    @Binding var showDebugInfo: Bool
    
    func body(content: Content) -> some View {
        #if DEBUG
        content.onTapGesture(count: 5) {
            showDebugInfo.toggle()
            PlatformHaptics.success()
        }
        #else
        content
        #endif
    }
}

/// Login is presented directly at the signed-out root and in account/starter-pack sheets.
private struct LoginNavigationContainer: ViewModifier {
    func body(content: Content) -> some View {
        NavigationStack {
            #if os(iOS)
        content
          .navigationBarTitleDisplayMode(.inline)
          // An empty bar has no height. The page would drop when the next
          // step brings in the back button.
          .toolbarVisibility(.visible, for: .navigationBar)
            #else
            content
            #endif
        }
    }
}

/// macOS sheets size to their content's ideal size, and the sign-in screen is a
/// `GeometryReader`, which has none, so a modal sign-in sheet would collapse.
/// Give it an explicit size there; the full-window sign-in screen and iOS are unchanged.
private struct LoginSheetFrame: ViewModifier {
  // periphery:ignore - read only on macOS; the iOS build sizes sheets itself.
    let isPresentedModally: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(macOS)
        if isPresentedModally {
            content.frame(minWidth: 480, idealWidth: 540, minHeight: 600, idealHeight: 680)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Text links drawn straight on the sign-in sky (the legal links and the advanced
/// options toggle). White with a soft shadow reads over white clouds and deep blue
/// in light and dark mode alike.
private struct SkyLinkStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .tint(.white)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 1)
    }
}

/// Secondary action on the sign-in screen. Delegates to `.catbird(.glass)` so Liquid Glass,
/// pre-iOS 26 fallbacks, Reduce Transparency, and OLED True Black all stay consistent.
struct SecondaryAuthButtonModifier: ViewModifier {
    var size: CatbirdButtonSize = .md
    var fullWidth: Bool = false

    func body(content: Content) -> some View {
        content
            .buttonStyle(.catbird(.glass, size: size, fullWidth: fullWidth))
    }
}

/// Primary sign-in CTA. Liquid Glass, tinted with the accent, so the button
/// sits in the sky instead of on top of it; the shared style supplies the
/// size, press feedback and the Reduce Transparency fallback.
struct PrimaryButtonModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.catbird(.glassProminent, size: .lg, fullWidth: true))
    }
}
