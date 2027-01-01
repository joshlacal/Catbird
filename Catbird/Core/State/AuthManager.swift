import AuthenticationServices
import CatbirdMLSCore
import Foundation
import LocalAuthentication
import OSLog
import SwiftUI

#if DEBUG
  @_spi(Fixtures) import Petrel
#else
  import Petrel
#endif

/// Represents the current state of authentication
enum AuthState: Equatable {
  case initializing
  case unauthenticated
  case authenticating(progress: AuthProgress)
  case authenticated(userDID: String)
  case error(message: String)

  /// Finite case label for safe, content-free logging
  var caseLabel: String {
    switch self {
    case .initializing: return "initializing"
    case .unauthenticated: return "unauthenticated"
    case .authenticating: return "authenticating"
    case .authenticated: return "authenticated"
    case .error: return "error"
    }
  }
  /// Helper computed property to easily check if authenticated
  var isAuthenticated: Bool {
    if case .authenticated = self {
      return true
    }
    return false
  }

  /// Helper computed property to check if currently authenticating
  var isAuthenticating: Bool {
    if case .authenticating = self {
      return true
    }
    return false
  }

  /// Get the user DID if available
  var userDID: String? {
    if case .authenticated(let did) = self {
      return did
    }
    return nil
  }

  // Basic error description
  var errorMessage: String? {
    if case .error(let message) = self {
      return message
    }
    return nil
  }

  /// Get the current authentication progress if authenticating
  var authProgress: AuthProgress? {
    if case .authenticating(let progress) = self {
      return progress
    }
    return nil
  }
}

/// Detailed authentication progress states
enum AuthProgress: Equatable, Sendable {
  case initializingClient
  case resolvingHandle(handle: String)
  case fetchingMetadata(url: String)
  case generatingAuthURL
  case openingBrowser
  case waitingForCallback
  case exchangingTokens
  case creatingSession
  case finalizing
  case retrying(step: String, attempt: Int, maxAttempts: Int)

  /// User-friendly description of the current progress
  var userDescription: String {
    switch self {
    case .initializingClient:
      return "Getting ready to sign in"
    case .resolvingHandle(let handle):
      return "Looking up @\(handle)"
    case .fetchingMetadata(let url):
      let domain = URL(string: url)?.host ?? url
      return "Connecting to \(domain)"
    case .generatingAuthURL:
      return "Preparing a secure sign-in page"
    case .openingBrowser:
      return "Opening a secure sign-in page"
    case .waitingForCallback:
      return "Waiting for you to finish signing in"
    case .exchangingTokens:
      return "Finishing sign-in"
    case .creatingSession:
      return "Setting up your account"
    case .finalizing:
      return "Almost done"
    case .retrying(_, let attempt, let maxAttempts):
      return "Trying again (attempt \(attempt) of \(maxAttempts))"
    }
  }

  /// Technical description for debugging
  var technicalDescription: String {
    switch self {
    case .initializingClient:
      return "Creating ATProtoClient instance"
    case .resolvingHandle(let handle):
      return "Resolving \(handle) to DID via .well-known/atproto_did"
    case .fetchingMetadata(let url):
      return "Fetching OAuth metadata from \(url)"
    case .generatingAuthURL:
      return "Generating PKCE parameters and authorization URL"
    case .openingBrowser:
      return "Launching ASWebAuthenticationSession"
    case .waitingForCallback:
      return "Waiting for OAuth callback with authorization code"
    case .exchangingTokens:
      return "Exchanging authorization code for access tokens"
    case .creatingSession:
      return "Creating authenticated session and storing tokens"
    case .finalizing:
      return "Completing authentication setup"
    case .retrying(let step, let attempt, let maxAttempts):
      return "Retrying failed step: \(step) (attempt \(attempt) of \(maxAttempts))"
    }
  }
}
/// Finite set of content-free log events for AuthenticationManager.
/// Guarantees at compile time that no DID, handle, URL, reason, token, or error text is emitted in auth logs.
public enum AuthLogEvent: Sendable, Equatable {
  case initialized
  case stateUpdated
  case autoLogoutDuplicateTrigger
  case autoLogoutDeferredDuringSwitch
  case autoLogoutIgnoredInactiveAccount
  case accountProfilesRefreshFailed
  case autoLogoutTriggered
  case autoLogoutExpiredAccountStored
  case autoLogoutSkipAlertReauth
  case expiredAccountReauthMissingInfo
  case expiredAccountReauthMissingHandle
  case expiredAccountOAuthStarted
  case invalidDIDEncountered
  case systemInitializing
  case clientInitializing
  case clientCreated
  case clientCreationFailed
  case clientExists
  case checkingAuthState
  case checkAuthStateCancelled
  case authStateCheckAuthenticated
  case authStateCheckFailed
  case noValidSessionFound
  case tokenRefreshAttempt
  case tokenRefreshSuccessful
  case tokenRefreshReturnedFalse
  case tokenRefreshFailed
  case tokenRefreshAuthErrorDetected
  case tokenRefreshNetworkErrorRetrying
  case tokenRefreshExhausted
  case candidateAccountFound
  case candidateAccountMissing
  case expiredAccountInfoPrepared
  case sessionExpiredPromptingReauth
  case oauthFlowStarted
  case oauthFlowAttempt
  case oauthURLGenerated
  case oauthFlowAttemptFailed
  case oauthFlowNetworkErrorRetrying
  case oauthFlowFailed
  case e2ePasswordLoginStarted
  case e2eKeychainCleared
  case e2eClientCreated
  case e2eClientCreationFailed
  case e2ePasswordLoginAttempt
  case e2ePasswordLoginSuccess
  case e2ePasswordLoginFailed
  case e2eKeychainDeletedItem
  case e2eKeychainNoItems
  case e2eKeychainQueryFailed
  case callbackProcessingStarted
  case callbackURLDetails
  case callbackStateVerified
  case callbackUnexpectedState
  case callbackClientUnavailable
  case callbackClientAvailable
  case callbackTokenExchangeStarted
  case callbackTokenExchangeCompleted
  case callbackImmediateAPISuccess
  case callbackImmediateAPIFailed
  case callbackSessionInvalid
  case callbackSessionValid
  case callbackDIDResolved
  case callbackHandleResolved
  case callbackConnectivityCheckSuccess
  case callbackConnectivityCheckFailed
  case callbackCompleted
  case callbackFailed
  case gatewayCallbackProcessingStarted
  case gatewayCallbackClientInitializing
  case gatewayCallbackClientUnavailable
  case gatewayCallbackCompleted
  case gatewayCallbackFailed
  case logoutStarted
  case logoutSuccessful
  case logoutFailed
  case manualLogoutStateCleared
  case invalidHandleIgnored
  case accountOrderUpdated
  case profileDataCached
  case accountRemovalStarted
  case accountRemovalSuccessful
  case accountRemovalFailed
  case accountsListed
  case clientRecreatedForAccountOps
  case accountSwitchStarted
  case accountSwitchAlreadyInProgress
  case accountSwitchClientInitializing
  case accountSwitchClientUnavailable
  case accountSwitchAlreadyActive
  case accountSwitchProceeding
  case accountSwitchMLSCleanupStarted
  case accountSwitchMLSContextClosed
  case accountSwitchMLSCoreShutdownSuccess
  case accountSwitchMLSCoreShutdownWarning
  case accountSwitchMLSCoreShutdownTimeout
  case accountSwitchMLSCoreShutdownFailed
  case accountSwitchMLSCleanupTimedOut
  case accountSwitchDatabasePrewarmed
  case accountSwitchDatabasePrewarmFailed
  case accountSwitchClientSwitchCalled
  case accountSwitchClientSwitchCompleted
  case accountSwitchSessionInvalid
  case accountSwitchSessionValid
  case accountSwitchResolvedDIDMismatch
  case accountSwitchSuccessful
  case accountSwitchFailed
  case accountSwitchCompleted
  case addAccountStarted
  case addAccountOAuthURLGenerated
  case addAccountFailed
  case biometricAuthAvailable
  case biometricAuthNotAvailable
  case biometricAuthEnabled
  case biometricAuthEnableFailed
  case biometricAuthDisabled
  case biometricAuthSuccess
  case biometricAuthFailed
  case biometricAuthCancelled
  case biometricAuthFallback
  case biometricAuthNotEnrolled
  case biometricAuthLockout
  case biometricAuthError
  case networkRecoveryAttemptStarted
  case networkRecoveryClientUnavailable
  case networkRecoverySuccessful
  case networkRecoveryFailed
  case authenticationRequiredReceived
  case authenticationRequiredDuplicateTrigger
  case authenticationRequiredSkipAlert
  case catastrophicAuthFailure
  case catastrophicDuplicateTrigger
  case catastrophicSkipAlert
  case circuitBreakerOpen

  public var staticCode: String {
    switch self {
    case .initialized: "AUTH_INITIALIZED"
    case .stateUpdated: "AUTH_STATE_UPDATED"
    case .autoLogoutDuplicateTrigger: "AUTH_AUTO_LOGOUT_DUPLICATE_TRIGGER"
    case .autoLogoutDeferredDuringSwitch: "AUTH_AUTO_LOGOUT_DEFERRED_DURING_SWITCH"
    case .autoLogoutIgnoredInactiveAccount: "AUTH_AUTO_LOGOUT_IGNORED_INACTIVE_ACCOUNT"
    case .accountProfilesRefreshFailed: "AUTH_ACCOUNT_PROFILES_REFRESH_FAILED"
    case .autoLogoutTriggered: "AUTH_AUTO_LOGOUT_TRIGGERED"
    case .autoLogoutExpiredAccountStored: "AUTH_AUTO_LOGOUT_EXPIRED_ACCOUNT_STORED"
    case .autoLogoutSkipAlertReauth: "AUTH_AUTO_LOGOUT_SKIP_ALERT_REAUTH"
    case .expiredAccountReauthMissingInfo: "AUTH_REAUTH_MISSING_EXPIRED_ACCOUNT"
    case .expiredAccountReauthMissingHandle: "AUTH_REAUTH_MISSING_HANDLE"
    case .expiredAccountOAuthStarted: "AUTH_REAUTH_OAUTH_STARTED"
    case .invalidDIDEncountered: "AUTH_INVALID_DID"
    case .systemInitializing: "AUTH_SYSTEM_INITIALIZING"
    case .clientInitializing: "AUTH_CLIENT_INITIALIZING"
    case .clientCreated: "AUTH_CLIENT_CREATED"
    case .clientCreationFailed: "AUTH_CLIENT_CREATION_FAILED"
    case .clientExists: "AUTH_CLIENT_EXISTS"
    case .checkingAuthState: "AUTH_CHECKING_STATE"
    case .checkAuthStateCancelled: "AUTH_CHECK_STATE_CANCELLED"
    case .authStateCheckAuthenticated: "AUTH_CHECK_STATE_AUTHENTICATED"
    case .authStateCheckFailed: "AUTH_CHECK_STATE_FAILED"
    case .noValidSessionFound: "AUTH_NO_VALID_SESSION"
    case .tokenRefreshAttempt: "AUTH_TOKEN_REFRESH_ATTEMPT"
    case .tokenRefreshSuccessful: "AUTH_TOKEN_REFRESH_SUCCESSFUL"
    case .tokenRefreshReturnedFalse: "AUTH_TOKEN_REFRESH_RETURNED_FALSE"
    case .tokenRefreshFailed: "AUTH_TOKEN_REFRESH_FAILED"
    case .tokenRefreshAuthErrorDetected: "AUTH_TOKEN_REFRESH_AUTH_ERROR"
    case .tokenRefreshNetworkErrorRetrying: "AUTH_TOKEN_REFRESH_RETRYING"
    case .tokenRefreshExhausted: "AUTH_TOKEN_REFRESH_EXHAUSTED"
    case .candidateAccountFound: "AUTH_CANDIDATE_ACCOUNT_FOUND"
    case .candidateAccountMissing: "AUTH_CANDIDATE_ACCOUNT_MISSING"
    case .expiredAccountInfoPrepared: "AUTH_EXPIRED_ACCOUNT_PREPARED"
    case .sessionExpiredPromptingReauth: "AUTH_SESSION_EXPIRED_PROMPTING_REAUTH"
    case .oauthFlowStarted: "AUTH_OAUTH_FLOW_STARTED"
    case .oauthFlowAttempt: "AUTH_OAUTH_FLOW_ATTEMPT"
    case .oauthURLGenerated: "AUTH_OAUTH_URL_GENERATED"
    case .oauthFlowAttemptFailed: "AUTH_OAUTH_FLOW_ATTEMPT_FAILED"
    case .oauthFlowNetworkErrorRetrying: "AUTH_OAUTH_FLOW_RETRYING"
    case .oauthFlowFailed: "AUTH_OAUTH_FLOW_FAILED"
    case .e2ePasswordLoginStarted: "AUTH_E2E_LOGIN_STARTED"
    case .e2eKeychainCleared: "AUTH_E2E_KEYCHAIN_CLEARED"
    case .e2eClientCreated: "AUTH_E2E_CLIENT_CREATED"
    case .e2eClientCreationFailed: "AUTH_E2E_CLIENT_CREATION_FAILED"
    case .e2ePasswordLoginAttempt: "AUTH_E2E_LOGIN_ATTEMPT"
    case .e2ePasswordLoginSuccess: "AUTH_E2E_LOGIN_SUCCESS"
    case .e2ePasswordLoginFailed: "AUTH_E2E_LOGIN_FAILED"
    case .e2eKeychainDeletedItem: "AUTH_E2E_KEYCHAIN_DELETED_ITEM"
    case .e2eKeychainNoItems: "AUTH_E2E_KEYCHAIN_NO_ITEMS"
    case .e2eKeychainQueryFailed: "AUTH_E2E_KEYCHAIN_QUERY_FAILED"
    case .callbackProcessingStarted: "AUTH_CALLBACK_PROCESSING_STARTED"
    case .callbackURLDetails: "AUTH_CALLBACK_URL_DETAILS"
    case .callbackStateVerified: "AUTH_CALLBACK_STATE_VERIFIED"
    case .callbackUnexpectedState: "AUTH_CALLBACK_UNEXPECTED_STATE"
    case .callbackClientUnavailable: "AUTH_CALLBACK_CLIENT_UNAVAILABLE"
    case .callbackClientAvailable: "AUTH_CALLBACK_CLIENT_AVAILABLE"
    case .callbackTokenExchangeStarted: "AUTH_CALLBACK_TOKEN_EXCHANGE_STARTED"
    case .callbackTokenExchangeCompleted: "AUTH_CALLBACK_TOKEN_EXCHANGE_COMPLETED"
    case .callbackImmediateAPISuccess: "AUTH_CALLBACK_IMMEDIATE_API_SUCCESS"
    case .callbackImmediateAPIFailed: "AUTH_CALLBACK_IMMEDIATE_API_FAILED"
    case .callbackSessionInvalid: "AUTH_CALLBACK_SESSION_INVALID"
    case .callbackSessionValid: "AUTH_CALLBACK_SESSION_VALID"
    case .callbackDIDResolved: "AUTH_CALLBACK_DID_RESOLVED"
    case .callbackHandleResolved: "AUTH_CALLBACK_HANDLE_RESOLVED"
    case .callbackConnectivityCheckSuccess: "AUTH_CALLBACK_CONNECTIVITY_SUCCESS"
    case .callbackConnectivityCheckFailed: "AUTH_CALLBACK_CONNECTIVITY_FAILED"
    case .callbackCompleted: "AUTH_CALLBACK_COMPLETED"
    case .callbackFailed: "AUTH_CALLBACK_FAILED"
    case .gatewayCallbackProcessingStarted: "AUTH_GATEWAY_CALLBACK_STARTED"
    case .gatewayCallbackClientInitializing: "AUTH_GATEWAY_CALLBACK_CLIENT_INITIALIZING"
    case .gatewayCallbackClientUnavailable: "AUTH_GATEWAY_CALLBACK_CLIENT_UNAVAILABLE"
    case .gatewayCallbackCompleted: "AUTH_GATEWAY_CALLBACK_COMPLETED"
    case .gatewayCallbackFailed: "AUTH_GATEWAY_CALLBACK_FAILED"
    case .logoutStarted: "AUTH_LOGOUT_STARTED"
    case .logoutSuccessful: "AUTH_LOGOUT_SUCCESSFUL"
    case .logoutFailed: "AUTH_LOGOUT_FAILED"
    case .manualLogoutStateCleared: "AUTH_MANUAL_LOGOUT_STATE_CLEARED"
    case .invalidHandleIgnored: "AUTH_INVALID_HANDLE_IGNORED"
    case .accountOrderUpdated: "AUTH_ACCOUNT_ORDER_UPDATED"
    case .profileDataCached: "AUTH_PROFILE_DATA_CACHED"
    case .accountRemovalStarted: "AUTH_ACCOUNT_REMOVAL_STARTED"
    case .accountRemovalSuccessful: "AUTH_ACCOUNT_REMOVAL_SUCCESSFUL"
    case .accountRemovalFailed: "AUTH_ACCOUNT_REMOVAL_FAILED"
    case .accountsListed: "AUTH_ACCOUNTS_LISTED"
    case .clientRecreatedForAccountOps: "AUTH_CLIENT_RECREATED_FOR_ACCOUNT_OPS"
    case .accountSwitchStarted: "AUTH_SWITCH_STARTED"
    case .accountSwitchAlreadyInProgress: "AUTH_SWITCH_ALREADY_IN_PROGRESS"
    case .accountSwitchClientInitializing: "AUTH_SWITCH_CLIENT_INITIALIZING"
    case .accountSwitchClientUnavailable: "AUTH_SWITCH_CLIENT_UNAVAILABLE"
    case .accountSwitchAlreadyActive: "AUTH_SWITCH_ALREADY_ACTIVE"
    case .accountSwitchProceeding: "AUTH_SWITCH_PROCEEDING"
    case .accountSwitchMLSCleanupStarted: "AUTH_SWITCH_MLS_CLEANUP_STARTED"
    case .accountSwitchMLSContextClosed: "AUTH_SWITCH_MLS_CONTEXT_CLOSED"
    case .accountSwitchMLSCoreShutdownSuccess: "AUTH_SWITCH_MLS_CORE_SHUTDOWN_SUCCESS"
    case .accountSwitchMLSCoreShutdownWarning: "AUTH_SWITCH_MLS_CORE_SHUTDOWN_WARNING"
    case .accountSwitchMLSCoreShutdownTimeout: "AUTH_SWITCH_MLS_CORE_SHUTDOWN_TIMEOUT"
    case .accountSwitchMLSCoreShutdownFailed: "AUTH_SWITCH_MLS_CORE_SHUTDOWN_FAILED"
    case .accountSwitchMLSCleanupTimedOut: "AUTH_SWITCH_MLS_CLEANUP_TIMED_OUT"
    case .accountSwitchDatabasePrewarmed: "AUTH_SWITCH_DB_PREWARMED"
    case .accountSwitchDatabasePrewarmFailed: "AUTH_SWITCH_DB_PREWARM_FAILED"
    case .accountSwitchClientSwitchCalled: "AUTH_SWITCH_CLIENT_SWITCH_CALLED"
    case .accountSwitchClientSwitchCompleted: "AUTH_SWITCH_CLIENT_SWITCH_COMPLETED"
    case .accountSwitchSessionInvalid: "AUTH_SWITCH_SESSION_INVALID"
    case .accountSwitchSessionValid: "AUTH_SWITCH_SESSION_VALID"
    case .accountSwitchResolvedDIDMismatch: "AUTH_SWITCH_RESOLVED_DID_MISMATCH"
    case .accountSwitchSuccessful: "AUTH_SWITCH_SUCCESSFUL"
    case .accountSwitchFailed: "AUTH_SWITCH_FAILED"
    case .accountSwitchCompleted: "AUTH_SWITCH_COMPLETED"
    case .addAccountStarted: "AUTH_ADD_ACCOUNT_STARTED"
    case .addAccountOAuthURLGenerated: "AUTH_ADD_ACCOUNT_OAUTH_URL_GENERATED"
    case .addAccountFailed: "AUTH_ADD_ACCOUNT_FAILED"
    case .biometricAuthAvailable: "AUTH_BIOMETRIC_AVAILABLE"
    case .biometricAuthNotAvailable: "AUTH_BIOMETRIC_NOT_AVAILABLE"
    case .biometricAuthEnabled: "AUTH_BIOMETRIC_ENABLED"
    case .biometricAuthEnableFailed: "AUTH_BIOMETRIC_ENABLE_FAILED"
    case .biometricAuthDisabled: "AUTH_BIOMETRIC_DISABLED"
    case .biometricAuthSuccess: "AUTH_BIOMETRIC_SUCCESS"
    case .biometricAuthFailed: "AUTH_BIOMETRIC_FAILED"
    case .biometricAuthCancelled: "AUTH_BIOMETRIC_CANCELLED"
    case .biometricAuthFallback: "AUTH_BIOMETRIC_FALLBACK"
    case .biometricAuthNotEnrolled: "AUTH_BIOMETRIC_NOT_ENROLLED"
    case .biometricAuthLockout: "AUTH_BIOMETRIC_LOCKOUT"
    case .biometricAuthError: "AUTH_BIOMETRIC_ERROR"
    case .networkRecoveryAttemptStarted: "AUTH_NETWORK_RECOVERY_STARTED"
    case .networkRecoveryClientUnavailable: "AUTH_NETWORK_RECOVERY_CLIENT_UNAVAILABLE"
    case .networkRecoverySuccessful: "AUTH_NETWORK_RECOVERY_SUCCESSFUL"
    case .networkRecoveryFailed: "AUTH_NETWORK_RECOVERY_FAILED"
    case .authenticationRequiredReceived: "AUTH_AUTHENTICATION_REQUIRED_RECEIVED"
    case .authenticationRequiredDuplicateTrigger: "AUTH_AUTHENTICATION_REQUIRED_DUPLICATE"
    case .authenticationRequiredSkipAlert: "AUTH_AUTHENTICATION_REQUIRED_SKIP_ALERT"
    case .catastrophicAuthFailure: "AUTH_CATASTROPHIC_FAILURE"
    case .catastrophicDuplicateTrigger: "AUTH_CATASTROPHIC_DUPLICATE"
    case .catastrophicSkipAlert: "AUTH_CATASTROPHIC_SKIP_ALERT"
    case .circuitBreakerOpen: "AUTH_CIRCUIT_BREAKER_OPEN"
    }
  }
}

