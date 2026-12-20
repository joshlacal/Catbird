import AuthenticationServices
import SwiftUI

/// Determines which recovery actions an error view should display.
enum ErrorRecoveryActionMode: Equatable {
  case signInAndRetry
  case signInOnly
  case retryOnly
  case none

  static func resolve(
    for error: Error,
    canSignIn: Bool,
    hasRetry: Bool
  ) -> ErrorRecoveryActionMode {
    if UserFacingError.kind(of: error) == .signInRequired, canSignIn {
      return hasRetry ? .signInAndRetry : .signInOnly
    }
    return hasRetry ? .retryOnly : .none
  }
}

/// Standardized error state view for consistent error handling across the app.
struct ErrorStateView: View {
  enum Style: Equatable {
    case fullScreen
    case compact
  }

  @Environment(\.catbirdTheme) private var theme
  @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var isSigningIn = false
  let error: Error?
  let title: String?
  let context: String
  let action: String?
  let messageOverride: String?
  let style: Style
  let retryAction: (() -> Void)?
  let signInAction: (() -> Void)?

  init(
    error: Error,
    title: String? = nil,
    context: String = "",
    action: String? = nil,
    style: Style = .fullScreen,
    retryAction: (() -> Void)? = nil,
    signInAction: (() -> Void)? = nil
  ) {
    self.error = error
    self.title = title
    self.context = context
    self.action = action
    self.messageOverride = nil
    self.style = style
    self.retryAction = retryAction
    self.signInAction = signInAction
  }

  init(
    message: String,
    title: String? = nil,
    style: Style = .compact,
    retryAction: (() -> Void)? = nil,
    signInAction: (() -> Void)? = nil
  ) {
    self.error = nil
    self.title = title
    self.context = ""
    self.action = nil
    self.messageOverride = message
    self.style = style
    self.retryAction = retryAction
    self.signInAction = signInAction
  }

  var body: some View {
    switch style {
    case .fullScreen:
      fullScreenBody
    case .compact:
      compactBody
    }
  }

  private var fullScreenBody: some View {
    VStack(spacing: Space.lg) {
      Image(systemName: "exclamationmark.triangle.fill")
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.semantic(.warning))
        .accessibilityHidden(true)

      Text(resolvedTitle)
        .appFont(AppTextRole.title2)
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)

