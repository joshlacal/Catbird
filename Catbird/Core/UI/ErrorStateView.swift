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

/// Reusable recovery action buttons for full-screen error and load-failure views.
struct ErrorRecoveryActionsView: View {
  @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var isSigningIn = false

  let error: Error
  let buttonSize: CatbirdButtonSize
  let retryAction: (() -> Void)?
  let signInAction: (() -> Void)?

  init(
    error: Error,
    buttonSize: CatbirdButtonSize = .lg,
    retryAction: (() -> Void)? = nil,
    signInAction: (() -> Void)? = nil
  ) {
    self.error = error
    self.buttonSize = buttonSize
    self.retryAction = retryAction
    self.signInAction = signInAction
  }

  private var actionMode: ErrorRecoveryActionMode {
    ErrorRecoveryActionMode.resolve(
      for: error,
      canSignIn: signInAction != nil || appStateManager != nil,
      hasRetry: retryAction != nil
    )
  }

  var body: some View {
    switch actionMode {
    case .signInAndRetry:
      VStack(spacing: Space.sm) {
        Button("Sign In Again") {
          performSignIn()
        }
        .disabled(isSigningIn)
        .buttonStyle(.catbird(.primary, size: buttonSize, isLoading: isSigningIn))

        if let retryAction {
          Button("Try Again") {
            retryAction()
          }
          .disabled(isSigningIn)
          .buttonStyle(.catbird(.tonal, size: buttonSize))
        }
      }
    case .signInOnly:
      Button("Sign In Again") {
        performSignIn()
      }
      .disabled(isSigningIn)
      .buttonStyle(.catbird(.primary, size: buttonSize, isLoading: isSigningIn))
    case .retryOnly:
      if let retryAction {
        Button("Try Again") {
          retryAction()
        }
        .buttonStyle(.catbird(.primary, size: buttonSize))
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
}

/// Standardized error state view for consistent error handling across the app.
struct ErrorStateView: View {
  @Environment(\.catbirdTheme) private var theme
  let error: Error
  let context: String
  let retryAction: (() -> Void)?
  let signInAction: (() -> Void)?

  init(
    error: Error,
    context: String = "",
    retryAction: (() -> Void)? = nil,
    signInAction: (() -> Void)? = nil
  ) {
    self.error = error
    self.context = context
    self.retryAction = retryAction
    self.signInAction = signInAction
  }

  var body: some View {
    VStack(spacing: Space.lg) {
      Image(systemName: "exclamationmark.triangle.fill")
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.semantic(.warning))
        .accessibilityHidden(true)

      Text("Something went wrong")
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

        Text(UserFacingError.recoveryExplanation(for: error))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.lg)
      }

      ErrorRecoveryActionsView(
        error: error,
        retryAction: retryAction,
        signInAction: signInAction
      )
    }
    .padding(Space.xxl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.canvas))
    .accessibilityElement(children: .contain)
  }
}

/// Content unavailable view for empty states.
struct ContentUnavailableStateView: View {
  // MARK: - Properties
  @Environment(\.catbirdTheme) private var theme

  let title: String
  let description: String?
  let systemImage: String
  let iconTint: Color?
  let showsBackground: Bool
  let actionTitle: String?
  let action: (() -> Void)?

  // MARK: - Initialization

  init(
    title: String,
    description: String? = nil,
    systemImage: String,
    iconTint: Color? = nil,
    showsBackground: Bool = true,
    actionTitle: String? = nil,
    action: (() -> Void)? = nil
  ) {
    self.title = title
    self.description = description
    self.systemImage = systemImage
    self.iconTint = iconTint
    self.showsBackground = showsBackground
    self.actionTitle = actionTitle
    self.action = action
  }

  // MARK: - Body

  var body: some View {
    VStack(spacing: Space.xl) {
      Image(systemName: systemImage)
        .appFont(size: AvatarSize.xl, weight: .medium, relativeTo: .largeTitle)
        .foregroundStyle(iconTint ?? theme.text(.secondary))
        .accessibilityHidden(true)

      VStack(spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.title2)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)

        if let description, !description.isEmpty {
          Text(description)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.secondary))
            .multilineTextAlignment(.center)
            .lineLimit(nil)
        }
      }

      if let actionTitle, let action {
        Button(actionTitle) {
          action()
        }
        .buttonStyle(.catbird(.primary, size: .lg))
      }
    }
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      if showsBackground {
        theme.surface(.canvas)
      }
    }
    .accessibilityElement(children: .contain)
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

extension ContentUnavailableStateView {
  /// Create an empty feed state view
  static func emptyFeed(feedName: String = "feed", onRefresh: (() -> Void)? = nil, onExplore: (() -> Void)? = nil) -> ContentUnavailableStateView {
    // Uncached feeds and lists fall back to "Feed: <record key>" / "List: <record key>",
    // which must never reach the title.
    let hasName = !feedName.isEmpty
      && feedName.lowercased() != "feed"
      && !feedName.hasPrefix("Feed: ")
      && !feedName.hasPrefix("List: ")
    let title = hasName
      ? String(localized: "No Posts in \(feedName)", comment: "Empty state title for a named feed — variable is feed name.")
      : String(localized: "No Posts Yet", comment: "Empty state title when a feed has no posts.")
    if let onExplore {
      return ContentUnavailableStateView(
        title: title,
        description: String(localized: "This feed doesn’t have any posts yet. Try refreshing, or explore other feeds to discover new posts.", comment: "Empty feed state description with explore option."),
        systemImage: "tray",
        actionTitle: String(localized: "Explore Feeds", comment: "Button to browse feeds from empty feed state.")
      ) {
        onExplore()
      }
    } else if let onRefresh {
      return ContentUnavailableStateView(
        title: title,
        description: String(localized: "This feed doesn’t have any posts yet. Pull down to refresh or try again later.", comment: "Empty feed state description with refresh option."),
        systemImage: "tray",
        actionTitle: String(localized: "Refresh", comment: "Button to refresh an empty feed.")
      ) {
        onRefresh()
      }
    } else {
      return ContentUnavailableStateView(
        title: title,
        description: String(localized: "This feed doesn’t have any posts yet. Check back later for new posts.", comment: "Empty feed state description."),
        systemImage: "tray"
      )
    }
  }

  /// Create an empty following feed state view
  @ViewBuilder
  static func emptyFollowingFeed(onDiscover: @escaping () -> Void) -> some View {
    CatbirdEmptyState(
      "Start Your Timeline",
      message: "Follow a few people and their posts will gather here.",
      mood: .curious
    ) {
      Button("Discover People", action: onDiscover)
        .buttonStyle(.catbird(.primary, size: .md))
    }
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
  ErrorStateView(
    error: NetworkError.connectionFailed,
    context: "Unable to load your feed."
  ) { logger.debug("Retry tapped") }
}

#Preview("Content Unavailable") {
  ContentUnavailableStateView(
    title: "No Posts Yet",
    description: "When you follow people, their posts will appear here.",
    systemImage: "tray",
    actionTitle: "Find People to Follow"
  ) { logger.debug("Action tapped") }
}

#Preview("Loading State") {
  LoadingStateView(message: "Loading your timeline...")
}