/// Log handler interface for AuthenticationManager
public protocol AuthLogHandler: Sendable {
  func log(level: OSLogType, event: AuthLogEvent)
}

/// Default production log handler that logs content-free static codes to OSLog
public struct DefaultAuthLogHandler: AuthLogHandler {
  private let osLogger: Logger

  public init(osLogger: Logger = Logger(subsystem: "blue.catbird", category: "Authentication")) {
    self.osLogger = osLogger
  }

  public func log(level: OSLogType, event: AuthLogEvent) {
    let code = event.staticCode
    switch level {
    case .debug:
      osLogger.debug("\(code)")
    case .info:
      osLogger.info("\(code)")
    case .error:
      osLogger.error("\(code)")
    case .fault:
      osLogger.fault("\(code)")
    default:
      osLogger.log("\(code)")
    }
    AuthenticationManager.capturedLogHook?(code)
  }
}

/// Logger wrapper for AuthenticationManager accepting only finite AuthLogEvent cases
struct AuthLogger: Sendable {
  let handler: any AuthLogHandler
  private let osLogger = Logger(subsystem: "blue.catbird", category: "Authentication")

  init(handler: any AuthLogHandler = DefaultAuthLogHandler()) {
    self.handler = handler
  }

  func debug(_ event: AuthLogEvent) {
    handler.log(level: .debug, event: event)
  }

  func info(_ event: AuthLogEvent) {
    handler.log(level: .info, event: event)
  }

  func warning(_ event: AuthLogEvent) {
    handler.log(level: .default, event: event)
  }

  func error(_ event: AuthLogEvent) {
    handler.log(level: .error, event: event)
  }

  func critical(_ event: AuthLogEvent) {
    handler.log(level: .fault, event: event)
  }

  func debug(_ message: String) {
    osLogger.debug("\(message)")
  }

  func info(_ message: String) {
    osLogger.info("\(message)")
  }

  func warning(_ message: String) {
    osLogger.warning("\(message)")
  }

  func error(_ message: String) {
    osLogger.error("\(message)")
  }

  func critical(_ message: String) {
    osLogger.fault("\(message)")
  }
}

/// Injectable dependency overrides for AuthenticationManager unit testing.
public struct AuthenticationDependencyOverrides: Sendable {
  public var startOAuth: (@Sendable (ATProtoClient, String, String?, String?) async throws -> URL)?
  public var startSignUp: (@Sendable (ATProtoClient, URL) async throws -> URL)?
  public var handleOAuthCallback: (@Sendable (ATProtoClient, URL) async throws -> Void)?
  public var switchAccount: (@Sendable (ATProtoClient, String) async throws -> Void)?
  public var logoutAccount: (@Sendable (ATProtoClient, String) async throws -> Void)?
  public var logoutCurrentAccount: (@Sendable (ATProtoClient) async throws -> Void)?
  /// Receives the diagnostic for a failed gateway sign-in callback in place of telemetry.
  var reportGatewaySignInFailure: (@Sendable (GatewaySignInFailureClass) -> Void)?

  public init(
    startOAuth: (@Sendable (ATProtoClient, String, String?, String?) async throws -> URL)? = nil,
    startSignUp: (@Sendable (ATProtoClient, URL) async throws -> URL)? = nil,
    handleOAuthCallback: (@Sendable (ATProtoClient, URL) async throws -> Void)? = nil,
    switchAccount: (@Sendable (ATProtoClient, String) async throws -> Void)? = nil,
    logoutAccount: (@Sendable (ATProtoClient, String) async throws -> Void)? = nil,
    logoutCurrentAccount: (@Sendable (ATProtoClient) async throws -> Void)? = nil
  ) {
    self.startOAuth = startOAuth
    self.startSignUp = startSignUp
    self.handleOAuthCallback = handleOAuthCallback
    self.switchAccount = switchAccount
    self.logoutAccount = logoutAccount
    self.logoutCurrentAccount = logoutCurrentAccount
  }
}

/// Handles all authentication-related operations with a clean state machine approach
@Observable
final class AuthenticationManager: AuthProgressDelegate {
  static let gatewayURL = CatbirdGatewayConfiguration.current.origin

  // MARK: - Properties
  /// Optional capture hook for privacy testing of auth logs.
  /// When non-nil, every message logged by AuthenticationManager is forwarded to this closure.
  nonisolated(unsafe) static var capturedLogHook: (@Sendable (String) -> Void)?

  fileprivate let logger: AuthLogger
  @ObservationIgnored
  private let dependencyOverrides: AuthenticationDependencyOverrides
  // Authentication timeout configuration
  private let authenticationTimeout: TimeInterval = 60.0  // 60 seconds
  private let networkTimeout: TimeInterval = 30.0  // 30 seconds for individual network calls

  // Current authentication state - the source of truth
  private(set) var state: AuthState = .initializing

  // UI continuity across async SDK validation, including same-DID credential replacement.
  @ObservationIgnored
  @MainActor private var authSessionRevision: UInt64 = 0

  // Handle storage for multi-account support
  private let handleStorageKey = "catbird_account_handles"
  private let accountOrderKey = "catbird_account_order"
  private let userDefaults: UserDefaults
  // State change handling: one stream per subscriber (see AuthStateBroadcast)
  @ObservationIgnored
  private let stateBroadcast = AuthStateBroadcast()

  deinit {
    stateBroadcast.finishAll()
  }
  // The ATProtoClient used for authentication and API calls
  private(set) var client: ATProtoClient?

  // Track current authentication task for cancellation
  @ObservationIgnored
  private var currentAuthTask: Task<Void, Never>?

  // Flag to indicate if authentication was cancelled by user
  @ObservationIgnored
  private var isAuthenticationCancelled = false

  // Tracks whether an explicit OAuth login, re-auth, add-account, or sign-up flow is awaiting a callback
  @ObservationIgnored
  @MainActor private var hasActiveOAuthFlow = false

  // User information
  private(set) var handle: String?