      VStack(spacing: Space.sm) {
        if !context.isEmpty {
          Text(context)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.secondary))
            .multilineTextAlignment(.center)
        }

        Text(resolvedDescription)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.lg)
      }

      actionButtons
    }
    .padding(Space.xxl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.canvas))
    .accessibilityElement(children: .contain)
  }

  private var compactBody: some View {
    CatbirdNotice(
      tone: .warning,
      title: compactTitle.map { Text($0) },
      message: Text(resolvedDescription),
      actionTitle: compactActionTitle.map { Text($0) },
      action: compactAction
    )
    .accessibilityElement(children: .contain)
  }

  // MARK: - Actions

  var actionMode: ErrorRecoveryActionMode {
    if let error {
      return ErrorRecoveryActionMode.resolve(
        for: error,
        canSignIn: signInAction != nil || appStateManager != nil,
        hasRetry: retryAction != nil
      )
    }
    return retryAction != nil ? .retryOnly : .none
  }

  private var compactTitle: String? {
    guard let title, !title.isEmpty else { return nil }
    return title
  }

  private var compactActionTitle: String? {
    switch actionMode {
    case .signInAndRetry, .signInOnly:
      return String(
        localized: "Sign In Again", comment: "Primary recovery button in compact error banner when sign-in is required."
      )
    case .retryOnly:
      return String(localized: "Try Again", comment: "Retry button in compact error banner.")
    case .none:
      return nil
    }
  }

  private var compactAction: (() -> Void)? {
    switch actionMode {
    case .signInAndRetry, .signInOnly:
      return {
        Task { @MainActor in
          performSignIn()
        }
      }
    case .retryOnly:
      return retryAction
    case .none:
      return nil
    }
  }

  @ViewBuilder
  private var actionButtons: some View {
    switch actionMode {
    case .signInAndRetry:
      VStack(spacing: Space.sm) {
        Button("Sign In Again") {
          performSignIn()
        }
        .disabled(isSigningIn)
        .buttonStyle(.catbird(.primary, size: .lg, isLoading: isSigningIn))

        if let retryAction {
          Button("Try Again") {
            retryAction()
          }
          .disabled(isSigningIn)
          .buttonStyle(.catbird(.tonal, size: .lg))
        }
      }
    case .signInOnly:
      Button("Sign In Again") {
        performSignIn()
      }
      .disabled(isSigningIn)
      .buttonStyle(.catbird(.primary, size: .lg, isLoading: isSigningIn))
    case .retryOnly:
      if let retryAction {
        Button("Try Again") {
          retryAction()
        }
        .buttonStyle(.catbird(.primary, size: .lg))
      }
    case .none:
      EmptyView()
    }
  }

  @MainActor
  private func performSignIn() {
    if let signInAction {
      signInAction()
      return
    }
    guard !isSigningIn, let manager = appStateManager else { return }
    let session = webAuthenticationSession
    isSigningIn = true
    Task { @MainActor in
      defer { self.isSigningIn = false }
      await AccountReauthentication.signInActiveAccount(
        appStateManager: manager,
        webAuthenticationSession: session,
        onSignedIn: self.retryAction
      )
    }
  }

  // MARK: - Computed Properties

  var resolvedTitle: String {
    if let title, !title.isEmpty {
      return title
    }
    return String(localized: "Something went wrong", comment: "Default full-screen error state title.")
  }

  /// Plain-language explanation of the failure. Raw error text (HTTP codes, decoder
  /// messages) stays in the logs of whoever produced the error.
  var resolvedDescription: String {
    if let messageOverride, !messageOverride.isEmpty {
      return messageOverride
    }
    guard let error else {
      return String(localized: "Please try again.", comment: "Generic fallback error state explanation.")
    }
    if let action, !action.isEmpty {
      return UserFacingError.message(for: error, action: action)
        ?? String(
          localized: "Couldn’t \(action). Try again.",
          comment: "Fallback error state explanation when error maps to nil."
        )
    }
    switch UserFacingError.kind(of: error) {
    case .offline:
      return String(localized: "You’re offline. Check your connection and try again.", comment: "Error state explanation when device has no internet connection.")
    case .timedOut:
      return String(localized: "This is taking longer than usual. Try again in a moment.", comment: "Error state explanation when network request times out.")
    case .rateLimited:
      return String(localized: "Too many requests. Wait a moment and try again.", comment: "Error state explanation when server rate-limits requests.")
    case .notFound:
      return String(localized: "This content isn’t available. It may have been deleted.", comment: "Error state explanation when requested content is 404/missing.")
    case .notAllowed:
      return String(localized: "You don’t have permission to view this.", comment: "Error state explanation when access is forbidden.")
    case .signInRequired:
      return String(localized: "Sign in again to continue.", comment: "Error state explanation when session requires re-authentication.")
    case .server:
      return String(localized: "The server is having trouble right now. Try again in a moment.", comment: "Error state explanation when server returns 5xx error.")
    case .cancelled, .other:
      // View models often wrap a bad HTTP response in an NSError whose code is the status.
      let code = (error as NSError).code
      if code == 429 {
        return String(localized: "Too many requests. Wait a moment and try again.", comment: "Error state explanation when server rate-limits requests.")
      }
      if (500...599).contains(code) {
        return String(localized: "The server is having trouble right now. Try again in a moment.", comment: "Error state explanation when server returns 5xx error.")
      }
      return String(localized: "Please try again.", comment: "Generic fallback error state explanation.")
    }
  }
}

/// Network state indicator for showing connection status.
struct NetworkStateIndicator: View {
  // MARK: - Properties
  @Environment(\.catbirdTheme) private var theme
  @State private var isConnected: Bool = true
  @State private var isRetrying: Bool = false

  let onRetry: (() -> Void)?

  // MARK: - Body

  var body: some View {
    if !isConnected {
      HStack(spacing: Space.md) {
        Image(systemName: "wifi.slash")
          .catbirdSymbol(.row)
          .foregroundStyle(theme.semantic(.danger))
          .accessibilityHidden(true)

        Text("No internet connection")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.primary))

        Spacer(minLength: Space.sm)

        if let onRetry {
          Button("Retry") {
            self.isRetrying = true
            onRetry()
            Task { @MainActor in
              try? await Task.sleep(for: .seconds(1))
              self.isRetrying = false
            }
          }
          .disabled(isRetrying)
          .buttonStyle(.catbird(.tonal, size: .sm, isLoading: isRetrying))
        }
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.sm)
      .catbirdCard(.embed, radius: .sm)
      .padding(.horizontal, Space.screenMargin)
    }
  }
}

