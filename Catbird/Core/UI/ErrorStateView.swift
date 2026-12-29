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

/// The app's one failure screen: what went wrong, in a sentence, and the way to recover.
/// It shares its text sizes and spacing with `CatbirdEmptyState`, without the bird.
struct ErrorStateView: View {
  enum Style: Equatable {
    /// Owns the whole screen, background included.
    case fullScreen
    /// The full-screen layout without a background, for use over a list or a chat.
    case overlay
    /// An inline notice between other content.
    case compact
  }

  @Environment(\.catbirdTheme) private var theme
  @Environment(AppStateManager.self) var appStateManager: AppStateManager?
  @Environment(SceneNavigationContext.self) var sceneContext: SceneNavigationContext?
  @Environment(\.webAuthenticationSession) var webAuthenticationSession
  @State var isSigningIn = false
  @State var isResettingServers = false
  @State var supportSheetRequest: ErrorSupportSheetRequest?
  let error: Error?
  let title: String?
  let action: String?
  let serverTarget: UserFacingError.ServerTarget?
  let messageOverride: String?
  let systemImage: String?
  let style: Style
  let supportCategory: DiagnosticProblemCategory?
  let allowsSupportReport: Bool?
  let retryAction: (() -> Void)?
  let signInAction: (() -> Void)?

  init(
    error: Error,
    title: String? = nil,
    action: String? = nil,
    serverTarget: UserFacingError.ServerTarget? = nil,
    style: Style = .fullScreen,
    supportCategory: DiagnosticProblemCategory? = nil,
    allowsSupportReport: Bool? = nil,
    retryAction: (() -> Void)? = nil,
    signInAction: (() -> Void)? = nil
  ) {
    self.error = error
    self.title = title
    self.action = action
    self.serverTarget = serverTarget
    self.messageOverride = nil
    self.systemImage = nil
    self.style = style
    self.supportCategory = supportCategory
    self.allowsSupportReport = allowsSupportReport
    self.retryAction = retryAction
    self.signInAction = signInAction
  }

  init(
    message: String,
    title: String? = nil,
    systemImage: String? = nil,
    style: Style = .compact,
    supportCategory: DiagnosticProblemCategory? = nil,
    allowsSupportReport: Bool? = nil,
    retryAction: (() -> Void)? = nil,
    signInAction: (() -> Void)? = nil
  ) {
    self.error = nil
    self.title = title
    self.action = nil
    self.serverTarget = nil
    self.messageOverride = message
    self.systemImage = systemImage
    self.style = style
    self.supportCategory = supportCategory
    self.allowsSupportReport = allowsSupportReport
    self.retryAction = retryAction
    self.signInAction = signInAction
  }

  var body: some View {
    contentBody
      .sheet(item: $supportSheetRequest) { request in
        request.makeSupportReportSheet(mlsRuntimeAllowed: isMLSRuntimeAllowed)
      }
  }

  @ViewBuilder
  private var contentBody: some View {
    switch style {
    case .fullScreen:
      screenBody
        .background(theme.surface(.canvas))
        .accessibilityElement(children: .contain)
    case .overlay:
      screenBody
        .accessibilityElement(children: .contain)
    case .compact:
      compactBody
    }
  }

  private var screenBody: some View {
    VStack(spacing: Space.lg) {
      // Only the buttons take touches, so the view can sit over a scrolling surface
      // without swallowing its gestures.
      VStack(spacing: Space.lg) {
        Image(systemName: resolvedSymbol)
          .catbirdSymbol(.hero)
          .foregroundStyle(theme.semantic(.warning))
          .accessibilityHidden(true)

        VStack(spacing: Space.sm) {
          Text(resolvedTitle)
            .appFont(AppTextRole.title3.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .accessibilityAddTraits(.isHeader)

          Text(resolvedDescription)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.secondary))
        }
        .multilineTextAlignment(.center)
      }
      .allowsHitTesting(false)

      actionStack
    }
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var compactBody: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdNotice(
        tone: .warning,
        title: compactTitle.map { Text($0) },
        message: Text(resolvedDescription),
        actionTitle: compactActionTitle.map { Text($0) },
        action: compactAction
      )
      if showsCustomServerRecovery {
        compactServerRecovery
      }
      if showsSupportReportButton {
        supportReportButton(size: .sm)
      }
    }
    .accessibilityElement(children: .contain)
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
      message: String(
        localized: "Please check your internet connection and try again.", comment: "Network error context message."),
      systemImage: "wifi.exclamationmark",
      style: .fullScreen,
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
  LoadingStateView(message: "Loading your timeline…")
}