  // Alert to surface critical auth transitions (e.g., auto-logout)
  struct AuthAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
  }
  var pendingAuthAlert: AuthAlert?

  // Available accounts
  var availableAccounts: [AccountInfo] = []
  var isSwitchingAccount = false

  // Track expired account for automatic re-authentication
  private(set) var expiredAccountInfo: AccountInfo?

  /// True when we can present the account switcher instead of forcing the login flow.
  var hasRegisteredAccounts: Bool {
    if !availableAccounts.isEmpty {
      return true
    }

    return !getStoredHandles().isEmpty
  }

  /// Every account stored on this device, signed in or not: the listed accounts, plus stored
  /// handles the list has not picked up yet (it stays empty until its first refresh).
  var registeredAccountDIDs: [String] {
    var dids = availableAccounts.map(\.did)
    for did in getStoredHandles().keys.sorted() where !dids.contains(did) {
      dids.append(did)
    }
    return dids
  }

  // Biometric hardware, for labels and settings visibility. Whether App Lock is on, and
  // whether the app is locked, belongs to AppStateManager.appLock (AppLockCoordinator).
  private(set) var biometricType: LABiometryType = .none
  private(set) var lastBiometricError: LAError?

  // OAuth configuration (centralized in CatbirdOAuthScopes; Spaces & Labyrinth scopes are requested progressively when opted in)
  internal let oauthConfig = CatbirdOAuthScopes.makeConfiguration()

  // MARK: - Progressive Gateway Permissions

  /// Continuity snapshot capturing authentication identity and context before and across upgrade steps.
  private struct GatewayPermissionContinuitySnapshot {
    let did: String
    let client: ATProtoClient
    let appState: AppState?
    let appStateUserDID: String?
  }

  /// Struct representing an in-flight gateway permission upgrade request.
  private struct InFlightPermissionRequest {
    let id: UUID
    let permission: GatewayPermission
    let did: String
    let task: Task<Void, Error>
  }

  /// Thread-safe cancellation-aware waiter that awaits a shared Task without cancelling it upon waiter cancellation.
  private final class CoalescedPermissionWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var isResolved = false

    func wait(for task: Task<Void, Error>) async throws {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
          self.lock.lock()
          if Task.isCancelled || self.isResolved {
            self.isResolved = true
            self.lock.unlock()
            continuation.resume(throwing: GatewayPermissionError.cancelled)
            return
          }
          self.continuation = continuation
          self.lock.unlock()

          Task {
            do {
              try await task.value
              self.resolve(with: .success(()))
            } catch {
              self.resolve(with: .failure(error))
            }
          }
        }
      } onCancel: {
        self.resolve(with: .failure(GatewayPermissionError.cancelled))
      }
    }

    private func resolve(with result: Result<Void, Error>) {
      lock.lock()
      guard !isResolved else {
        lock.unlock()
        return
      }
      isResolved = true
      let cont = continuation
      continuation = nil
      lock.unlock()
      if let cont {
        switch result {
        case .success:
          cont.resume()
        case .failure(let error):
          cont.resume(throwing: error)
        }
      }
    }
  }

  @ObservationIgnored
  private var inFlightPermission: InFlightPermissionRequest?

  /// An in-flight upgrade that asks for several scopes in one consent (encrypted chat).
  private struct ScopeSetUpgrade {
    let did: String
    let scopes: Set<String>
    let task: Task<Set<String>, Error>
  }

  @ObservationIgnored
  private var inFlightScopeSetUpgrade: ScopeSetUpgrade?

  // Internal test / dependency injection hooks
  @ObservationIgnored
  var fetchGrantedScopesHook: ((_ did: String?) async throws -> Set<String>)?
  @ObservationIgnored
  var startGatewayScopeUpgradeHook:
    ((_ requesting: Set<String>, _ expectedDID: String, _ callbackURL: URL) async throws -> URL)?
  @ObservationIgnored
  var completeGatewayScopeUpgradeHook: ((_ callbackURL: URL, _ expectedDID: String) async throws -> Set<String>)?

  // MARK: - Debounce Flag for Auth Expiration

  /// Prevents multiple simultaneous auth expiration handlers from triggering.
  /// When true, additional calls to handleAutoLogoutFromPetrel are ignored until
  /// re-authentication completes or is cancelled.
  private var isHandlingAuthExpiration = false

  /// Fast-fail flag set immediately on 401 detection to short-circuit pending requests.
  /// This prevents "401 storms" where hundreds of requests fail before transitioning to login.
  /// Network clients can check this flag to fast-fail rather than making doomed requests.
  private(set) var isAuthInvalid: Bool = false

  // Default service DIDs for a new client. A signed-in account's saved DIDs replace them.
  var customAppViewDID: String = "did:web:api.bsky.app#bsky_appview"
  var customChatDID: String = "did:web:api.bsky.chat#bsky_chat"

  /// AppView and chat service DIDs chosen on the sign-in screen.
  struct SignInServiceDIDs: Sendable, Equatable {
    let appView: String
    let chat: String
  }

  /// Service DIDs for the next `login(handle:)` only. Petrel saves them on the account the
  /// sign-in completes for; `nil` keeps that account's saved DIDs (or the defaults for a new one).
  var signInServiceDIDs: SignInServiceDIDs?

  // MARK: - Timeout Utility

  /// Executes an async operation with a timeout, throwing TimeoutError if exceeded
  private func withTimeout<T>(
    timeout: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
      group.addTask {
        try await operation()
      }
      group.addTask {
        try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
        throw AuthError.timeout
      }
      defer { group.cancelAll() }
      guard let result = try await group.next() else { throw AuthError.timeout }
      return result
    }
  }

  // MARK: - Initialization

  init(
    userDefaults: UserDefaults = .standard,
    logHandler: any AuthLogHandler = DefaultAuthLogHandler(),
    dependencyOverrides: AuthenticationDependencyOverrides = .init(),
    configureBiometrics: Bool = true
  ) {
    self.userDefaults = userDefaults
    self.logger = AuthLogger(handler: logHandler)
    self.dependencyOverrides = dependencyOverrides
    logger.debug(.initialized)
    // Configure biometric authentication asynchronously off the main actor
    if configureBiometrics {
      Task.detached(priority: .background) { [weak self] in
        guard let self else { return }
        await self.configureBiometricAuthentication()
      }
    }
  }

  // MARK: - State Management

  /// State changes from this point on. Each access returns a stream of its own,
  /// so every subscriber sees every change; stop iterating to unsubscribe.
  var stateChanges: AsyncStream<AuthState> {
    stateBroadcast.subscribe()
  }

  /// The current state followed by every later change, for subscribers that
  /// start after launch has already authenticated. Main-actor isolated because
  /// `updateState` is: reading `state` and subscribing then can't straddle a change.
  @MainActor
  var currentAndFutureStates: AsyncStream<AuthState> {
    stateBroadcast.subscribe(startingWith: state)
  }
  #if DEBUG
    nonisolated(unsafe) static var switchAccountOverride:
      (@Sendable (String) async throws -> (did: String, handle: String))?

    // Delays delivery of the SDK's real result without allowing tests to forge validation.
    @ObservationIgnored
    @MainActor var gatewaySessionFailureValidationDeliveryHook: ((Bool) async -> Void)?

    func resetDebounceForTesting() {
      self.isHandlingAuthExpiration = false
    }
  #endif

  // MARK: - Auto-logout handling from Petrel

  @MainActor
  private final class GatewayRejectionTransition {
    var didExpire = false
  }

  /// A gateway rejection can belong to a request from an account or session that
  /// has already been replaced. Validate its proof immediately before changing UI.
  @MainActor
  func handleGatewaySessionRejection(_ context: GatewaySessionFailureContext) async {
    if autoLogoutDeferralDepth > 0 {
      // An explicit switch is in flight; its settlement validates this proof afresh.
      deferredGatewayFailures[context.did] = DeferredGatewayFailure(
        did: context.did, reason: "session_rejected"
      ) { client in
        await client.isCurrentGatewaySessionFailure(context)
      }
      logger.warning(.autoLogoutDeferredDuringSwitch)
      return
    }
    guard state.userDID == context.did, let rejectedClient = client else { return }
    let validatedRevision = authSessionRevision
    #if DEBUG
      if let hook = gatewaySessionFailureValidationDeliveryHook {
        await hook(await rejectedClient.isCurrentGatewaySessionFailure(context))
      }
    #endif
    let transition = GatewayRejectionTransition()
    let consumed = await rejectedClient.withCurrentGatewaySessionFailure(context) { @MainActor [self] in
      guard self.authSessionRevision == validatedRevision,
        self.client === rejectedClient, self.state.userDID == context.did,
        !self.isHandlingAuthExpiration
      else { return }

      // Only synchronous UI state changes here. The SDK holds its credential mutation
      // gate through this callback, including any pending-candidate recovery promotion.
      if case .authenticated(let appState) = AppStateManager.shared.lifecycle {
        appState.notificationManager.clearLocalNotificationState()
      }
      self.isAuthInvalid = true
      self.isHandlingAuthExpiration = true
      self.expiredAccountInfo = self.makeExpiredAccountInfo(for: context.did)
      self.updateState(.unauthenticated)
      self.replaceClient(nil)
      self.handle = nil
      self.updateAvailableAccountsFromStoredHandles(activeDID: nil)
      self.pendingAuthAlert = nil
      transition.didExpire = true
      self.logger.info(.autoLogoutExpiredAccountStored)
    }
    guard consumed, transition.didExpire else { return }

    // Notification observers and asynchronous cleanup run after the SDK releases its gate.
    NotificationCenter.default.post(
      name: .circleAccountInvalidated, object: nil,
      userInfo: ["accountDID": context.did])
    await CircleFeedCache.shared.purge(accountDID: context.did)
    await CircleMediaLoader.shared.purge(accountDID: context.did)
    await CircleNotificationCache.shared.purge(accountDID: context.did)
    await CircleKeyStoreRegistry.shared.invalidate(accountDID: context.did)
  }

  /// Legacy events carry no session-generation proof. Gateway expiry is accepted only
  /// through the scoped gateway handlers; an unscoped event cannot identify an account.
  @MainActor
  func handleAutoLogoutFromPetrel(did: String?, reason: String?) async {
    let reportedDID = did?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let knownDID = reportedDID, !knownDID.isEmpty else { return }
    if autoLogoutDeferralDepth > 0 {
      deferredAutoLogout = DeferredAutoLogout(did: knownDID, reason: reason)
      logger.warning(.autoLogoutDeferredDuringSwitch)
      return
    }
    guard state.userDID == knownDID, client != nil else {
      logger.warning(.autoLogoutIgnoredInactiveAccount)
      return
    }
    // A delayed legacy event must not remove a healthy replacement session. Preserve
    // transport failures as retryable, rather than converting every error into expiry.
    await handleGatewaySessionFailure(did: knownDID, reason: reason ?? "legacy") { [weak self] client in
      guard let self else { return false }
      let sourceEpoch = self.authenticationContinuityEpoch
      let authMode = await client.currentAuthMode
      // The mode read crosses the SDK actor. Recheck before refreshing through a
      // client whose selected account may have changed while this task suspended.
      if case .gateway = authMode { return false }
      guard self.autoLogoutDeferralDepth == 0,
        self.authenticationContinuityEpoch == sourceEpoch,
        self.client === client,
        self.state.userDID == knownDID
      else { return false }
      do {
        _ = try await client.refreshToken()
        return false
      } catch {
        return AppStateManager.isReauthenticationFailure(error)
      }
    }
  }

  /// Consumes a request-scoped SDK rejection. The SDK closure checks the exact stored
  /// session generation; app continuity is checked again after that actor hop.
  /// The closure seam also permits synthetic tests without real keychain or network IO.
  @MainActor
  func handleGatewaySessionFailure(
    did: String,
    reason: String,
    isCurrent: @escaping @MainActor (ATProtoClient) async -> Bool
  ) async {
    guard !did.isEmpty else { return }
    while true {
      if autoLogoutDeferralDepth > 0 {
        deferredGatewayFailures[did] = DeferredGatewayFailure(did: did, reason: reason, isCurrent: isCurrent)
        logger.warning(.autoLogoutDeferredDuringSwitch)
        return
      }
      guard state.userDID == did, let sourceClient = client, !isHandlingAuthExpiration else { return }
      let sourceEpoch = authenticationContinuityEpoch
      let proofIsCurrent = await isCurrent(sourceClient)
      if autoLogoutDeferralDepth > 0 {
        // A switch can start while the proof check crosses actors. Keep the proof even
        // if that check saw the temporary target account; rollback must validate it afresh.
        deferredGatewayFailures[did] = DeferredGatewayFailure(did: did, reason: reason, isCurrent: isCurrent)
        logger.warning(.autoLogoutDeferredDuringSwitch)
        return
      }
      if authenticationContinuityEpoch != sourceEpoch {
        // The switch may already have settled (and reconciled) before we resumed.
        // Re-enter validation now, rather than enqueueing work with no future consumer.
        continue
      }
      guard client === sourceClient,
        state.userDID == did,
        !isHandlingAuthExpiration,
        proofIsCurrent
      else { return }

      // No awaited work between the final continuity check and the state mutation.
      // In particular, do not unregister APNs through the mutable shared client or drain
      // a notification task here: that task may itself be awaiting this SDK observer.
      // Automatic expiry never invokes explicit logout or account-data erasure.
      isAuthInvalid = true
      isHandlingAuthExpiration = true
      expiredAccountInfo = makeExpiredAccountInfo(for: did)
      logger.error(.autoLogoutTriggered)
      updateState(.unauthenticated)
      replaceClient(nil)
      handle = nil
      updateAvailableAccountsFromStoredHandles(activeDID: nil)
      pendingAuthAlert = nil
      logger.info(.autoLogoutSkipAlertReauth)

      // Circle observers and cache purges run only after the expiry is committed.
      NotificationCenter.default.post(
        name: .circleAccountInvalidated,
        object: nil,
        userInfo: ["accountDID": did]
      )
      await CircleFeedCache.shared.purge(accountDID: did)
      await CircleMediaLoader.shared.purge(accountDID: did)
      await CircleNotificationCache.shared.purge(accountDID: did)
      await CircleKeyStoreRegistry.shared.invalidate(accountDID: did)
      return
    }
  }

  @MainActor
  func reconcileDeferredGatewaySessionFailure() async {
    guard autoLogoutDeferralDepth == 0 else { return }
    let failure = state.userDID.flatMap { deferredGatewayFailures[$0] }
    deferredGatewayFailures.removeAll()
    guard let failure else { return }
    await handleGatewaySessionFailure(
      did: failure.did, reason: failure.reason, isCurrent: failure.isCurrent
    )
  }

  @MainActor
  func clearPendingAuthAlert() {
    pendingAuthAlert = nil
  }

  // MARK: - Account Switch Re-authentication

  struct DeferredAutoLogout: Equatable {
    let did: String?
    let reason: String?
  }

  private struct DeferredGatewayFailure {
    let did: String
    let reason: String
    let isCurrent: @MainActor (ATProtoClient) async -> Bool
  }

  @ObservationIgnored private var authenticationContinuityEpoch: UInt64 = 0
  @ObservationIgnored private var deferredGatewayFailures: [String: DeferredGatewayFailure] = [:]
  @ObservationIgnored private var autoLogoutDeferralDepth = 0
  @ObservationIgnored private var deferredAutoLogout: DeferredAutoLogout?

  /// Holds Petrel sign-outs while an explicit account switch is in flight.
  @MainActor
  func beginDeferringAutoLogout() {
    authenticationContinuityEpoch &+= 1
    autoLogoutDeferralDepth += 1
  }

  @MainActor
  func endDeferringAutoLogout() {
    autoLogoutDeferralDepth = max(0, autoLogoutDeferralDepth - 1)
  }

  /// The most recent sign-out held during a switch, handed over once.
  @MainActor
  func takeDeferredAutoLogout() -> DeferredAutoLogout? {
    guard autoLogoutDeferralDepth == 0 else { return nil }
    defer { deferredAutoLogout = nil }
    return deferredAutoLogout
  }

  /// Remembers `did` as the account to sign in to again.
  @MainActor
  func markAccountNeedsReauthentication(did: String) {
    let isActive = state.userDID == did
    expiredAccountInfo = makeExpiredAccountInfo(for: did, isActive: isActive)
    logger.info(.expiredAccountInfoPrepared)
  }

  /// Forgets the expired account only when it is `did`.
  @MainActor
  func discardExpiredAccountInfo(for did: String) {
    guard expiredAccountInfo?.did == did else { return }
    expiredAccountInfo = nil
  }

  /// A handle usable to sign in to `did` (never a DID), from any saved source.
  @MainActor
  func loginHandle(forAccount did: String) -> String? {
    if let expired = expiredAccountInfo, expired.did == did, let handle = expired.loginHandle {
      return handle
    }
    if let account = availableAccounts.first(where: { $0.did == did }), let handle = account.loginHandle {
      return handle
    }
    return makeExpiredAccountInfo(for: did).loginHandle
  }

  /// Refreshes the cached name, handle and avatar of every saved account.
  /// - Returns: The fetched profiles keyed by DID.
  @MainActor
  @discardableResult
  func refreshCachedAccountProfiles(
    using client: ATProtoClient
  ) async -> [String: AppBskyActorDefs.ProfileViewDetailed] {
    let accounts = availableAccounts
    guard !accounts.isEmpty else { return [:] }
    do {
      let actors = try accounts.map { try ATIdentifier(string: $0.did) }
      let (responseCode, output) = try await client.app.bsky.actor.getProfiles(
        input: .init(actors: actors)
      )
      guard responseCode == 200, let output else { return [:] }
      var profiles: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
      for profile in output.profiles {
        let did = profile.did.description
        profiles[did] = profile
        cacheProfileData(
          for: did,
          handle: profile.handle.description,
          displayName: profile.displayName,
          avatarURL: profile.finalAvatarURL()
        )
      }
      let refreshedAccounts = availableAccounts.map { account in
        guard let profile = profiles[account.did] else { return account }
        var updated = account
        updated.cachedHandle = AccountInfo.loginHandleCandidate(profile.handle.description)
        updated.cachedDisplayName = profile.displayName
        updated.cachedAvatarURL = profile.finalAvatarURL()
        return updated
      }
      // Assigning an unchanged list still invalidates observers, which rebuilds an open
      // account-switcher menu and scrolls it back to the top.
      if refreshedAccounts != availableAccounts {
        availableAccounts = refreshedAccounts
      }
      return profiles
    } catch {
      logger.warning(.accountProfilesRefreshFailed)
      return [:]
    }
  }

  /// Clear expired account info
  @MainActor
  func clearExpiredAccountInfo() {
    expiredAccountInfo = nil
    isHandlingAuthExpiration = false  // Reset debounce flag when user dismisses/cancels
  }

  /// Start OAuth flow for the expired account (if available)
  @MainActor
  func startOAuthFlowForExpiredAccount() async throws -> URL? {
    cancelInFlightPermissionUpgrade()
    guard let expiredAccount = expiredAccountInfo else {
      logger.warning(.expiredAccountReauthMissingInfo)
      return nil
    }

    guard let handle = expiredAccount.loginHandle else {
      logger.warning(.expiredAccountReauthMissingHandle)
      return nil
    }

    logger.info(.expiredAccountOAuthStarted)
    return try await login(handle: handle)
  }

  /// Update the authentication state and emit the change
  /// NOTE: State emission is synchronous to prevent race conditions between state property
  /// update and observer notification. Wrapping in Task created timing gaps that caused
  /// double state transitions on OAuth login.
  @MainActor
  func updateState(_ newState: AuthState) {
    guard newState != state else { return }
    advanceAuthSessionRevision()
    authenticationContinuityEpoch &+= 1
    logger.debug(.stateUpdated)
    if case .unauthenticated = newState, let departingDID = state.userDID {
      // Includes terminal expiry. Switching accounts goes through .initializing and
      // keeps the suspended account's last confirmed grant for an offline return.
      AppState.forgetGrantedOAuthScopes(for: departingDID)
    }
    if case .authenticated = newState {
      // A sign-out explanation is stale once any account is signed in again.
      pendingAuthAlert = nil
    }
    self.state = newState
    // Emit synchronously to all active subscribers - no Task wrapper to eliminate race windows
    stateBroadcast.yield(newState)
  }

  @MainActor
  private func advanceAuthSessionRevision() {
    authSessionRevision &+= 1
  }

  @MainActor
  private func replaceClient(_ replacement: ATProtoClient?) {
    guard client !== replacement else { return }
    advanceAuthSessionRevision()
    client = replacement
  }

  #if DEBUG
    @MainActor
    func setClientForTesting(_ client: ATProtoClient?) {
      replaceClient(client)
    }

    @MainActor
    func setAuthenticatedForTesting(did: String, client: ATProtoClient? = nil) {
      if let client = client {
        replaceClient(client)
      }
      updateState(.authenticated(userDID: did))
    }

    @MainActor
    var hasActiveOAuthFlowForTesting: Bool {
      hasActiveOAuthFlow
    }

    @MainActor
    func setActiveOAuthFlowForTesting(_ active: Bool) {
      hasActiveOAuthFlow = active
    }
  #endif

  // MARK: - Callback progress

  /// The sign-in state from before the first of the callbacks being handled now.
  ///
  /// Callbacks can overlap (a link opened twice, a stale callback beside a real one), and each
  /// shows progress while it runs. They share one baseline so that a later callback never takes an
  /// earlier one's progress for the sign-in it has to leave alone.
  private struct CallbackProgressBaseline {
    let state: AuthState
    var callbacksInFlight: Int
    /// `authenticationContinuityEpoch` after the last progress a callback showed. If it has moved
    /// since, something else (a sign-in, an error, a sign-out) owns the state.
    var progressEpoch: UInt64
  }

  @ObservationIgnored
  @MainActor private var callbackProgressBaseline: CallbackProgressBaseline?

  @MainActor
  private func beginCallbackProgress() {
    if var baseline = callbackProgressBaseline {
      baseline.callbacksInFlight += 1
      callbackProgressBaseline = baseline
    } else {
      callbackProgressBaseline = CallbackProgressBaseline(
        state: state,
        callbacksInFlight: 1,
        progressEpoch: authenticationContinuityEpoch
      )
    }
  }

  @MainActor
  private func showCallbackProgress(_ progress: AuthProgress) {
    updateState(.authenticating(progress: progress))
    callbackProgressBaseline?.progressEpoch = authenticationContinuityEpoch
  }

  /// Ends one callback's progress. When the last callback in flight never matched a sign-in, the
  /// state from before the first one comes back, unless something other than callback progress
  /// has changed it since.
  @MainActor
  private func endCallbackProgress(restoringBaseline: Bool) {
    guard var baseline = callbackProgressBaseline else { return }
    baseline.callbacksInFlight -= 1
    guard baseline.callbacksInFlight == 0 else {
      callbackProgressBaseline = baseline
      return
    }
    callbackProgressBaseline = nil
    if restoringBaseline, authenticationContinuityEpoch == baseline.progressEpoch {
      updateState(baseline.state)
    }
  }

  @MainActor
  private var canAcceptOAuthCallback: Bool {
    if hasActiveOAuthFlow {
      return true
    }
    switch state {
    case .authenticating, .initializing, .unauthenticated:
      return true
    case .authenticated, .error:
      return false
    }
  }

  @MainActor
  private func clearActiveOAuthFlow() {
    hasActiveOAuthFlow = false
  }

  /// Validate a DID coming from user input or client session state.
  private func validatedUserDID(_ rawDID: String, source: String) throws -> String {
    let did = rawDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !did.isEmpty, did.hasPrefix("did:") else {
      logger.critical(.invalidDIDEncountered)
      throw AuthError.invalidUserDID
    }
    return did
  }

  // MARK: - Public API

  /// Initialize the client and check authentication state
  @MainActor
  func initialize() async {
    logger.info(.systemInitializing)
    isAuthenticationCancelled = false
    updateState(.initializing)

    if client == nil {
      logger.info(.clientInitializing)
      updateState(.authenticating(progress: .initializingClient))
      logger.debug(.clientInitializing)
      #if targetEnvironment(simulator)
        let accessGroup: String? = nil
      #else
        let accessGroup: String? = KeychainPlatformKeyStore.resolvedAccessGroup(
          suffix: "blue.catbird.shared")
      #endif

      // Create client off main actor to avoid blocking UI (50-80ms operation)
      let oauthCfg = self.oauthConfig
      let appViewDID = self.customAppViewDID
      let chatDID = self.customChatDID

      #if DEBUG
        let newClient = await Task.detached(priority: .userInitiated) {
          let created = try? await ATProtoClient(
            oauthConfig: oauthCfg,
            namespace: "blue.catbird",
            authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: AuthenticationManager.gatewayURL)),
            userAgent: "Catbird/1.0",
            bskyAppViewDID: appViewDID,
            bskyChatDID: chatDID,
            accessGroup: accessGroup
          )
          await created?.networkService.setRequestIDHeader(name: "X-Catbird-Request-Id")
          return created
        }.value
      #else
        let newClient = await Task.detached(priority: .userInitiated) {
          let created = try? await ATProtoClient(
            oauthConfig: oauthCfg,
            namespace: "blue.catbird",
            authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: AuthenticationManager.gatewayURL)),
            userAgent: "Catbird/1.0",
            bskyAppViewDID: appViewDID,
            bskyChatDID: chatDID,
            accessGroup: accessGroup
          )
          await created?.networkService.setRequestIDHeader(name: "X-Catbird-Request-Id")
          return created
        }.value
      #endif
      // Update state on main actor
      replaceClient(newClient)
      // P107: client init already validated session/credentials; redundant applicationDidBecomeActive removed

      if client == nil {
        logger.critical(.clientCreationFailed)
        updateState(.error(message: Self.userFacingMessage(for: AuthError.clientNotInitialized)))
        return
      } else {
        logger.info(.clientCreated)
        await client?.setFailureDelegate(self)
        if let client = client { await client.setAuthenticationDelegate(self) }
      }

    } else {
      logger.info(.clientExists)
      // Keep the active account's saved service DIDs rather than resetting them to defaults.
      if let client, let account = await client.getCurrentAccount() {
        await client.updateServiceDIDs(
          bskyAppViewDID: account.bskyAppViewDID, bskyChatDID: account.bskyChatDID)
        CatbirdOAuthScopes.updateActiveServerAuthorizationContext(
          accountDID: account.did,
          appViewDID: account.bskyAppViewDID,
          chatDID: account.bskyChatDID
        )
      }
    }

    #if DEBUG && canImport(Network) && canImport(Security)
      // The local runtime gateway has no OAuth login: adopt the configured synthetic account's
      // session, or refuse. Never fall through to a real login in fixture mode.
      if CatbirdGatewayConfiguration.current.isRuntimeFixture {
        guard let client, let session = DebugGatewayTransport.shared.activeAccount?.session else {
          updateState(.error(message: "Runtime fixture session unavailable"))
          return
        }
        do {
          try await client.adoptFixtureGatewaySession(session)
          advanceAuthSessionRevision()
        } catch {
          updateState(.error(message: "Runtime fixture session adoption failed: \(error)"))
          return
        }
      }
    #endif

    logger.debug(.checkingAuthState)
    await checkAuthenticationState()
  }

  /// Check the current authentication state with enhanced token refresh
  @MainActor
  func checkAuthenticationState() async {
    guard !isAuthenticationCancelled else {
      logger.debug(.checkAuthStateCancelled)
      return
    }
    guard let client = client else {
      updateState(.unauthenticated)
      return
    }

    logger.debug(.checkingAuthState)
    //    if await client.hasValidSession() {
    //      let refreshSuccess = await refreshTokenWithRetry(client: client)
    //      if !refreshSuccess {
    //        logger.warning("Token refresh failed after retries; will verify session validity next")
    //      }
    //    }

    let hasValidSession = await client.hasValidSession()

    if hasValidSession {
      do {
        // Parallelize independent async calls for faster authentication
        async let didTask = client.getDid()
        async let handleTask = client.getHandle()

        let (resolvedDid, userHandle) = try await (didTask, handleTask)
        let userDid = try validatedUserDID(resolvedDid, source: "checkAuthenticationState")

        self.handle = userHandle
        logger.info(.authStateCheckAuthenticated)

        if let handle = self.handle {
          storeHandle(handle, for: userDid)
        }

        await MainActor.run {
          updateState(.authenticated(userDID: userDid))
          logger.info(.stateUpdated)
        }
      } catch {
        logger.error(.authStateCheckFailed)
        if !isAuthenticationCancelled {
          updateState(.unauthenticated)
        }
      }
    } else {
      logger.info(.noValidSessionFound)

      // If we know which account likely expired, prime re-auth so LoginView auto-starts OAuth.
      if expiredAccountInfo == nil {  // don’t overwrite if already set (e.g., auto-logout path)
        await prepareExpiredAccountInfoForReauth(using: client)
      }

      if !isAuthenticationCancelled {
        updateState(.unauthenticated)
      }
    }
  }

  /// Enhanced token refresh with retry logic and exponential backoff
  @MainActor
  private func refreshTokenWithRetry(client: ATProtoClient) async -> Bool {
    let maxRetries = 3
    var lastError: Error?

    for attempt in 1...maxRetries {
      do {
        logger.debug(.tokenRefreshAttempt)
        let success = try await client.refreshToken()
        if success {
          advanceAuthSessionRevision()
          logger.info(.tokenRefreshSuccessful)
          return true
        } else {
          logger.warning(.tokenRefreshReturnedFalse)
          lastError = AuthError.invalidSession
        }
      } catch {
        lastError = error
        logger.warning(.tokenRefreshFailed)

        if let nsError = error as NSError? {
          if nsError.code == 401 || nsError.code == 403 {
            logger.info(.tokenRefreshAuthErrorDetected)
            await markCurrentAccountExpiredForReauth(
              client: client, reason: "unauthorized_\(nsError.code)")
            break
          }
          if nsError.domain == NSURLErrorDomain
            && [
              NSURLErrorTimedOut,
              NSURLErrorCannotConnectToHost,
              NSURLErrorNetworkConnectionLost
            ].contains(nsError.code)
          {
            if attempt < maxRetries {
              logger.info(.tokenRefreshNetworkErrorRetrying)
              try? await Task.sleep(nanoseconds: UInt64(attempt * 1_000_000_000))
              continue
            }
          }
        }
        if attempt == maxRetries {
          break
        }
        try? await Task.sleep(nanoseconds: UInt64(attempt * 1_000_000_000))
      }
    }

    if let error = lastError {
      logger.error(.tokenRefreshExhausted)
      // If we didn’t already tag an expired account above, try once more here
      if expiredAccountInfo == nil {
        await markCurrentAccountExpiredForReauth(client: client, reason: "refresh_failed")
      }
    }
    return false
  }

  // MARK: - Expired-session helpers

  /// If there’s a single plausible account or an active DID, set expiredAccountInfo so LoginView can auto-reauth.
  @MainActor
  private func prepareExpiredAccountInfoForReauth(using client: ATProtoClient) async {
    // Strategy: Determine the most likely account that needs re-authentication.
    // Order of preference:
    // 1. Currently active AppState user (if in-memory)
    // 2. The client's current account (the account the client was initialized with)
    // 3. The first account in the persistent specific account order (most recently used/sorted)
    // 4. Any single available account from client list
    // 5. Any single available account from stored handles

    var candidateDID: String? = nil

    // 1. Check currently active lifecycle user
    if let activeUserDID = AppStateManager.shared.lifecycle.userDID, !activeUserDID.isEmpty {
      candidateDID = activeUserDID
      logger.info(.candidateAccountFound)
    }

    // 2. Check the client's current account (this is the account that needs reauth, not just the first in order)
    if candidateDID == nil {
      if let currentAccount = await client.getCurrentAccount() {
        candidateDID = currentAccount.did
        logger.info(.candidateAccountFound)
      }
    }

    // 3. Check persistent account order (first item is naturally the best candidate if no active user)
    if candidateDID == nil {
      let order = getAccountOrder()
      if let firstDID = order.first, !firstDID.isEmpty {
        candidateDID = firstDID
        logger.info(.candidateAccountFound)
      }
    }

    // 4. Fallback: Ask client for its current DID (though likely nil if session expired)
    if candidateDID == nil {
      if let did = try? await client.getDid() {
        candidateDID = did
        logger.info(.candidateAccountFound)
      }
    }

    // 5. Fallback: Single account check
    if candidateDID == nil {
      let accounts = await client.listAccounts()
      if accounts.count == 1 {
        candidateDID = accounts.first?.did
        logger.info(.candidateAccountFound)
      } else if accounts.isEmpty {
        // Last resort: stored handles
        let stored = getStoredHandles()
        if stored.count == 1 {
          candidateDID = stored.keys.first
          logger.info(.candidateAccountFound)
        }
      }
    }

    guard let did = candidateDID else {
      logger.warning(.candidateAccountMissing)
      return
    }

    expiredAccountInfo = makeExpiredAccountInfo(for: did)
    logger.info(.expiredAccountInfoPrepared)

    // Keep the account list fresh for Account Switcher fallback
    await refreshAvailableAccounts()
  }

  /// Marks the current account as expired (when we can resolve DID) to drive re-auth UI.
  @MainActor
  private func markCurrentAccountExpiredForReauth(client: ATProtoClient, reason: String?) async {
    // Do not clobber if already set via auto-logout log bridge
    guard expiredAccountInfo == nil else { return }

    let did = (try? await client.getDid()) ?? ""
    guard !did.isEmpty else {
      // Prefer the currently-active lifecycle DID if Petrel can no longer resolve identity.
      if let activeDID = AppStateManager.shared.lifecycle.userDID, !activeDID.isEmpty {
        expiredAccountInfo = makeExpiredAccountInfo(for: activeDID)
        logger.warning(.sessionExpiredPromptingReauth)
        return
      }

      // Fallback: try to infer a plausible account from locally-stored accounts/handles.
      await prepareExpiredAccountInfoForReauth(using: client)
      return
    }

    expiredAccountInfo = makeExpiredAccountInfo(for: did)
    logger.warning(.sessionExpiredPromptingReauth)
  }

  /// Start the OAuth authentication flow with improved error handling
  @MainActor
  func login(handle: String) async throws -> URL {
    logger.info(.oauthFlowStarted)

    // The sign-in screen's choice applies to this sign-in only.
    let serviceDIDs = signInServiceDIDs
    signInServiceDIDs = nil

    currentAuthTask?.cancel()
    currentAuthTask = nil
    cancelInFlightPermissionUpgrade()
    isAuthenticationCancelled = false
    hasActiveOAuthFlow = true
    updateState(.authenticating(progress: .resolvingHandle(handle: handle)))

    let client = try await ensureClientInitializedForLogin()
    return try await startOAuthWithRetry(
      client: client,
      identifier: handle,
      serviceDIDs: serviceDIDs
    )
  }

  /// Start PDS-direct OAuth sign-in against a chosen provider or validated custom PDS URL
  /// without requiring a handle upfront.
  @MainActor
  func login(pdsURL: URL) async throws -> URL {
    logger.info(.oauthFlowStarted)

    // The sign-in screen's choice applies to this sign-in only.
    let serviceDIDs = signInServiceDIDs
    signInServiceDIDs = nil

    currentAuthTask?.cancel()
    currentAuthTask = nil
    cancelInFlightPermissionUpgrade()
    isAuthenticationCancelled = false

    guard let normalizedURL = SignInIdentifierParser.parsePDSURL(pdsURL.absoluteString) else {
      hasActiveOAuthFlow = false
      let error = AuthError.invalidHandle
      updateState(.error(message: Self.userFacingMessage(for: error)))
      throw error
    }

    hasActiveOAuthFlow = true
    updateState(.authenticating(progress: .fetchingMetadata(url: normalizedURL.absoluteString)))

    let client = try await ensureClientInitializedForLogin()
    return try await startOAuthWithRetry(
      client: client,
      identifier: normalizedURL.absoluteString,
      serviceDIDs: serviceDIDs
    )
  }

  /// Ensures `client` is initialized in gateway mode for an OAuth sign-in attempt.
  @MainActor
  private func ensureClientInitializedForLogin() async throws -> ATProtoClient {
    if client == nil {
      logger.info(.clientInitializing)
      #if targetEnvironment(simulator)
        let accessGroup: String? = nil
      #else
        let accessGroup: String? = KeychainPlatformKeyStore.resolvedAccessGroup(
          suffix: "blue.catbird.shared")
      #endif

      #if DEBUG
        replaceClient(
          try? await ATProtoClient(
            oauthConfig: oauthConfig,
            namespace: "blue.catbird",
            authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: AuthenticationManager.gatewayURL)),
            userAgent: "Catbird/1.0",
            bskyAppViewDID: customAppViewDID,
            bskyChatDID: customChatDID,
            accessGroup: accessGroup
          ))
      #else
        replaceClient(
          try? await ATProtoClient(
            oauthConfig: oauthConfig,
            namespace: "blue.catbird",
            authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: AuthenticationManager.gatewayURL)),
            userAgent: "Catbird/1.0",
            bskyAppViewDID: customAppViewDID,
            bskyChatDID: customChatDID,
            accessGroup: accessGroup
          ))
      #endif
      await client?.networkService.setRequestIDHeader(name: "X-Catbird-Request-Id")
      // P107: client init already validated session/credentials; redundant applicationDidBecomeActive removed
      await client?.setAuthProgressDelegate(self)
      await client?.setFailureDelegate(self)
      if let client = client { await client.setAuthenticationDelegate(self) }
    } else {
      logger.info(.clientExists)
    }

    guard let client = client else {
      hasActiveOAuthFlow = false
      let error = AuthError.clientNotInitialized
      updateState(.error(message: Self.userFacingMessage(for: error)))
      throw error
    }
    return client
  }

  /// Runs OAuth start with bounded retries for transient transport/5xx errors only.
  @MainActor
  private func startOAuthWithRetry(
    client: ATProtoClient,
    identifier: String,
    serviceDIDs: SignInServiceDIDs?
  ) async throws -> URL {
    do {
      var lastError: Error?
      let maxRetries = 3

      for attempt in 1...maxRetries {
        try Task.checkCancellation()
        do {
          self.logger.debug(.oauthFlowAttempt)

          if attempt > 1 {
            await self.updateState(
              .authenticating(
                progress: .retrying(step: "OAuth setup", attempt: attempt, maxAttempts: maxRetries))
            )
          } else {
            await self.updateState(.authenticating(progress: .generatingAuthURL))
          }

          let authURL = try await withTimeout(timeout: networkTimeout) {
            if let startOAuth = self.dependencyOverrides.startOAuth {
              return try await startOAuth(client, identifier, serviceDIDs?.appView, serviceDIDs?.chat)
            } else {
              // nil keeps the account's saved service DIDs; Petrel saves a chosen pair on the account.
              return try await client.startOAuthFlow(
                identifier: identifier,
                bskyAppViewDID: serviceDIDs?.appView,
                bskyChatDID: serviceDIDs?.chat
              )
            }
          }

          logger.info(.oauthURLGenerated)
          await self.updateState(.authenticating(progress: .openingBrowser))
          return authURL
        } catch {
          lastError = error
          self.logger.warning(.oauthFlowAttemptFailed)

          guard Self.shouldRetryOAuthStartError(error), attempt < maxRetries else {
            break
          }
          self.logger.info(.oauthFlowNetworkErrorRetrying)
          try? await Task.sleep(nanoseconds: UInt64(attempt * 1_000_000_000))
        }
      }

      let finalError = lastError ?? AuthError.unknown(NSError(domain: "OAuth", code: -1))
      throw finalError
    } catch {
      let finalError: AuthError
      if error is CancellationError {
        finalError = AuthError.cancelled
      } else if case AuthError.timeout = error {
        finalError = AuthError.timeout
      } else if let authError = error as? AuthError {
        finalError = authError
      } else {
        finalError = AuthError.unknown(error)
      }

      hasActiveOAuthFlow = false
      logger.error(.oauthFlowFailed)
      updateState(.error(message: Self.userFacingMessage(for: finalError)))
      throw finalError
    }
  }

  /// Classifies whether an OAuth start error is a transient transport or HTTP 5xx failure
  /// that should be retried. Client, handle, and DNS lookup errors fail immediately.
  nonisolated static func shouldRetryOAuthStartError(_ error: Error) -> Bool {
    if error is CancellationError { return false }

    if let authError = error as? AuthError {
      switch authError {
      case .timeout:
        return true
      case .badResponse(let code):
        return (500...599).contains(code)
      case .networkError(let underlying), .unknown(let underlying):
        return shouldRetryOAuthStartError(underlying)
      case .gatewaySignInFailed(let failure):
        return shouldRetryGatewayFailure(failure)
      case .invalidHandle, .cancelled, .invalidCredentials, .invalidSession,
        .clientNotInitialized, .invalidCallbackURL, .invalidUserDID,
        .accountSwitchInProgress, .databaseDrainFailed:
        return false
      }
    }

    if let gatewayFailure = GatewaySignInFailure(error) {
      return shouldRetryGatewayFailure(gatewayFailure)
    }

    if let networkError = error as? Petrel.NetworkError {
      switch networkError {
      case .responseError(let statusCode), .serverError(let statusCode, _):
        return (500...599).contains(statusCode)
      default:
        return false
      }
    }

    if let carrier = error as? HTTPStatusCarrying {
      return (500...599).contains(carrier.httpStatusCode)
    }

    if let urlError = error as? URLError {
      return isRetryableURLErrorCode(urlError.code.rawValue)
    }

    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain {
      return isRetryableURLErrorCode(nsError.code)
    }

    return false
  }

  private nonisolated static func shouldRetryGatewayFailure(_ failure: GatewaySignInFailure) -> Bool {
    switch failure {
    case .httpStatus(let status):
      return (500...599).contains(status)
    case .transport(let urlErrorCode?):
      return isRetryableURLErrorCode(urlErrorCode)
    case .transport(nil), .hostLookupFailed, .preflightAddressRefused, .connectionAddressRefused,
      .sessionUnusable, .callbackMalformed, .callbackRejected, .pendingStateMissing,
      .pendingStateExpired, .pendingStateUnreadable:
      return false
    }
  }

  private nonisolated static func isRetryableURLErrorCode(_ code: Int) -> Bool {
    switch code {
    case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
      return true
    default:
      return false
    }
  }

  // MARK: - E2E Testing Support

  #if DEBUG
    /// Login with username/password for E2E testing only
    /// This bypasses OAuth and uses direct password authentication (legacy mode)
    /// - Parameters:
    ///   - identifier: Username or handle
    ///   - password: Password or app password
    ///   - pdsURL: Optional PDS URL for custom domains (bypasses handle resolution)
    @MainActor
    func loginWithPasswordForE2E(identifier: String, password: String, pdsURL: URL? = nil) async throws {
      cancelInFlightPermissionUpgrade()
      logger.info(.e2ePasswordLoginStarted)

      updateState(.authenticating(progress: .initializingClient))

      // For E2E password login, we need a legacy-mode client (not gateway)
      #if targetEnvironment(simulator)
        let accessGroup: String? = nil
      #else
        let accessGroup: String? = KeychainPlatformKeyStore.resolvedAccessGroup(
          suffix: "blue.catbird.shared")
      #endif

      // CRITICAL: Clear any existing E2E namespace keychain data to ensure fresh login
      // This prevents stale sessions from interfering with E2E tests
      // TEMPORARY: Using logger.error for E2E debugging (logs otherwise filtered)
      logger.error(.e2eKeychainCleared)
      clearE2EKeychainData(accessGroup: accessGroup)

      // Create a separate legacy-mode client for password auth
      // If PDS URL is specified, use it directly as the base URL
      let baseURL = pdsURL ?? URL(string: "https://bsky.social")!
      logger.error(.e2eClientCreated)
      let legacyClient: ATProtoClient
      do {
        legacyClient = try await ATProtoClient(
          baseURL: baseURL,
          oauthConfig: oauthConfig,
          namespace: "blue.catbird.e2e",
          authMode: .legacy,  // Use legacy mode for password auth
          userAgent: "Catbird/1.0-E2E",
          bskyAppViewDID: customAppViewDID,
          bskyChatDID: customChatDID,
          accessGroup: accessGroup
        )
        logger.error(.e2eClientCreated)
      } catch {
        logger.error(.e2eClientCreationFailed)
        throw error
      }

      do {
        updateState(.authenticating(progress: .creatingSession))
        logger.error(.e2ePasswordLoginAttempt)
        let accountInfo = try await legacyClient.loginWithPassword(
          identifier: identifier,
          password: password,
          bskyAppViewDID: customAppViewDID,
          bskyChatDID: customChatDID
        )
        logger.error(.e2ePasswordLoginSuccess)

        let did = try validatedUserDID(accountInfo.did, source: "loginWithPasswordForE2E")
        logger.info(.e2ePasswordLoginSuccess)

        // Replace the main client with the authenticated legacy client
        replaceClient(legacyClient)
        reportFullAccessForPasswordSession(did: did)
        // P107: client init already validated session/credentials; redundant applicationDidBecomeActive removed
        await client?.setAuthProgressDelegate(self)
        await client?.setFailureDelegate(self)
        await client?.setAuthenticationDelegate(self)

        // Store handle
        handle = accountInfo.handle
        storeHandle(accountInfo.handle ?? identifier, for: did)

        // Reset auth flags on successful login
        isAuthInvalid = false
        isHandlingAuthExpiration = false

        updateState(.authenticated(userDID: did))

      } catch {
        // Log detailed error info
        let nsError = error as NSError
        logger.error(.e2ePasswordLoginFailed)
        updateState(.error(message: error.localizedDescription))
        throw error
      }
    }

    /// Clear E2E keychain namespace data to ensure fresh login
    /// This removes any stored sessions, tokens, and DPoP keys for the E2E namespace
    private func clearE2EKeychainData(accessGroup: String?) {
      let e2eNamespace = "blue.catbird.e2e"

      // Query to find all items that start with the E2E namespace
      // The keychain stores items with kSecAttrAccount = "namespace.key"
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecMatchLimit as String: kSecMatchLimitAll,
        kSecReturnAttributes as String: true
      ]

      if let group = accessGroup {
        query[kSecAttrAccessGroup as String] = group
      }

      var result: CFTypeRef?
      let status = KeychainSecItem.copyMatching(query as CFDictionary, &result)

      if status == errSecSuccess, let items = result as? [[String: Any]] {
        for item in items {
          if let account = item[kSecAttrAccount as String] as? String,
            account.hasPrefix("\(e2eNamespace).")
          {
            // Delete this item
            var deleteQuery: [String: Any] = [
              kSecClass as String: kSecClassGenericPassword,
              kSecAttrAccount as String: account
            ]
            if let group = accessGroup {
              deleteQuery[kSecAttrAccessGroup as String] = group
            }
            let deleteStatus = KeychainSecItem.delete(deleteQuery as CFDictionary)
            if deleteStatus == errSecSuccess {
              logger.info(.e2eKeychainDeletedItem)
            }
          }
        }
      } else if status == errSecItemNotFound {
        logger.info(.e2eKeychainNoItems)
      } else {
        logger.warning(.e2eKeychainQueryFailed)
      }
    }
  #endif

  /// Handle the OAuth callback after web authentication with timeout support
  @MainActor
  func handleCallback(_ url: URL) async throws {
    guard canAcceptOAuthCallback else {
      logger.warning(.callbackUnexpectedState)
      throw AuthError.invalidCallbackURL
    }

    logger.info(.callbackProcessingStarted)
    logger.debug(.callbackURLDetails)

    if case .authenticating = state {
      logger.debug(.callbackStateVerified)
    } else {
      logger.warning(.callbackUnexpectedState)
    }

    cancelInFlightPermissionUpgrade()
    beginCallbackProgress()
    var leftSignInAlone = false
    defer { endCallbackProgress(restoringBaseline: leftSignInAlone) }
    showCallbackProgress(.exchangingTokens)

    guard let client = client else {
      logger.error(.callbackClientUnavailable)
      hasActiveOAuthFlow = false
      let error = AuthError.clientNotInitialized
      updateState(.error(message: Self.userFacingMessage(for: error)))
      throw error
    }
    logger.debug(.callbackClientAvailable)
    do {
      logger.debug(.callbackProcessingStarted)
      try await withTimeout(timeout: networkTimeout) {
        try Task.checkCancellation()

        self.logger.debug(.callbackTokenExchangeStarted)
        if let handleCallback = self.dependencyOverrides.handleOAuthCallback {
          try await handleCallback(client, url)
        } else {
          try await client.handleOAuthCallback(url: url)
        }
        await self.advanceAuthSessionRevision()
        self.logger.info(.callbackTokenExchangeCompleted)
        self.logger.info(.callbackImmediateAPISuccess)
        do {
          let did = try await client.getDid()
          let atId = try ATIdentifier(string: did)
          let params = AppBskyActorGetProfile.Parameters(actor: atId)
          let result = try await client.app.bsky.actor.getProfile(input: params)
          self.logger.info(.callbackImmediateAPISuccess)
        } catch {
          self.logger.error(.callbackImmediateAPIFailed)
        }

        await self.showCallbackProgress(.creatingSession)

        self.logger.debug(.callbackSessionValid)
        let hasValidSession = await client.hasValidSession()
        if !hasValidSession {
          self.logger.error(.callbackSessionInvalid)
          throw AuthError.invalidSession
        }
        self.logger.debug(.callbackSessionValid)
        await self.showCallbackProgress(.finalizing)

        self.logger.debug(.callbackDIDResolved)
        let did = try self.validatedUserDID(
          try await client.getDid(),
          source: "handleOAuthCallback"
        )
        self.logger.debug(.callbackDIDResolved)
        await AppState.forgetGrantedOAuthScopes(for: did)

        self.logger.debug(.callbackHandleResolved)
        self.handle = try await client.getHandle()
        self.logger.debug(.callbackHandleResolved)
        if let handle = self.handle {
          self.storeHandle(handle, for: did)
        }

        await client.clearTemporaryAccountStorage()

        self.isAuthenticationCancelled = false
        self.isHandlingAuthExpiration = false  // Reset debounce flag on successful auth
        self.isAuthInvalid = false  // Reset fast-fail flag on successful auth
        self.expiredAccountInfo = nil
        await self.clearActiveOAuthFlow()
        await self.updateState(.authenticated(userDID: did))
      }

      // Get DID after timeout block completes
      let did = try validatedUserDID(
        try await client.getDid(),
        source: "handleOAuthCallback.postValidation"
      )

      // DEBUG: Test a simple API call to verify gateway connectivity
      logger.info(.callbackConnectivityCheckSuccess)
      do {
        let atId = try ATIdentifier(string: did)
        let params = AppBskyActorGetProfile.Parameters(actor: atId)
        let result = try await client.app.bsky.actor.getProfile(input: params)
        logger.info(.callbackConnectivityCheckSuccess)
      } catch {
        logger.error(.callbackConnectivityCheckFailed)
      }

      // NOTE: AppState transition is handled by AppStateManager's auth state observation
      // when it observes .authenticated state. No explicit switchAccount call needed here.
      self.logger.info(.callbackCompleted)
    } catch {
      let finalError = Self.callbackFailure(from: error, isGatewayCallback: false)

      if finalError.leavesInFlightSignInAlone {
        logger.debug("Ignoring unmatched or invalid OAuth callback without cancelling in-flight login.")
        leftSignInAlone = true
        throw finalError
      }

      hasActiveOAuthFlow = false
      await client.cancelOAuthFlow()
      logger.error(.callbackFailed)
      updateState(.error(message: Self.userFacingMessage(for: finalError)))
      throw finalError
    }
  }

  /// Reduces whatever a callback handler threw to the error the rest of the app sees.
  ///
  /// On the gateway path a failure Petrel can name keeps that name, so the alert and the
  /// diagnostic say which step failed. On the direct OAuth path a gateway refusal can only be a
  /// stray callback, which stays `invalidCallbackURL`.
  static func callbackFailure(from error: Error, isGatewayCallback: Bool) -> AuthError {
    // Whatever a cancelled callback task throws is the cancellation showing up in another form:
    // a request cancelled in flight arrives as a wrapped transport error, not a CancellationError.
    if error is CancellationError || Task.isCancelled { return .cancelled }
    if let authError = error as? AuthError { return authError }
    if let petrelAuth = error as? Petrel.AuthError {
      switch petrelAuth {
      case .cancelled: return .cancelled
      case .timeout: return .timeout
      case .invalidCallbackURL: return .invalidCallbackURL
      case .invalidCredentials: return .invalidCredentials
      case .tokenRefreshFailed: return .invalidSession
      default: return .unknown(error)
      }
    }
    if let failure = GatewaySignInFailure(error) {
      if isGatewayCallback { return .gatewaySignInFailed(failure) }
      if failure.leavesInFlightSignInAlone { return .invalidCallbackURL }
    }
    return .unknown(error)
  }

  /// One diagnostic per failed gateway callback. A cancellation is not a failure and sends nothing.
  private func reportGatewayCallbackFailure(_ error: AuthError) {
    guard let failureClass = GatewaySignInFailureClass(error) else { return }
    (dependencyOverrides.reportGatewaySignInFailure ?? GatewaySignInTelemetry.report)(failureClass)
  }

  /// Handle a gateway callback by atomically exchanging its one-time code.
  @MainActor
  func handleGatewayCallback(_ url: URL) async throws {
    guard canAcceptOAuthCallback else {
      logger.warning(.callbackUnexpectedState)
      throw AuthError.invalidCallbackURL
    }

    cancelInFlightPermissionUpgrade()
    logger.info(.gatewayCallbackProcessingStarted)

    // Ensure client exists (cold start scenario)
    if client == nil {
      logger.info(.gatewayCallbackClientInitializing)
      await initialize()

      guard client != nil else {
        logger.error(.gatewayCallbackClientUnavailable)
        hasActiveOAuthFlow = false
        let error = AuthError.clientNotInitialized
        reportGatewayCallbackFailure(error)
        updateState(.error(message: Self.userFacingMessage(for: error)))
        throw error
      }
    }

    beginCallbackProgress()
    var leftSignInAlone = false
    defer { endCallbackProgress(restoringBaseline: leftSignInAlone) }
    showCallbackProgress(.exchangingTokens)

    do {
      showCallbackProgress(.creatingSession)

      guard let activeClient = client else {
        throw AuthError.clientNotInitialized
      }
      if let handleCallback = dependencyOverrides.handleOAuthCallback {
        try await handleCallback(activeClient, url)
      } else {
        try await activeClient.handleOAuthCallback(url: url)
      }
      advanceAuthSessionRevision()

      showCallbackProgress(.finalizing)

      let accountInfo = await activeClient.getActiveAccountInfo()
      guard let resolvedUserDID = accountInfo.did else {
        throw AuthError.unknown(
          NSError(
            domain: "AuthManager", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "No account info after OAuth callback"]))
      }
      let userDID = try validatedUserDID(
        resolvedUserDID,
        source: "handleGatewayCallback"
      )
      AppState.forgetGrantedOAuthScopes(for: userDID)

      self.handle = accountInfo.handle
      if let handle = self.handle {
        storeHandle(handle, for: userDID)
      }
      // Petrel prefers its just-signed-in account over the current one whenever they differ,
      // so a later switch back to another account would resolve to this one and be refused.
      await activeClient.clearTemporaryAccountStorage()

      isAuthenticationCancelled = false
      isHandlingAuthExpiration = false
      isAuthInvalid = false  // Reset fast-fail flag on successful auth
      expiredAccountInfo = nil
      hasActiveOAuthFlow = false

      updateState(.authenticated(userDID: userDID))

      logger.info(.gatewayCallbackCompleted)
    } catch {
      let finalError = Self.callbackFailure(from: error, isGatewayCallback: true)
      reportGatewayCallbackFailure(finalError)

      if finalError.leavesInFlightSignInAlone {
        logger.debug("Ignoring unmatched or invalid gateway callback without cancelling in-flight login.")
        leftSignInAlone = true
        throw finalError
      }

      hasActiveOAuthFlow = false
      await client?.cancelOAuthFlow()
      logger.error(.gatewayCallbackFailed)
      updateState(.error(message: Self.userFacingMessage(for: finalError)))
      throw finalError
    }
  }
  @MainActor
  func cancelGatewayOAuthFlow() async {
    hasActiveOAuthFlow = false
    cancelInFlightPermissionUpgrade()
    await client?.cancelOAuthFlow()
  }
  /// Logout the current user
  /// - Parameter isManual: If true, this is a user-initiated logout and we should clear expiredAccountInfo
  ///   to prevent auto-triggering re-authentication. If false (auto-logout), preserve expiredAccountInfo
  ///   to enable seamless re-auth flow.
  @MainActor
  func logout(isManual: Bool = false) async {
    logger.info(.logoutStarted)
    let departingDID = state.userDID
    hasActiveOAuthFlow = false
    isAuthenticationCancelled = false
    cancelInFlightPermissionUpgrade()
    updateState(.unauthenticated)

    if let departingDID {
      NotificationCenter.default.post(
        name: .circleAccountInvalidated,
        object: nil,
        userInfo: ["accountDID": departingDID]
      )
    }
    // Notification cleanup runs in AppStateManager.logout, which still holds the outgoing AppState.

    // Purge memory-only Circle caches for the logged-out account so a future
    // login never reuses a previous account's permissioned responses.
    if let departingDID {
      await CircleFeedCache.shared.purge(accountDID: departingDID)
      await CircleMediaLoader.shared.purge(accountDID: departingDID)
      await CircleNotificationCache.shared.purge(accountDID: departingDID)
      await CircleKeyStoreRegistry.shared.invalidate(accountDID: departingDID)
    }

    // Note: AppStateManager calls this method, so we don't call back to avoid infinite loop

    if let client = client {
      do {
        if let departingDID {
          if let logoutOverride = dependencyOverrides.logoutAccount {
            try await logoutOverride(client, departingDID)
          } else {
            try await client.logout(did: departingDID)
          }
        } else {
          if let logoutOverride = dependencyOverrides.logoutCurrentAccount {
            try await logoutOverride(client)
          } else {
            try await client.logout()
          }
        }
        logger.info(.logoutSuccessful)
      } catch {
        logger.error(.logoutFailed)
      }
    }

    replaceClient(nil)
    handle = nil

    // For manual (user-initiated) logout, clear expiredAccountInfo to prevent
    // LoginView from auto-triggering re-authentication with prefilled credentials.
    // For auto-logout (session expiry), preserve expiredAccountInfo to enable
    // seamless re-authentication flow.
    if isManual {
      expiredAccountInfo = nil
      isHandlingAuthExpiration = false
      pendingAuthAlert = nil
      logger.info(.manualLogoutStateCleared)
    }
    // NOTE: For auto-logout, do NOT clear expiredAccountInfo here!
    // When auto-logout occurs via handleAutoLogoutFromPetrel, expiredAccountInfo is set
    // to enable automatic re-authentication. Clearing it here would break that flow.
    // expiredAccountInfo is cleared only on:
    // 1. Successful re-authentication (handleCallback)
    // 2. User explicitly dismisses the expired account error (LoginView X button)
    // 3. User cancels re-authentication (LoginView cancel)

    updateAvailableAccountsFromStoredHandles(activeDID: nil)
  }

  /// Reset after an error or cancellation
  @MainActor
  func resetError() {
    currentAuthTask?.cancel()
    currentAuthTask = nil
    hasActiveOAuthFlow = false
    cancelInFlightPermissionUpgrade()
    if let client = client {
      Task {
        await client.cancelOAuthFlow()
      }
    }

    isAuthenticationCancelled = true
    isHandlingAuthExpiration = false  // Reset debounce flag so future failures can trigger

    if case .error = state {
      updateState(.unauthenticated)
    } else if case .authenticating = state {
      updateState(.unauthenticated)
    }
  }

  // MARK: - Progressive Gateway Permission Coordinator

  /// Cancels any in-flight gateway permission upgrade.
  @MainActor
  func cancelInFlightPermissionUpgrade() {
    if let inFlight = inFlightPermission {
      logger.info(
        "Cancelling in-flight gateway permission upgrade for \(inFlight.permission.rawValue) (id: \(inFlight.id))")
      inFlight.task.cancel()
      inFlightPermission = nil
    }
    if let inFlight = inFlightScopeSetUpgrade {
      logger.info("Cancelling in-flight gateway scope-set upgrade")
      inFlight.task.cancel()
      inFlightScopeSetUpgrade = nil
    }
  }

  @MainActor
  private func capturePermissionContinuitySnapshot() throws -> GatewayPermissionContinuitySnapshot {
    guard !isSwitchingAccount else {
      logger.error("ensureGatewayPermission called while switching accounts")
      throw GatewayPermissionError.stateChanged
    }

    guard case .authenticated(let expectedDID) = self.state, !expectedDID.isEmpty else {
      logger.error("ensureGatewayPermission called while not authenticated")
      throw GatewayPermissionError.unauthenticated
    }

    guard let expectedClient = self.client else {
      logger.error("ensureGatewayPermission called with client unavailable")
      throw GatewayPermissionError.clientUnavailable
    }

    if isAuthenticationCancelled {
      throw GatewayPermissionError.cancelled
    }

    if AppStateManager.shared.authentication === self,
      !AppStateManager.shared.allowsPermissionRequest(for: expectedDID)
    {
      throw GatewayPermissionError.stateChanged
    }
    let expectedAppState = AppStateManager.shared.getState(for: expectedDID)
    let expectedAppStateUserDID = AppStateManager.shared.lifecycle.userDID

    return GatewayPermissionContinuitySnapshot(
      did: expectedDID,
      client: expectedClient,
      appState: expectedAppState,
      appStateUserDID: expectedAppStateUserDID
    )
  }

  @MainActor
  private func validatePermissionContinuity(against snapshot: GatewayPermissionContinuitySnapshot) throws {
    if Task.isCancelled {
      throw GatewayPermissionError.cancelled
    }

    if isAuthenticationCancelled {
      logger.error("Authentication was cancelled during permission upgrade")
      throw GatewayPermissionError.cancelled
    }

    if isSwitchingAccount
      || (AppStateManager.shared.authentication === self
        && !AppStateManager.shared.allowsPermissionRequest(for: snapshot.did))
    {
      logger.error("Account switch began during permission upgrade")
      throw GatewayPermissionError.stateChanged
    }

    // Verify DID state is unchanged and still authenticated
    guard case .authenticated(let currentDID) = self.state, currentDID == snapshot.did else {
      logger.error("Auth state changed during permission upgrade (expected \(snapshot.did))")
      throw GatewayPermissionError.stateChanged
    }

    // Verify client instance is unchanged
    guard let currentClient = self.client, currentClient === snapshot.client else {
      logger.error("Client instance changed during permission upgrade")
      throw GatewayPermissionError.stateChanged
    }

    // Verify AppState lifecycle userDID is unchanged (including nil transitions)
    let currentLifecycleUserDID = AppStateManager.shared.lifecycle.userDID
    guard currentLifecycleUserDID == snapshot.appStateUserDID else {
      logger.error(
        "AppState lifecycle userDID changed during permission upgrade (expected \(String(describing: snapshot.appStateUserDID)), got \(String(describing: currentLifecycleUserDID)))"
      )
      throw GatewayPermissionError.stateChanged
    }

    // Verify AppState instance is unchanged
    let currentAppState = AppStateManager.shared.getState(for: snapshot.did)
    guard currentAppState === snapshot.appState else {
      logger.error("AppState instance changed during permission upgrade")
      throw GatewayPermissionError.stateChanged
    }
  }

  @MainActor
  private func currentGatewayGrants(for snapshot: GatewayPermissionContinuitySnapshot) async throws -> Set<String> {
    let revision = authSessionRevision
    let currentScopes: Set<String>
    do {
      if let hook = fetchGrantedScopesHook {
        currentScopes = try await hook(snapshot.did)
      } else {
        currentScopes = try await snapshot.client.fetchGrantedScopes(for: snapshot.did)
      }
    } catch {
      if revision == authSessionRevision, EncryptedSpacePermissions.sessionRejected(error) {
        try validatePermissionContinuity(against: snapshot)
        AppState.forgetGrantedOAuthScopes(for: snapshot.did)
      }
      if Task.isCancelled || error is CancellationError {
        throw GatewayPermissionError.cancelled
      }
      throw error
    }

    // Validate continuity snapshot before already-granted return
    try validatePermissionContinuity(against: snapshot)

    guard revision == authSessionRevision else { throw GatewayPermissionError.stateChanged }
    snapshot.appState?.recordGrantedOAuthScopes(currentScopes)
    return currentScopes
  }

  /// Adds the workspace and channel permissions to this session. Called from a tap on a
  /// workspace action; a session that already holds them returns without opening a browser.
  @MainActor
  func ensureWorkspacePermissions(present: @escaping @MainActor (URL) async throws -> URL) async throws {
    let snapshot = try capturePermissionContinuitySnapshot()
    let current = try await currentGatewayGrants(for: snapshot)
    let missing = WorkspacePermissions.missing(in: current, for: snapshot.did)
    guard !missing.isEmpty else {
      await snapshot.appState?.refreshChatEligibility(current)
      try validatePermissionContinuity(against: snapshot)
      return
    }
    let granted = try await requestGatewayScopes(
      EncryptedSpacePermissions.chatUpgrade(missing, granted: current, for: snapshot.did),
      label: "workspaces",
      present: present
    )
    try validatePermissionContinuity(against: snapshot)
    guard WorkspacePermissions.missing(in: granted, for: snapshot.did).isEmpty else {
      throw GatewayPermissionError.permissionDenied
    }
    await snapshot.appState?.refreshChatEligibility(granted)
    try validatePermissionContinuity(against: snapshot)
  }

  /// The Circle and its recovery mailbox are protected by different permissions.
  /// A live read must succeed before we ask for either, so an outage cannot trigger consent.
  @MainActor
  func ensureEncryptedCirclePermissions(
    present: @escaping @MainActor (URL) async throws -> URL
  ) async throws {
    let snapshot = try capturePermissionContinuitySnapshot()
    let current = try await currentGatewayGrants(for: snapshot)
    let required = EncryptedSpacePermissions.encryptedCircle
    let missing = EncryptedSpacePermissions.missing(required, in: current, for: snapshot.did)
    guard !missing.isEmpty else {
      await snapshot.appState?.refreshChatEligibility(current)
      try validatePermissionContinuity(against: snapshot)
      return
    }
    let granted = try await requestGatewayScopes(
      EncryptedSpacePermissions.chatUpgrade(missing, granted: current, for: snapshot.did),
      label: "encrypted Circles",
      present: present
    )
    try validatePermissionContinuity(against: snapshot)
    guard GatewayScopeGrantMatching.grants(granted, coverAll: required, accountDID: snapshot.did) else {
      throw GatewayPermissionError.permissionDenied
    }
    await snapshot.appState?.refreshChatEligibility(granted)
    try validatePermissionContinuity(against: snapshot)
  }

  /// Ensures that the specified gateway permission is granted for the currently authenticated user.
  /// If the permission is already granted, returns immediately without opening a browser.
  /// Otherwise, initiates a progressive JIT OAuth upgrade flow via Nest and the Petrel client.
  ///
  /// - Parameters:
  ///   - permission: The progressive gateway permission scope to ensure.
  ///   - present: A closure that presents the authorization URL (e.g. via `ASWebAuthenticationSession`)
  ///              and returns the resulting callback URL.
  /// - Throws: `GatewayPermissionError` if unauthenticated, cancelled, denied, state changed, or upgrade failed.
  @MainActor
  public func ensureGatewayPermission(
    _ permission: GatewayPermission,
    present: @escaping @MainActor (URL) async throws -> URL
  ) async throws {
    // Check Task cancellation at start
    if Task.isCancelled {
      throw GatewayPermissionError.cancelled
    }

    // 1. Snapshot authenticated DID / client / current AppState
    let snapshot = try capturePermissionContinuitySnapshot()

    // 2. Fetch granted scopes (throwing - transport errors throw and never mean an empty grant)
    let currentScopes = try await currentGatewayGrants(for: snapshot)

    // 3. Skip browser if grant present
    if GatewayScopeGrantMatching.grants(currentScopes, cover: permission.rawValue, accountDID: snapshot.did)
      || permission.isGranted(by: currentScopes) {
      logger.info("Gateway permission \(permission.rawValue) is already granted for \(snapshot.did)")
      return
    }

    // 4. Coalesce / reject concurrent flow
    // Discard a cancelled in-flight record before coalescing/rejecting so a new
    // request for the same permission can proceed.
    if let existing = inFlightPermission, existing.task.isCancelled {
      inFlightPermission = nil
    }

    if let existing = inFlightPermission {
      if existing.permission == permission && existing.did == snapshot.did {
        logger.info("Coalescing concurrent permission request for \(permission.rawValue)")
        do {
          let waiter = CoalescedPermissionWaiter()
          try await waiter.wait(for: existing.task)
        } catch {
          if Task.isCancelled || error is CancellationError || (error as? GatewayPermissionError) == .cancelled {
            throw GatewayPermissionError.cancelled
          }
          throw error
        }
        if Task.isCancelled {
          throw GatewayPermissionError.cancelled
        }
        return
      } else {
        logger.warning(
          "Rejecting concurrent permission request for \(permission.rawValue) (active: \(existing.permission.rawValue))"
        )
        throw GatewayPermissionError.alreadyInProgress
      }
    }

    if inFlightScopeSetUpgrade != nil {
      logger.warning("Rejecting permission request for \(permission.rawValue): a scope-set upgrade is in progress")
      throw GatewayPermissionError.alreadyInProgress
    }

    // 5. Create unique request generation ID and structured in-flight task
    let requestID = UUID()
    let upgradeTask = Task { @MainActor [weak self] () -> Void in
      guard let self = self else { throw GatewayPermissionError.clientUnavailable }
      try await self.performGatewayScopeUpgrade(
        permission: permission,
        currentScopes: currentScopes,
        snapshot: snapshot,
        present: present
      )
    }

    self.inFlightPermission = InFlightPermissionRequest(
      id: requestID,
      permission: permission,
      did: snapshot.did,
      task: upgradeTask
    )

    defer {
      if self.inFlightPermission?.id == requestID {
        self.inFlightPermission = nil
      }
    }

    do {
      try await withTaskCancellationHandler {
        try await upgradeTask.value
      } onCancel: {
        upgradeTask.cancel()
        Task { @MainActor [weak self] in
          if self?.inFlightPermission?.id == requestID {
            self?.inFlightPermission = nil
          }
        }
      }
    } catch {
      if Task.isCancelled || error is CancellationError || (error as? GatewayPermissionError) == .cancelled {
        throw GatewayPermissionError.cancelled
      }
      throw error
    }
  }

  @MainActor
  private func performGatewayScopeUpgrade(
    permission: GatewayPermission,
    currentScopes: Set<String>,
    snapshot: GatewayPermissionContinuitySnapshot,
    present: @MainActor (URL) async throws -> URL
  ) async throws {
    let grantedScopes = try await performGatewayScopeUpgrade(
      scopes: EncryptedSpacePermissions.replacements(in: currentScopes, for: snapshot.did).union([permission.rawValue]),
      label: permission.rawValue,
      snapshot: snapshot,
      present: present
    )

    // Verify actual returned grant contains requested permission
    guard GatewayScopeGrantMatching.grants(grantedScopes, cover: permission.rawValue, accountDID: snapshot.did)
      || permission.isGranted(by: grantedScopes) else {
      logger.error("Returned scopes missing requested permission \(permission.rawValue): \(grantedScopes)")
      throw GatewayPermissionError.missingGrantedScope(permission)
    }

    logger.info("Successfully upgraded gateway permission for \(permission.rawValue)")
  }

  /// Runs one gateway scope upgrade for `scopes` and returns everything the session now
  /// holds. The caller decides whether that grant is enough.
  @MainActor
  private func performGatewayScopeUpgrade(
    scopes: Set<String>,
    label: String,
    snapshot: GatewayPermissionContinuitySnapshot,
    present: @MainActor (URL) async throws -> URL
  ) async throws -> Set<String> {
    let callbackURL = GatewayPermission.permissionCallbackURL

    // Check Task cancellation at start
    if Task.isCancelled {
      throw GatewayPermissionError.cancelled
    }

    // Start gateway scope upgrade
    let authURL: URL
    do {
      if let hook = startGatewayScopeUpgradeHook {
        authURL = try await hook(scopes, snapshot.did, callbackURL)
      } else {
        authURL = try await snapshot.client.startGatewayScopeUpgrade(
          requesting: scopes,
          for: snapshot.did,
          callbackURL: callbackURL
        )
      }
    } catch {
      if Task.isCancelled || error is CancellationError {
        logger.info("Gateway permission upgrade start cancelled for \(label)")
        throw GatewayPermissionError.cancelled
      }
      if let authError = error as? AuthError, authError == .cancelled {
        logger.info("Gateway permission upgrade AuthError.cancelled for \(label)")
        throw GatewayPermissionError.cancelled
      }
      if let gwError = error as? GatewayPermissionError {
        throw gwError
      }
      let message = error.localizedDescription
      logger.error("Gateway permission upgrade start failed for \(label): \(message)")
      throw GatewayPermissionError.upgradeFailed(message)
    }

    // Validate continuity snapshot before presentation
    try validatePermissionContinuity(against: snapshot)

    // Present auth URL via presentation handler
    let returnedCallbackURL: URL
    do {
      returnedCallbackURL = try await present(authURL)
    } catch {
      await snapshot.client.cancelOAuthFlow()
      if Task.isCancelled || error is CancellationError {
        logger.info("Gateway permission upgrade cancelled by user for \(label)")
        throw GatewayPermissionError.cancelled
      }
      #if canImport(AuthenticationServices)
        if let asError = error as? ASWebAuthenticationSessionError, asError.code == .canceledLogin {
          logger.info("Gateway permission upgrade ASWebAuthenticationSession cancelled by user for \(label)")
          throw GatewayPermissionError.cancelled
        }
      #endif
      if let authError = error as? AuthError, authError == .cancelled {
        logger.info("Gateway permission upgrade AuthError.cancelled for \(label)")
        throw GatewayPermissionError.cancelled
      }
      if let gwError = error as? GatewayPermissionError, gwError == .cancelled {
        throw gwError
      }
      logger.error("Gateway permission presentation failed: \(error.localizedDescription)")
      throw error
    }

    // Validate continuity snapshot before complete/redeem
    try validatePermissionContinuity(against: snapshot)

    // Complete gateway scope upgrade
    let grantedScopes: Set<String>
    do {
      if let hook = completeGatewayScopeUpgradeHook {
        grantedScopes = try await hook(returnedCallbackURL, snapshot.did)
      } else {
        grantedScopes = try await snapshot.client.completeGatewayScopeUpgrade(
          callbackURL: returnedCallbackURL,
          for: snapshot.did
        )
      }
      // Promotion changes the credential even when DID, client and AuthState stay equal.
      // Advance before checking the grant: a partial grant can still replace the session.
      advanceAuthSessionRevision()
    } catch {
      if Task.isCancelled || error is CancellationError {
        logger.info("Gateway permission upgrade complete cancelled for \(label)")
        throw GatewayPermissionError.cancelled
      }
      if let authError = error as? AuthError, authError == .cancelled {
        logger.info("Gateway permission upgrade complete AuthError.cancelled for \(label)")
        throw GatewayPermissionError.cancelled
      }
      if let gwError = error as? GatewayPermissionError {
        throw gwError
      }
      let message = error.localizedDescription
      logger.error("Gateway permission upgrade completion failed for \(label): \(message)")
      if message.localizedCaseInsensitiveContains("callback") {
        throw GatewayPermissionError.invalidCallbackURL
      }
      throw GatewayPermissionError.upgradeFailed(message)
    }

    // Validate continuity snapshot after completion
    try validatePermissionContinuity(against: snapshot)
    snapshot.appState?.recordGrantedOAuthScopes(grantedScopes)
    return grantedScopes
  }

  /// Asks the gateway for `scopes` in a single consent and returns everything the session
  /// holds afterwards. For features that need several scopes together; a request that
  /// would overlap another upgrade is refused, and a repeat of the same request shares
  /// the consent already on screen.
  ///
  /// - Throws: `GatewayPermissionError` if unauthenticated, cancelled, denied, state changed,
  ///   or the upgrade failed. The session is left as it was on failure.
  @MainActor
  public func requestGatewayScopes(
    _ scopes: Set<String>,
    label: String,
    present: @escaping @MainActor (URL) async throws -> URL
  ) async throws -> Set<String> {
    if Task.isCancelled {
      throw GatewayPermissionError.cancelled
    }
    guard !scopes.isEmpty else {
      throw GatewayPermissionError.upgradeFailed("No scopes were requested")
    }
    let snapshot = try capturePermissionContinuitySnapshot()

    if let existing = inFlightPermission, existing.task.isCancelled {
      inFlightPermission = nil
    }
    guard inFlightPermission == nil else {
      logger.warning("Rejecting scope-set upgrade for \(label): another permission request is in progress")
      throw GatewayPermissionError.alreadyInProgress
    }

    let upgradeTask: Task<Set<String>, Error>
    if let existing = inFlightScopeSetUpgrade, !existing.task.isCancelled {
      guard existing.did == snapshot.did, existing.scopes == scopes else {
        throw GatewayPermissionError.alreadyInProgress
      }
      logger.info("Sharing the in-flight scope-set upgrade for \(label)")
      upgradeTask = existing.task
    } else {
      upgradeTask = Task { @MainActor [weak self] () -> Set<String> in
        guard let self else { throw GatewayPermissionError.clientUnavailable }
        return try await self.performGatewayScopeUpgrade(
          scopes: scopes,
          label: label,
          snapshot: snapshot,
          present: present
        )
      }
      inFlightScopeSetUpgrade = ScopeSetUpgrade(did: snapshot.did, scopes: scopes, task: upgradeTask)
    }
    defer {
      if inFlightScopeSetUpgrade?.task == upgradeTask {
        inFlightScopeSetUpgrade = nil
      }
    }

    do {
      let grantedScopes = try await upgradeTask.value
      try validatePermissionContinuity(against: snapshot)
      logger.info("Gateway scope-set upgrade finished for \(label)")
      return grantedScopes
    } catch {
      if Task.isCancelled || error is CancellationError || (error as? GatewayPermissionError) == .cancelled {
        throw GatewayPermissionError.cancelled
      }
      throw error
    }
  }

  // MARK: - Account Management

  /// Account information struct
  struct AccountInfo: Identifiable, Equatable {
    let did: String
    let handle: String?
    var isActive: Bool = false
    var cachedHandle: String?
    var cachedDisplayName: String?
    var cachedAvatarURL: URL?
    /// Approving member DID from the Atmosphere Groups OAuth `member` claim (`nil` for personal accounts).
    var approvingMemberDID: String?
    /// Cached or resolved handle for `approvingMemberDID`, when known.
    var approvingMemberHandle: String?

    var id: String { did }

    var isGroupSession: Bool {
      approvingMemberDID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    var groupPresentation: GroupSessionPresentation? {
      guard let memberDID = approvingMemberDID?.trimmingCharacters(in: .whitespacesAndNewlines),
        !memberDID.isEmpty
      else {
        return nil
      }
      return GroupSessionPresentation(
        groupDID: did,
        groupHandle: loginHandle,
        groupDisplayName: cachedDisplayName,
        approvingMemberDID: memberDID,
        approvingMemberHandle: approvingMemberHandle
      )
    }

    var loginHandle: String? {
      Self.loginHandleCandidate(handle) ?? Self.loginHandleCandidate(cachedHandle)
    }

    static func loginHandleCandidate(_ value: String?) -> String? {
      guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
        !trimmed.isEmpty,
        !trimmed.lowercased().hasPrefix("did:")
      else {
        return nil
      }

      return trimmed
    }

    static func == (lhs: AccountInfo, rhs: AccountInfo) -> Bool {
      lhs.did == rhs.did
    }
  }

  // MARK: - Handle Storage

  #if DEBUG
    nonisolated(unsafe) private static var ephemeralHandles: [String: String] = [:]
    nonisolated(unsafe) private static var ephemeralAccountOrder: [String] = []
    nonisolated(unsafe) private static var ephemeralProfileData: [String: [String: String?]] = [:]

    private var isE2EMode: Bool {
      ProcessInfo.processInfo.arguments.contains("--e2e-mode")
    }
  #endif

  /// Records a local handle transition for the currently authenticated account.
  /// Validates that the manager is authenticated for the expected DID with an active client,
  /// validates that the handle is a canonical nonempty non-DID string, and updates local
  /// state and persistent handle storage atomically enough that future JIT / expired reauth / account switching uses the new handle.
  ///
  /// - Parameters:
  ///   - newHandle: The new handle string.
  ///   - expectedDID: The DID expected to be currently authenticated.
  /// - Throws: `AuthError.invalidSession` if not authenticated or DID mismatch,
  ///           `AuthError.clientNotInitialized` if client is missing,
  ///           `AuthError.invalidHandle` if handle is empty, malformed, or starts with `did:`.
  @MainActor
  func recordCurrentHandleChange(_ newHandle: String, for expectedDID: String) throws {
    guard case .authenticated(let currentDID) = self.state, currentDID == expectedDID, !expectedDID.isEmpty else {
      logger.error("Handle change rejected: auth state is not authenticated for expected DID: \(expectedDID)")
      throw AuthError.invalidSession
    }

    guard self.client != nil else {
      logger.error("Handle change rejected: client not initialized")
      throw AuthError.clientNotInitialized
    }

    var trimmed = newHandle.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("@") {
      trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    trimmed = trimmed.lowercased()

    guard !trimmed.isEmpty,
      !trimmed.hasPrefix("did:"),
      let parsedHandle = try? Handle(handleString: trimmed)
    else {
      logger.error("Handle change rejected invalid handle: '\(newHandle)'")
      throw AuthError.invalidHandle
    }

    let canonicalHandle = parsedHandle.value
    // 1. Update in-memory current handle
    self.handle = canonicalHandle

    // 2. Update persistent handle storage for this DID
    storeHandle(canonicalHandle, for: expectedDID)

    // 3. Update cached profile data handle
    let existingProfile = getCachedProfileData(for: expectedDID)
    cacheProfileData(
      for: expectedDID,
      handle: canonicalHandle,
      displayName: existingProfile?.displayName,
      avatarURL: existingProfile?.avatarURL
    )

    // 4. Ensure DID is present in account order metadata
    var order = getAccountOrder()
    if !order.contains(expectedDID) {
      order.insert(expectedDID, at: 0)
      saveAccountOrder(order)
    }

    // 5. Update in-memory availableAccounts entry if present
    if let index = availableAccounts.firstIndex(where: { $0.did == expectedDID }) {
      availableAccounts[index] = availableAccounts[index].withUpdatedHandle(canonicalHandle)
    }

    // 6. Update expiredAccountInfo if it targets this DID
    if expiredAccountInfo?.did == expectedDID {
      expiredAccountInfo = makeExpiredAccountInfo(for: expectedDID, isActive: expiredAccountInfo?.isActive ?? false)
    }

    logger.info("Successfully recorded handle transition to '\(canonicalHandle)' for DID: \(expectedDID)")
  }
  /// Store handle for a specific DID
  func storeHandle(_ handle: String, for did: String) {
    guard let loginHandle = AccountInfo.loginHandleCandidate(handle) else {
      logger.warning(.invalidHandleIgnored)
      return
    }

    #if DEBUG
      if isE2EMode {
        Self.ephemeralHandles[did] = loginHandle
        return
      }
    #endif

    var handles = getStoredHandles()
    handles[did] = loginHandle

    if let data = try? JSONEncoder().encode(handles) {
      userDefaults.set(data, forKey: handleStorageKey)
    }
  }

  /// Get stored handle for a specific DID
  func getStoredHandle(for did: String) -> String? {
    let handles = getStoredHandles()
    return AccountInfo.loginHandleCandidate(handles[did])
  }

  /// Get all stored handles
  func getStoredHandles() -> [String: String] {
    #if DEBUG
      if isE2EMode {
        return Self.ephemeralHandles.compactMapValues { AccountInfo.loginHandleCandidate($0) }
      }
    #endif

    guard let data = userDefaults.data(forKey: handleStorageKey),
      let handles = try? JSONDecoder().decode([String: String].self, from: data)
    else {
      return [:]
    }
    return handles.compactMapValues { AccountInfo.loginHandleCandidate($0) }
  }

  /// Remove stored handle for a specific DID
  private func removeStoredHandle(for did: String) {
    #if DEBUG
      if isE2EMode {
        Self.ephemeralHandles.removeValue(forKey: did)
        Self.ephemeralAccountOrder.removeAll { $0 == did }
        return
      }
    #endif

    var handles = getStoredHandles()
    handles.removeValue(forKey: did)

    if let data = try? JSONEncoder().encode(handles) {
      userDefaults.set(data, forKey: handleStorageKey)
    }

    // Also remove from account order
    var order = getAccountOrder()
    order.removeAll { $0 == did }
    saveAccountOrder(order)
  }

  /// Get stored account order (array of DIDs)
  private func getAccountOrder() -> [String] {
    #if DEBUG
      if isE2EMode {
        return Self.ephemeralAccountOrder
      }
    #endif

    guard let data = userDefaults.data(forKey: accountOrderKey),
      let order = try? JSONDecoder().decode([String].self, from: data)
    else {
      return []
    }
    return order
  }

  /// Save account order
  private func saveAccountOrder(_ order: [String]) {
    #if DEBUG
      if isE2EMode {
        Self.ephemeralAccountOrder = order
        return
      }
    #endif

    if let data = try? JSONEncoder().encode(order) {
      userDefaults.set(data, forKey: accountOrderKey)
    }
  }

  /// Update account order (called from UI when user reorders)
  @MainActor
  func updateAccountOrder(_ orderedDIDs: [String]) {
    logger.info(.accountOrderUpdated)
    saveAccountOrder(orderedDIDs)
  }

  /// Cache profile data for an account to avoid showing DID during switches
  @MainActor
  func cacheProfileData(for did: String, handle: String?, displayName: String?, avatarURL: URL?) {
    let key = "cached_profile_\(did)"
    let profileData: [String: String?] = [
      "handle": AccountInfo.loginHandleCandidate(handle),
      "displayName": displayName,
      "avatarURL": avatarURL?.absoluteString
    ]

    #if DEBUG
      if isE2EMode {
        Self.ephemeralProfileData[did] = profileData
        logger.debug(.profileDataCached)
        return
      }
    #endif

    if let data = try? JSONEncoder().encode(profileData) {
      userDefaults.set(data, forKey: key)
      logger.debug(.profileDataCached)
    }
  }

  /// Get cached profile data for an account
  nonisolated func getCachedProfileData(for did: String) -> (
    handle: String?, displayName: String?, avatarURL: URL?
  )? {
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--e2e-mode") {
        if let profileData = Self.ephemeralProfileData[did] {
          let handle = AccountInfo.loginHandleCandidate(profileData["handle"] as? String)
          let displayName = profileData["displayName"] as? String
          let avatarURL = (profileData["avatarURL"] as? String).flatMap { URL(string: $0) }
          return (handle: handle, displayName: displayName, avatarURL: avatarURL)
        }
        return nil
      }
    #endif

    let key = "cached_profile_\(did)"
    guard let data = userDefaults.data(forKey: key),
      let profileData = try? JSONDecoder().decode([String: String?].self, from: data)
    else {
      return nil
    }

    let avatarURL: URL? =
      if let urlString = profileData["avatarURL"] as? String {
        URL(string: urlString)
      } else {
        nil
      }

    return (
      handle: AccountInfo.loginHandleCandidate(profileData["handle"] as? String),
      displayName: profileData["displayName"] as? String,
      avatarURL: avatarURL
    )
  }

  private func makeExpiredAccountInfo(for did: String, isActive: Bool = false) -> AccountInfo {
    let cachedProfile = getCachedProfileData(for: did)
    return AccountInfo(
      did: did,
      handle: getStoredHandle(for: did),
      isActive: isActive,
      cachedHandle: cachedProfile?.handle,
      cachedDisplayName: cachedProfile?.displayName,
      cachedAvatarURL: cachedProfile?.avatarURL
    )
  }

  /// Remove an account from the switcher. Keeps encrypted chats, Circle keys, and local history
  /// on this device by default; pass `erasingChats: true` to retire the MLS device and wipe all
  /// local data.
  @MainActor
  func removeAccount(did: String, erasingChats: Bool = false) async throws {
    logger.info(.accountRemovalStarted)

    // Removing the signed-in account signs it out first, so no screen keeps using its suspended
    // services and the shared client never silently continues as another stored account.
    if case .authenticated(let currentDID) = state, currentDID == did {
      await AppStateManager.shared.logout(isManual: true, erasingChats: erasingChats)
      await ensureClientInitializedForAccountOperations()
    }

    NotificationCenter.default.post(
      name: .circleAccountInvalidated,
      object: nil,
      userInfo: ["accountDID": did]
    )

    // Clean up cached AppState and either preserve or wipe persistent MLS and local data.
    try await AppStateManager.shared.removeAccount(did, erasingChats: erasingChats)
    AppState.forgetGrantedOAuthScopes(for: did)

    removeStoredHandle(for: did)
    if inFlightPermission?.did == did {
      cancelInFlightPermissionUpgrade()
    }
    if let client = client {
      do {
        try await client.removeAccount(did: did)
        logger.info(.accountRemovalSuccessful)
      } catch {
        logger.error(.accountRemovalFailed)
      }
    }

    // Purge memory-only Circle caches for the removed account.
    await CircleFeedCache.shared.purge(accountDID: did)
    await CircleMediaLoader.shared.purge(accountDID: did)
    await CircleNotificationCache.shared.purge(accountDID: did)
    await CircleKeyStoreRegistry.shared.invalidate(accountDID: did)
    await refreshAvailableAccounts()
  }

  /// Get list of all available accounts
  @MainActor
  func refreshAvailableAccounts() async {
    await ensureClientInitializedForAccountOperations()

    let currentDID: String?
    if case .authenticated(let did) = state {
      currentDID = did
    } else {
      currentDID = nil
    }

    guard let client = client else {
      updateAvailableAccountsFromStoredHandles(activeDID: currentDID)
      return
    }

    let accounts = await client.listAccounts()
    logger.info(.accountsListed)

    var accountInfos: [AccountInfo] = []
    accountInfos.reserveCapacity(accounts.count)

    for account in accounts {
      var handle: String?

      if account.did == currentDID {
        handle = try? await client.getHandle()
        if let handle {
          storeHandle(handle, for: account.did)
        }
      } else {
        handle = getStoredHandle(for: account.did)
      }

      let cachedProfile = getCachedProfileData(for: account.did)
      let approvingMemberDID = await client.approvingMemberDID(for: account.did)
      let approvingMemberHandle = resolveCachedApprovingMemberHandle(for: approvingMemberDID)
      accountInfos.append(
        AccountInfo(
          did: account.did,
          handle: handle,
          isActive: account.did == currentDID,
          cachedHandle: cachedProfile?.handle,
          cachedDisplayName: cachedProfile?.displayName,
          cachedAvatarURL: cachedProfile?.avatarURL,
          approvingMemberDID: approvingMemberDID,
          approvingMemberHandle: approvingMemberHandle
        )
      )
    }

    let storedHandles = getStoredHandles()
    for (storedDID, storedHandle) in storedHandles
    where !accountInfos.contains(where: { $0.did == storedDID }) {
      let cachedProfile = getCachedProfileData(for: storedDID)
      accountInfos.append(
        AccountInfo(
          did: storedDID,
          handle: storedHandle,
          isActive: storedDID == currentDID,
          cachedHandle: cachedProfile?.handle,
          cachedDisplayName: cachedProfile?.displayName,
          cachedAvatarURL: cachedProfile?.avatarURL
        )
      )
    }

    // The awaits above can span a sign-out or switch. Mark the account that is
    // signed in now, so a refresh that began before logout can't republish it as active.
    let activeDIDNow = state.userDID
    for index in accountInfos.indices {
      accountInfos[index].isActive = accountInfos[index].did == activeDIDNow
    }

    // Apply custom ordering if available
    let savedOrder = getAccountOrder()
    if !savedOrder.isEmpty {
      // Sort by saved order, with unordered accounts at the end (alphabetically)
      availableAccounts = accountInfos.sorted { lhs, rhs in
        let lhsIndex = savedOrder.firstIndex(of: lhs.did)
        let rhsIndex = savedOrder.firstIndex(of: rhs.did)

        switch (lhsIndex, rhsIndex) {
        case (.some(let lIdx), .some(let rIdx)):
          return lIdx < rIdx
        case (.some, .none):
          return true
        case (.none, .some):
          return false
        case (.none, .none):
          let lhsHandle = lhs.handle ?? lhs.did
          let rhsHandle = rhs.handle ?? rhs.did
          return lhsHandle.localizedCaseInsensitiveCompare(rhsHandle) == .orderedAscending
        }
      }
    } else {
      // No custom order, sort alphabetically
      availableAccounts = accountInfos.sorted { lhs, rhs in
        let lhsHandle = lhs.handle ?? lhs.did
        let rhsHandle = rhs.handle ?? rhs.did
        return lhsHandle.localizedCaseInsensitiveCompare(rhsHandle) == .orderedAscending
      }
    }
  }

  @MainActor
  private func ensureClientInitializedForAccountOperations() async {
    guard client == nil else { return }

    logger.info(.clientRecreatedForAccountOps)

    #if targetEnvironment(simulator)
      let accessGroup: String? = nil
    #else
      let accessGroup: String? = KeychainPlatformKeyStore.resolvedAccessGroup(
        suffix: "blue.catbird.shared")
    #endif

    #if DEBUG
      replaceClient(
        try? await ATProtoClient(
          oauthConfig: oauthConfig,
          namespace: "blue.catbird",
          authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: AuthenticationManager.gatewayURL)),
          userAgent: "Catbird/1.0",
          bskyAppViewDID: customAppViewDID,
          bskyChatDID: customChatDID,
          accessGroup: accessGroup
        ))
    #else
      replaceClient(
        try? await ATProtoClient(
          oauthConfig: oauthConfig,
          namespace: "blue.catbird",
          authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: AuthenticationManager.gatewayURL)),
          userAgent: "Catbird/1.0",
          bskyAppViewDID: customAppViewDID,
          bskyChatDID: customChatDID,
          accessGroup: accessGroup
        ))
    #endif
    await client?.networkService.setRequestIDHeader(name: "X-Catbird-Request-Id")

    // P107: client init already validated session/credentials; redundant applicationDidBecomeActive removed
    await client?.setAuthProgressDelegate(self)
    await client?.setFailureDelegate(self)
    if let client = client { await client.setAuthenticationDelegate(self) }
  }

  /// Update the available accounts list from locally stored handles when the client is unavailable.
  private func updateAvailableAccountsFromStoredHandles(activeDID: String?) {
    let storedHandles = getStoredHandles()

    guard !storedHandles.isEmpty else {
      availableAccounts = []
      return
    }

    let infos = storedHandles.map { did, handle in
      let cachedProfile = getCachedProfileData(for: did)
      return AccountInfo(
        did: did,
        handle: handle,
        isActive: did == activeDID,
        cachedHandle: cachedProfile?.handle,
        cachedDisplayName: cachedProfile?.displayName,
        cachedAvatarURL: cachedProfile?.avatarURL
      )
    }

    // Apply custom ordering if available
    let savedOrder = getAccountOrder()
    if !savedOrder.isEmpty {
      availableAccounts = infos.sorted { lhs, rhs in
        let lhsIndex = savedOrder.firstIndex(of: lhs.did)
        let rhsIndex = savedOrder.firstIndex(of: rhs.did)

        switch (lhsIndex, rhsIndex) {
        case (.some(let lIdx), .some(let rIdx)):
          return lIdx < rIdx
        case (.some, .none):
          return true
        case (.none, .some):
          return false
        case (.none, .none):
          let lhsHandle = lhs.handle ?? lhs.did
          let rhsHandle = rhs.handle ?? rhs.did
          return lhsHandle.localizedCaseInsensitiveCompare(rhsHandle) == .orderedAscending
        }
      }
    } else {
      availableAccounts = infos.sorted { lhs, rhs in
        let lhsHandle = lhs.handle ?? lhs.did
        let rhsHandle = rhs.handle ?? rhs.did
        return lhsHandle.localizedCaseInsensitiveCompare(rhsHandle) == .orderedAscending
      }
    }
  }

  /// Switch to a different account
  @MainActor
  func switchToAccount(did: String) async throws {
    let targetDID = try validatedUserDID(did, source: "switchToAccount.request")

    logger.info(.accountSwitchStarted)
    logger.debug(.accountSwitchStarted)

    // ═══════════════════════════════════════════════════════════════════════════
    // CRITICAL FIX (2024-12): Prevent re-entrancy during account switching
    // ═══════════════════════════════════════════════════════════════════════════
    //
    // Problem: Rapid account switching causes "death spiral":
    // 1. Switch A → B starts, opens B's database
    // 2. User taps switch B → C before A→B completes
    // 3. A's database still closing, B's opening, C's requested
    // 4. WAL files get corrupted, "SQLite error 7: out of memory"
    //
    // Solution: Guard against re-entrancy and wait for previous switch to complete
    //
    // ═══════════════════════════════════════════════════════════════════════════
    guard !isSwitchingAccount else {
      logger.warning(.accountSwitchAlreadyInProgress)
      throw AuthError.accountSwitchInProgress
    }

    logger.debug(.accountSwitchClientInitializing)
    await ensureClientInitializedForAccountOperations()

    guard let client = client else {
      logger.error(.accountSwitchClientUnavailable)
      throw AuthError.clientNotInitialized
    }
    logger.debug(.accountSwitchProceeding)

    if case .authenticated(let currentDid) = state, currentDid == targetDID {
      logger.info(.accountSwitchAlreadyActive)
      return
    }

    logger.info(.accountSwitchProceeding)
    logger.debug(.accountSwitchProceeding)
    isSwitchingAccount = true
    cancelInFlightPermissionUpgrade()
    if case .authenticated(let currentDid) = state {
      logger.info(.accountSwitchMLSCleanupStarted)
      await AppStateManager.shared.prepareMLSStorageReset(for: currentDid)
      logger.info(.accountSwitchMLSCoreShutdownSuccess)
    }

    // Purge memory-only Circle caches for the previous account so the target
    // account never reuses the prior account's permissioned responses.
    if let previousDID = state.userDID, previousDID != targetDID {
      NotificationCenter.default.post(
        name: .circleAccountInvalidated,
        object: nil,
        userInfo: ["accountDID": previousDID, "accountSwitch": true]
      )
      await CircleFeedCache.shared.purge(accountDID: previousDID)
      await CircleMediaLoader.shared.purge(accountDID: previousDID)
      await CircleNotificationCache.shared.purge(accountDID: previousDID)
      await CircleKeyStoreRegistry.shared.invalidate(accountDID: previousDID)
    }

    cancelInFlightPermissionUpgrade()
    do {
      logger.debug(.accountSwitchProceeding)
      updateState(.initializing)

      #if DEBUG
        if let override = Self.switchAccountOverride {
          let (resolvedDID, resolvedHandle) = try await override(targetDID)
          self.handle = resolvedHandle
          updateState(.authenticated(userDID: resolvedDID))
          logger.info(.accountSwitchSuccessful)
          isSwitchingAccount = false
          await refreshAvailableAccounts()
          return
        }
      #endif

      logger.info(.accountSwitchClientSwitchCalled)
      if let switchAccount = dependencyOverrides.switchAccount {
        try await switchAccount(client, targetDID)
      } else {
        try await client.switchToAccount(did: targetDID)
      }
      logger.info(.accountSwitchClientSwitchCompleted)

      logger.debug(.accountSwitchSessionValid)
      // The Bool session check swallows transport/server errors. Preserve the actual
      // refresh error so the switch can roll back without calling an offline session expired.
      // false means refresh was unnecessary, not that authentication failed.
      _ = try await client.refreshToken()
      logger.info(.accountSwitchSessionValid)

      logger.debug(.callbackDIDResolved)
      let newDid = try validatedUserDID(
        try await client.getDid(),
        source: "switchToAccount.resolved"
      )
      logger.debug(.callbackDIDResolved)
      if newDid != targetDID {
        logger.warning(.accountSwitchResolvedDIDMismatch)
      }

      logger.debug(.callbackHandleResolved)
      self.handle = try await client.getHandle()
      logger.debug(.callbackHandleResolved)

      logger.debug(.stateUpdated)
      updateState(.authenticated(userDID: newDid))

      logger.info(.accountSwitchSuccessful)
    } catch {
      logger.error(.accountSwitchFailed)

      // Reset switching flag since we failed
      isSwitchingAccount = false

      if AppStateManager.isReauthenticationFailure(error) {
        expiredAccountInfo = makeExpiredAccountInfo(for: targetDID)
        logger.info(.expiredAccountInfoPrepared)
      } else {
        discardExpiredAccountInfo(for: targetDID)
      }

      // Set state to unauthenticated so the auth UI can handle re-auth
      logger.debug(.stateUpdated)
      updateState(.unauthenticated)
      throw error
    }

    logger.debug(.accountSwitchCompleted)
    isSwitchingAccount = false
    logger.debug(.accountSwitchCompleted)
    await refreshAvailableAccounts()
    logger.info(.accountSwitchCompleted)
  }

  /// Add a new account
  @MainActor
  func addAccount(handle: String) async throws -> URL {
    cancelInFlightPermissionUpgrade()
    hasActiveOAuthFlow = true
    logger.info(.addAccountStarted)

    await ensureClientInitializedForAccountOperations()

    guard let client = client else {
      hasActiveOAuthFlow = false
      let error = AuthError.clientNotInitialized
      updateState(.error(message: Self.userFacingMessage(for: error)))
      throw error
    }

    do {
      try Task.checkCancellation()
      let authURL = try await withTimeout(timeout: networkTimeout) {
        if let startOAuth = self.dependencyOverrides.startOAuth {
          return try await startOAuth(client, handle, nil, nil)
        } else {
          return try await client.startOAuthFlow(identifier: handle)
        }
      }
      self.logger.debug(.addAccountOAuthURLGenerated)

      updateState(.authenticating(progress: .openingBrowser))
      return authURL
    } catch {
      hasActiveOAuthFlow = false
      let finalError: AuthError
      if error is CancellationError {
        finalError = AuthError.cancelled
      } else if case AuthError.timeout = error {
        finalError = AuthError.timeout
      } else if let authError = error as? AuthError {
        finalError = authError
      } else {
        finalError = AuthError.unknown(error)
      }

      logger.error(.addAccountFailed)
      updateState(.error(message: Self.userFacingMessage(for: finalError)))
      throw finalError
    }
  }

  /// Start gateway account creation with the same native nonce binding as login.
  @MainActor
  func startSignUp(pdsURL: URL) async throws -> URL {
    guard let client else {
      throw AuthError.clientNotInitialized
    }
    cancelInFlightPermissionUpgrade()
    hasActiveOAuthFlow = true
    do {
      let authURL: URL
      if let startSignUp = dependencyOverrides.startSignUp {
        authURL = try await startSignUp(client, pdsURL)
      } else {
        authURL = try await client.startSignUpFlow(pdsURL: pdsURL)
      }
      return authURL
    } catch {
      hasActiveOAuthFlow = false
      throw error
    }
  }
  /// Resolves a locally cached/stored non-DID handle for an approving Atmosphere Group member.
  func resolveCachedApprovingMemberHandle(for memberDID: String?) -> String? {
    guard let memberDID = memberDID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !memberDID.isEmpty
    else {
      return nil
    }
    if let cached = AccountInfo.loginHandleCandidate(getCachedProfileData(for: memberDID)?.handle) {
      return cached
    }
    return AccountInfo.loginHandleCandidate(getStoredHandle(for: memberDID))
  }

  /// Get current active account info
  @MainActor
  func getCurrentAccountInfo() async -> AccountInfo? {
    guard case .authenticated(let did) = state, let currentHandle = handle else {
      return nil
    }

    let existing = availableAccounts.first(where: { $0.did == did })
    let existingMemberDID = existing?.approvingMemberDID
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .flatMap { $0.isEmpty ? nil : $0 }
    let approvingMemberDID: String?
    if let existingMemberDID {
      approvingMemberDID = existingMemberDID
    } else {
      approvingMemberDID = await client?.approvingMemberDID(for: did)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .flatMap { $0.isEmpty ? nil : $0 }
    }
    let existingMemberHandle: String? =
      if let approvingMemberDID, existingMemberDID == approvingMemberDID {
        existing?.approvingMemberHandle
      } else {
        nil
      }
    let approvingMemberHandle =
      existingMemberHandle ?? resolveCachedApprovingMemberHandle(for: approvingMemberDID)

    return AccountInfo(
      did: did,
      handle: currentHandle,
      isActive: true,
      cachedHandle: existing?.cachedHandle,
      cachedDisplayName: existing?.cachedDisplayName,
      cachedAvatarURL: existing?.cachedAvatarURL,
      approvingMemberDID: approvingMemberDID,
      approvingMemberHandle: approvingMemberHandle
    )
  }

  // MARK: - Biometric Authentication

  /// Detects the biometric hardware type for labels and settings visibility.
  func configureBiometricAuthentication() async {
    #if DEBUG && os(macOS)
      if CatbirdGatewayConfiguration.current.isRuntimeFixture {
        await MainActor.run {
          self.biometricType = .none
        }
        return
      }
    #endif
    // Do work off the main actor
    let context = LAContext()
    var error: NSError?
    let isAvailable = context.canEvaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics, error: &error)
    let detectedBiometryType: LABiometryType = isAvailable ? context.biometryType : .none

    await MainActor.run {
      self.biometricType = detectedBiometryType
      if isAvailable {
        self.logger.info(.biometricAuthAvailable)
      } else {
        if error != nil {
          self.logger.warning(.biometricAuthNotAvailable)
        } else {
          self.logger.info(.biometricAuthNotAvailable)
        }
      }
    }
  }

  /// Authenticate using biometrics.
  /// - Parameter policy: `.deviceOwnerAuthentication` lets the system offer the device passcode
  ///   after a failed attempt or a biometric lockout; the default accepts biometrics only.
  @MainActor
  func authenticateWithBiometrics(
    reason: String,
    policy: LAPolicy = .deviceOwnerAuthenticationWithBiometrics
  ) async -> Bool {
    guard biometricType != .none else {
      logger.warning(.biometricAuthNotAvailable)
      return false
    }

    let context = LAContext()

    do {
      let success = try await context.evaluatePolicy(
        policy,
        localizedReason: reason
      )

      if success {
        logger.info(.biometricAuthSuccess)
        return true
      } else {
        logger.warning(.biometricAuthFailed)
        return false
      }
    } catch let error as LAError {
      lastBiometricError = error
      switch error.code {
      case .userCancel:
        logger.info(.biometricAuthCancelled)
      case .userFallback:
        logger.info(.biometricAuthFallback)
      case .biometryNotAvailable:
        logger.warning(.biometricAuthNotAvailable)
      case .biometryNotEnrolled:
        logger.warning(.biometricAuthNotEnrolled)
      case .biometryLockout:
        logger.warning(.biometricAuthLockout)
      default:
        logger.error(.biometricAuthError)
      }
      return false
    } catch {
      logger.error(.biometricAuthError)
      return false
    }
  }

  // MARK: - AuthProgressDelegate

  /// Handles authentication progress events from Petrel
  func authenticationProgress(_ event: AuthProgressEvent) async {
    let progress: AuthProgress
    switch event {
    case .resolvingHandle(let handle):
      progress = .resolvingHandle(handle: handle)
    case .fetchingMetadata(let url):
      progress = .fetchingMetadata(url: url)
    case .generatingParameters:
      progress = .generatingAuthURL
    case .exchangingTokens:
      progress = .exchangingTokens
    case .creatingSession:
      progress = .creatingSession
    case .retrying(let operation, let attempt, let maxAttempts):
      progress = .retrying(step: operation, attempt: attempt, maxAttempts: maxAttempts)
    }

    await MainActor.run {
      self.updateState(.authenticating(progress: progress))
    }
  }

  // MARK: - Error Recovery Methods

  /// Attempts to recover from auth failures when connectivity is restored
  @MainActor
  func attemptRecoveryFromNetworkIssues() async {
    logger.info(.networkRecoveryAttemptStarted)

    guard let client = self.client else {
      logger.error(.networkRecoveryClientUnavailable)
      return
    }

    do {
      try await client.attemptRecoveryFromServerFailures()
      logger.info(.networkRecoverySuccessful)
      await checkAuthenticationState()
    } catch {
      logger.error(.networkRecoveryFailed)
      updateState(AuthState.error(message: "Recovery failed: \(error.localizedDescription)"))
    }
  }
}