/// Loading state view with customizable message.
struct LoadingStateView: View {
  // MARK: - Properties
  @Environment(\.catbirdTheme) private var theme
  let message: String
  let showProgress: Bool

  // MARK: - Initialization

  init(message: String = String(localized: "Loading…", comment: "Default loading state message."), showProgress: Bool = true) {
    self.message = message
    self.showProgress = showProgress
  }

  // MARK: - Body

  var body: some View {
    VStack(spacing: Space.lg) {
      if showProgress {
        ProgressView()
          .scaleEffect(1.2)
      }

      Text(message)
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
    }
    .padding(Space.xxl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.canvas))
  }
}

// MARK: - Convenience Extensions

extension ErrorStateView {
  /// Create an error view for network errors
  static func networkError(retryAction: @escaping () -> Void) -> ErrorStateView {
    ErrorStateView(
      error: NetworkError.connectionFailed,
      context: String(localized: "Please check your internet connection and try again.", comment: "Network error context message."),
      retryAction: retryAction
    )
  }

  /// Create an error view for authentication errors
  static func authenticationError(
    retryAction: (() -> Void)? = nil,
    signInAction: (() -> Void)? = nil
  ) -> ErrorStateView {
    ErrorStateView(
      error: AuthenticationError.sessionExpired,
      context: String(localized: "Your session has expired. Please log in again.", comment: "Authentication error context message."),
      retryAction: retryAction,
      signInAction: signInAction
    )
  }
}

// MARK: - Error Types

enum NetworkError: LocalizedError {
  case connectionFailed
  case requestTimeout
  case serverError(Int)

  var errorDescription: String? {
    switch self {
    case .connectionFailed:
      return String(localized: "Unable to connect to the server", comment: "Network error description when connection fails.")
    case .requestTimeout:
      return String(localized: "The request timed out", comment: "Network error description when request times out.")
    case .serverError(let code):
      return String(localized: "Server error (\(code))", comment: "Network error description with HTTP status code.")
    }
  }
}

enum AuthenticationError: LocalizedError {
  case sessionExpired
  case invalidCredentials
  case accountSuspended

  var errorDescription: String? {
    switch self {
    case .sessionExpired: String(localized: "Your session has expired", comment: "Auth error description when session expires.")
    case .invalidCredentials: String(localized: "Invalid username or password", comment: "Auth error description for invalid login credentials.")
    case .accountSuspended: String(localized: "Your account has been suspended", comment: "Auth error description when account is suspended.")
    }
  }

  var failureReason: String? {
    switch self {
    case .sessionExpired: String(localized: "Your authentication session has timed out for security reasons.", comment: "Auth error failure reason when session expires.")
    case .invalidCredentials: String(localized: "The username or password you entered is incorrect.", comment: "Auth error failure reason for invalid credentials.")
    case .accountSuspended: String(localized: "Your account access has been restricted due to policy violations.", comment: "Auth error failure reason when account is suspended.")
    }
  }

  var recoverySuggestion: String? {
    switch self {
    case .sessionExpired: String(localized: "Please log out and log back in to continue.", comment: "Auth error recovery suggestion when session expires.")
    case .invalidCredentials: String(localized: "Please check your username and password and try again.", comment: "Auth error recovery suggestion for invalid credentials.")
    case .accountSuspended: String(localized: "Please contact support for assistance with your account.", comment: "Auth error recovery suggestion when account is suspended.")
    }
  }
}

#Preview("Error State") {
  ErrorStateView.networkError { logger.debug("Retry tapped") }
}

#Preview("Compact Error State") {
  ErrorStateView(
    error: NetworkError.connectionFailed,
    action: "load feeds",
    style: .compact,
    retryAction: { logger.debug("Compact retry tapped") }
  )
  .padding(Space.screenMargin)
}

#Preview("Loading State") {
  LoadingStateView(message: "Loading your timeline...")
}