// MARK: - AuthenticationDelegate

extension AuthenticationManager: AuthenticationDelegate {
  // Called by Petrel when a refresh fails or auth is otherwise required again.
  func authenticationRequired(client: ATProtoClient) {
    logger.error(.authenticationRequiredReceived)
    Task { @MainActor in
      // DEBOUNCE: Avoid multiple triggers
      if self.isHandlingAuthExpiration {
        logger.warning(.authenticationRequiredDuplicateTrigger)
        return
      }
      self.isHandlingAuthExpiration = true

      await self.markCurrentAccountExpiredForReauth(
        client: client, reason: "authentication_required")

      // Only show alert if we couldn't identify the account for auto-reauth
      if self.expiredAccountInfo == nil {
        if self.pendingAuthAlert == nil {
          self.pendingAuthAlert = AuthAlert(
            title: String(localized: "Signed Out", comment: "Alert title when user session expired."),
            message: String(
              localized: "Your session has expired. Please sign in again.",
              comment: "Alert message when user session expired.")
          )
        }
      } else {
        // Clear any existing alert so it doesn't block the auto-reauth flow
        self.pendingAuthAlert = nil
        logger.info(.authenticationRequiredSkipAlert)
      }

      self.updateState(.unauthenticated)
    }
  }
}

// MARK: - AuthFailureDelegate

extension AuthenticationManager: AuthFailureDelegate {
  @MainActor
  func handleCatastrophicAuthFailure(did: String, error: Error, isRetryable: Bool) async {
    logger.error(.catastrophicAuthFailure)

    // DEBOUNCE
    if isHandlingAuthExpiration {
      logger.warning(.catastrophicDuplicateTrigger)
      return
    }
    isHandlingAuthExpiration = true
    // Prime re-auth for the specified DID
    if expiredAccountInfo == nil {
      expiredAccountInfo = makeExpiredAccountInfo(for: did)
    }

    if isRetryable {
      if pendingAuthAlert == nil {
        let message = String(
          localized: "Your server is temporarily unavailable. Try again shortly.",
          comment: "Alert message when PDS server is temporarily unavailable.")
        pendingAuthAlert = AuthAlert(
          title: String(
            localized: "Sign-In Unavailable", comment: "Alert title when PDS server is temporarily unavailable."),
          message: message
        )
      }
    } else {
      // Terminal failure - prefer auto-reauth without alert if possible
      if expiredAccountInfo != nil {
        pendingAuthAlert = nil
        logger.info(.catastrophicSkipAlert)
      } else if pendingAuthAlert == nil {
        pendingAuthAlert = AuthAlert(
          title: String(localized: "Signed Out", comment: "Alert title when session is no longer valid."),
          message: String(
            localized: "Your session is no longer valid. Please sign in again.",
            comment: "Alert message when session is no longer valid.")
        )
      }
    }

    updateState(.unauthenticated)
  }

  @MainActor
  func handleCircuitBreakerOpen(did: String) async {
    logger.warning(.circuitBreakerOpen)
    if pendingAuthAlert == nil {
      pendingAuthAlert = AuthAlert(
        title: String(localized: "Sign-In Paused", comment: "Alert title when authentication circuit breaker opens."),
        message: String(
          localized:
            "We’re seeing repeated failures contacting your server. We’ll retry shortly, or you can sign in again now.",
          comment: "Alert message when authentication circuit breaker opens."
        )
      )
    }
  }
}

// MARK: - User-Facing Sign-In Messages

extension AuthenticationManager {
  /// Plain-language copy for sign-in and account failures shown in the UI.
  /// Technical details (status codes, server errors) belong in logs only.
  static func userFacingMessage(for error: Error) -> String {
    guard let authError = error as? AuthError else {
      return userFacingMessage(forUnderlying: error)
    }
    switch authError {
    case .networkError(let underlying):
      if isHandleResolutionError(underlying) {
        return handleResolutionFailureMessage
      }
      return String(
        localized: "Couldn’t reach the server. Check your connection and try again.",
        comment: "Sign-in error message when offline.")
    case .timeout:
      return String(
        localized: "Signing in took too long. Try again.", comment: "Sign-in error message when request times out.")
    case .badResponse(let code) where code == 400 || code == 404:
      return handleResolutionFailureMessage
    case .badResponse(let code) where code == 429:
      return String(
        localized: "Too many attempts. Wait a moment and try again.",
        comment: "Sign-in error message when rate-limited.")
    case .badResponse(let code) where code >= 500:
      return String(
        localized: "Your server is having trouble right now. Try again in a moment.",
        comment: "Sign-in error message for 5xx server failure.")
    case .badResponse:
      return String(
        localized: "Your server couldn’t finish signing you in. Try again.",
        comment: "Sign-in error message for rejected server response.")
    case .invalidHandle:
      return handleResolutionFailureMessage
    case .invalidSession:
      return String(
        localized: "Your session has expired. Sign in again to continue.",
        comment: "Sign-in error message for expired session.")
    case .invalidCredentials:
      return String(
        localized: "Sign-in didn’t finish. Check your details and try again.",
        comment: "Sign-in error message for invalid credentials.")
    case .accountSwitchInProgress:
      return String(
        localized: "Another account is still switching. Try again in a moment.",
        comment: "Sign-in error message when account switch is in progress.")
    case .databaseDrainFailed:
      return String(
        localized: "Couldn’t safely close the database. Restart the app and try again.",
        comment: "Sign-in error message when database drain fails.")
    case .cancelled:
      return String(localized: "Sign-in was canceled.", comment: "Sign-in message when user cancels login.")
    case .unknown(let underlying):
      return userFacingMessage(forUnderlying: underlying)
    case .gatewaySignInFailed(let failure):
      return failure.userFacingMessage
    case .clientNotInitialized, .invalidCallbackURL, .invalidUserDID:
      return String(localized: "Sign-in didn’t finish. Try again.", comment: "Generic fallback sign-in error message.")
    }
  }

  private static var handleResolutionFailureMessage: String {
    String(
      localized: "We couldn’t find that handle. Check the spelling or sign in with your provider.",
      comment: "Sign-in error message when handle lookup fails or the handle's domain cannot be found."
    )
  }

  /// True for errors that indicate a handle or PDS domain lookup failed (DNS lookup failure
  /// or HTTP 400/404 from handle resolution), rather than the user's device being offline.
  private static func isHandleResolutionError(_ error: Error) -> Bool {
    if GatewaySignInFailure(error) != nil {
      return false
    }
    if let urlError = error as? URLError {
      return urlError.code == .cannotFindHost || urlError.code == .dnsLookupFailed
    }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain {
      return nsError.code == NSURLErrorCannotFindHost || nsError.code == NSURLErrorDNSLookupFailed
    }
    if let networkError = error as? Petrel.NetworkError {
      switch networkError {
      case .responseError(let statusCode), .serverError(let statusCode, _):
        return statusCode == 400 || statusCode == 404
      default:
        return false
      }
    }
    if let carrier = error as? HTTPStatusCarrying {
      return carrier.httpStatusCode == 400 || carrier.httpStatusCode == 404
    }
    return false
  }

  private static func userFacingMessage(forUnderlying error: Error) -> String {
    if let authError = error as? AuthError {
      return userFacingMessage(for: authError)
    }
    if isHandleResolutionError(error) {
      return handleResolutionFailureMessage
    }
    switch UserFacingError.kind(of: error) {
    case .offline:
      return String(
        localized: "Couldn’t reach the server. Check your connection and try again.",
        comment: "Sign-in error message when offline.")
    case .timedOut:
      return String(
        localized: "Signing in took too long. Try again.", comment: "Sign-in error message when request times out.")
    case .rateLimited:
      return String(
        localized: "Too many attempts. Wait a moment and try again.",
        comment: "Sign-in error message when rate-limited.")
    case .server:
      return String(
        localized: "Your server is having trouble right now. Try again in a moment.",
        comment: "Sign-in error message for 5xx server failure.")
    case .notFound:
      return handleResolutionFailureMessage
    case .signInRequired:
      return String(
        localized: "Your session has expired. Sign in again to continue.",
        comment: "Sign-in error message for expired session.")
    case .cancelled:
      return String(localized: "Sign-in was canceled.", comment: "Sign-in message when user cancels login.")
    case .notAllowed, .other:
      return String(localized: "Sign-in didn’t finish. Try again.", comment: "Generic fallback sign-in error message.")
    }
  }
}

// MARK: - Error Types

enum AuthError: Error, LocalizedError {
  case clientNotInitialized
  case invalidSession
  case invalidCallbackURL
  case invalidCredentials
  case networkError(Error)
  case badResponse(Int)
  case timeout
  case cancelled
  case unknown(Error)
  /// Received an empty or malformed DID from auth/session resolution.
  case invalidUserDID
  /// Account switch is already in progress - prevents re-entrancy
  case accountSwitchInProgress
  /// Database drain failed during account switch; do not proceed to avoid corruption.
  case databaseDrainFailed
  /// Received an empty, DID-formatted, or malformed handle.
  case invalidHandle
  /// Finishing a sign-in through the gateway failed at a step Petrel could name.
  case gatewaySignInFailed(GatewaySignInFailure)

  /// True for a callback that never matched a sign-in in progress here (a stray, a replay, or one
  /// that arrived too late). The handler rethrows it without cancelling the sign-in in flight.
  var leavesInFlightSignInAlone: Bool {
    switch self {
    case .invalidCallbackURL: return true
    case .gatewaySignInFailed(let failure): return failure.leavesInFlightSignInAlone
    default: return false
    }
  }

  var errorDescription: String? {
    switch self {
    case .clientNotInitialized:
      return String(localized: "Authentication client not initialized", comment: "Auth error description.")
    case .invalidSession:
      return String(localized: "Invalid session", comment: "Auth error description.")
    case .invalidCallbackURL:
      return String(localized: "Invalid OAuth callback URL", comment: "Auth error description.")
    case .invalidCredentials:
      return String(localized: "Invalid credentials", comment: "Auth error description.")
    case .networkError(let error):
      return UserFacingError.message(
        for: error,
        action: String(localized: "sign in", comment: "Action phrase for auth network error.")
      )
        ?? String(
          localized: "Couldn’t sign in. Check your connection and try again.",
          comment: "Fallback auth error description for network error.")
    case .badResponse(let code):
      return String(localized: "Bad response code: \(code)", comment: "Auth error description with HTTP status code.")
    case .timeout:
      return String(
        localized: "Authentication timed out. Please try again.",
        comment: "Auth error description when request times out.")
    case .cancelled:
      return String(localized: "Authentication was cancelled", comment: "Auth error description when user cancels.")
    case .unknown(let error):
      return UserFacingError.message(
        for: error,
        action: String(localized: "complete sign-in", comment: "Action phrase for unknown auth error.")
      )
        ?? String(
          localized: "Something went wrong while signing in. Try again.",
          comment: "Fallback auth error description for unknown error.")
    case .invalidUserDID:
      return String(localized: "Received an invalid account identifier", comment: "Auth error description.")
    case .accountSwitchInProgress:
      return String(
        localized: "Please wait for the current account switch to complete", comment: "Auth error description.")
    case .databaseDrainFailed:
      return String(
        localized: "Could not safely close the database. Please restart the app and try again.",
        comment: "Auth error description.")
    case .invalidHandle:
      return String(localized: "Received an invalid handle", comment: "Auth error description.")
    case .gatewaySignInFailed(let failure):
      return failure.userFacingMessage
    }
  }

  var failureReason: String? {
    switch self {
    case .clientNotInitialized:
      return String(
        localized: "The authentication system has not been properly set up.", comment: "Auth error failure reason.")
    case .invalidSession:
      return String(
        localized: "Your authentication session is no longer valid or has been corrupted.",
        comment: "Auth error failure reason.")
    case .invalidCredentials:
      return String(
        localized: "The provided username, password, or authentication token is incorrect.",
        comment: "Auth error failure reason.")
    case .networkError:
      return String(localized: "Unable to connect to the authentication server.", comment: "Auth error failure reason.")
    case .badResponse(let code) where code >= 500:
      return String(
        localized: "The authentication server is experiencing technical difficulties.",
        comment: "Auth error failure reason.")
    case .badResponse(let code) where code == 429:
      return String(
        localized: "Too many authentication attempts. Rate limit exceeded.", comment: "Auth error failure reason.")
    case .badResponse(let code) where code >= 400:
      return String(
        localized: "The authentication request was rejected by the server.", comment: "Auth error failure reason.")
    case .timeout:
      return String(
        localized: "The authentication process took too long to complete.", comment: "Auth error failure reason.")
    case .cancelled:
      return String(localized: "Authentication was cancelled by the user.", comment: "Auth error failure reason.")
    case .unknown:
      return String(
        localized: "An unexpected error occurred during authentication.", comment: "Auth error failure reason.")
    case .invalidUserDID:
      return String(
        localized: "The authentication response did not include a usable account identifier.",
        comment: "Auth error failure reason.")
    case .databaseDrainFailed:
      return String(
        localized: "The app couldn’t acquire exclusive access to the encrypted database to flush and close it safely.",
        comment: "Auth error failure reason."
      )
    case .invalidHandle:
      return String(
        localized: "The handle is empty, malformed, or formatted as a DID.", comment: "Auth error failure reason.")
    default:
      return nil
    }
  }

  var recoverySuggestion: String? {
    switch self {
    case .clientNotInitialized:
      return String(
        localized: "Please restart the app. If the problem persists, contact support.",
        comment: "Auth error recovery suggestion.")
    case .invalidSession:
      return String(
        localized: "Please log out and log back in to refresh your session.", comment: "Auth error recovery suggestion."
      )
    case .invalidCredentials:
      return String(
        localized: "Please check your username and password, then try again.",
        comment: "Auth error recovery suggestion.")
    case .networkError:
      return String(
        localized: "Check your internet connection and try again.", comment: "Auth error recovery suggestion.")
    case .badResponse(let code) where code >= 500:
      return String(
        localized: "Please wait a moment and try again. If the problem persists, contact support.",
        comment: "Auth error recovery suggestion.")
    case .badResponse(let code) where code == 429:
      return String(
        localized: "Please wait a few minutes before trying to authenticate again.",
        comment: "Auth error recovery suggestion.")
    case .badResponse(let code) where code >= 400:
      return String(
        localized: "Check your login credentials and try again.", comment: "Auth error recovery suggestion.")
    case .timeout:
      return String(
        localized: "Please try again with a stable internet connection.", comment: "Auth error recovery suggestion.")
    case .cancelled:
      return String(localized: "You can try logging in again when ready.", comment: "Auth error recovery suggestion.")
    case .unknown:
      return String(
        localized: "Please try again or contact support if the problem persists.",
        comment: "Auth error recovery suggestion.")
    case .invalidUserDID:
      return String(
        localized: "Sign in again to re-establish a valid account session.", comment: "Auth error recovery suggestion.")
    case .accountSwitchInProgress:
      return String(
        localized: "Wait a moment for the current account switch to finish, then try again.",
        comment: "Auth error recovery suggestion.")
    case .databaseDrainFailed:
      return String(
        localized: "Restart the app, then try switching accounts again.", comment: "Auth error recovery suggestion.")
    case .invalidHandle:
      return String(
        localized: "Please check the handle format and try again.", comment: "Auth error recovery suggestion.")
    default:
      return String(
        localized: "Please try again or contact support if the problem persists.",
        comment: "Auth error recovery suggestion.")
    }
  }
}

extension AuthError: Equatable {
  public static func == (lhs: AuthError, rhs: AuthError) -> Bool {
    switch (lhs, rhs) {
    case (.clientNotInitialized, .clientNotInitialized),
      (.invalidSession, .invalidSession),
      (.invalidCredentials, .invalidCredentials),
      (.invalidCallbackURL, .invalidCallbackURL),
      (.timeout, .timeout),
      (.cancelled, .cancelled),
      (.invalidUserDID, .invalidUserDID),
      (.accountSwitchInProgress, .accountSwitchInProgress),
      (.databaseDrainFailed, .databaseDrainFailed),
      (.invalidHandle, .invalidHandle):
      return true
    case (.badResponse(let l), .badResponse(let r)):
      return l == r
    case (.networkError(let l), .networkError(let r)):
      return (l as NSError) == (r as NSError)
    case (.unknown(let l), .unknown(let r)):
      return (l as NSError) == (r as NSError)
    case (.gatewaySignInFailed(let l), .gatewaySignInFailed(let r)):
      return l == r
    default:
      return false
    }
  }
}

// MARK: - AsyncStream Extension

extension AsyncStream {
  /// Create a stream with its continuation
  static func makeStream() -> (
    stream: AsyncStream<Element>, continuation: AsyncStream<Element>.Continuation
  ) {
    var continuation: AsyncStream<Element>.Continuation!
    let stream = AsyncStream<Element> { cont in
      continuation = cont
    }
    return (stream, continuation)
  }
}

// MARK: - LABiometryType Extension

extension LABiometryType {
  var description: String {
    switch self {
    case .none:
      return "None"
    case .touchID:
      return "Touch ID"
    case .faceID:
      return "Face ID"
    case .opticID:
      return "Optic ID"
    @unknown default:
      return "Unknown"
    }
  }

  var displayName: String {
    switch self {
    case .none:
      return String(
        localized: "No biometric authentication",
        comment: "Biometric authentication type display name when none is available.")
    case .touchID:
      return String(localized: "Touch ID", comment: "Apple Touch ID biometric authentication display name.")
    case .faceID:
      return String(localized: "Face ID", comment: "Apple Face ID biometric authentication display name.")
    case .opticID:
      return String(localized: "Optic ID", comment: "Apple Optic ID biometric authentication display name.")
    @unknown default:
      return String(localized: "Biometric authentication", comment: "Generic biometric authentication display name.")
    }
  }
}
