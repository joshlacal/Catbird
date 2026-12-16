import AuthenticationServices
import Foundation
import OSLog
import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#endif

/// Drives the Circle AppView's own OAuth authorization.
///
/// The AppView is a standalone confidential client and owns its entire OAuth
/// dance server-side. This coordinator only opens the AppView-hosted
/// `/oauth/start?did=…` page and waits for the completion deep link. It runs no
/// PKCE and no PAR, performs no token exchange, and never stores an AppView
/// token: the grant lives in the AppView's own session store, keyed by DID.
///
/// Shared rather than owned by `AppState` because the completion deep link is
/// delivered to `CatbirdApp`'s `.onOpenURL`, which needs a stable instance, and
/// because `AppState` is not `@MainActor`-isolated.
@MainActor
@Observable
final class CircleAppViewAuthCoordinator {
  static let shared = CircleAppViewAuthCoordinator(userDefaults: .standard)

  private static let confirmedGrantDIDsKey = "blue.catbird.circles.appViewConfirmedGrantDIDs"

  enum State: Equatable {
    case idle
    case authorizing
    case authorized
    case failed(String)
  }

  private(set) var state: State = .idle
  private(set) var authorizingDID: String?
  private(set) var authorizedDID: String?
  private var generation: Int = 0
  private var grantConfirmed: Bool = false
  private var authorizedAt: Date?
  private var confirmedDIDs: Set<String>

  /// What a refusal from the AppView means for the consent screen.
  enum RefusalOutcome: Equatable {
    /// The AppView holds no usable grant for the account; presenting consent can fix it.
    case consentNeeded
    /// Consent was just given and the AppView still refuses. Asking again would show the
    /// same sign-in for the same answer, so the refusal is reported instead.
    case consentDidNotHelp
  }

  /// How long a consent that the AppView has never honored is trusted before a refusal
  /// may present the consent screen again.
  static let consentRetryInterval: TimeInterval = 5 * 60

  /// Requests closer together than this share one consent screen. An attempt older than this
  /// that has not finished lost its browser (dismissed while another sheet was closing, or
  /// never shown), so a new request supersedes it instead of waiting on it forever.
  static let duplicateRequestWindow: TimeInterval = 3

  private var authorizationStartedAt: Date?

  private let baseURL: URL
  private let callbackScheme: String
  private let now: () -> Date
  private let userDefaults: UserDefaults?
  // Written once on the main actor at init, read once in a nonisolated deinit.
  nonisolated(unsafe) private var invalidationObserver: NSObjectProtocol?

  init(
    baseURL: URL = CircleConfiguration.appViewBaseURL,
    callbackScheme: String = "blue.catbird",
    now: @escaping () -> Date = Date.init,
    userDefaults: UserDefaults? = nil
  ) {
    self.baseURL = baseURL
    self.callbackScheme = callbackScheme
    self.now = now
    self.userDefaults = userDefaults
    let stored = userDefaults?.stringArray(forKey: Self.confirmedGrantDIDsKey) ?? []
    self.confirmedDIDs = Set(stored.filter { !$0.isEmpty })

    // A switch must clear in-flight work without forgetting a confirmed
    // grant for the departing account. Sign-out and removal forget both.
    invalidationObserver = NotificationCenter.default.addObserver(
      forName: .circleAccountInvalidated,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      MainActor.assumeIsolated {
        guard let self else { return }
        let targetAccountDID =
          (notification.userInfo?["accountDID"] as? String)
          ?? (notification.userInfo?["did"] as? String)
          ?? ""
        let isSwitch = notification.userInfo?["accountSwitch"] as? Bool == true
        self.invalidate(for: targetAccountDID, keepingConfirmation: isSwitch)
      }
    }
  }

  deinit {
    if let invalidationObserver {
      NotificationCenter.default.removeObserver(invalidationObserver)
    }
  }

  /// Drops local belief in an AppView grant for the given DID (or active DID if nil).
  func invalidate(for did: String? = nil) {
    invalidate(for: did, keepingConfirmation: false)
  }

  private func invalidate(for did: String?, keepingConfirmation: Bool) {
    guard let target = did ?? authorizedDID ?? authorizingDID, !target.isEmpty else { return }
    if !keepingConfirmation { removeConfirmedDID(target) }
    if target == authorizedDID || target == authorizingDID {
      generation += 1
      authorizingDID = nil
      authorizedDID = nil
      grantConfirmed = false
      authorizedAt = nil
      state = .idle
    }
  }

  /// Records that the AppView accepted a call made under `did`'s grant.
  func confirmGrant(for did: String) {
    guard !did.isEmpty else { return }
    if state == .authorized, authorizedDID == did {
      grantConfirmed = true
      recordConfirmedDID(did)
    } else if state == .idle {
      recordConfirmedDID(did)
    }
  }

  /// Records that the AppView refused a call for want of a grant for `did`, and says
  /// whether presenting consent again can help.
  @discardableResult
  func reportRefusal(for did: String) -> RefusalOutcome {
    guard !did.isEmpty else {
      invalidate(for: did)
      return .consentNeeded
    }
    if state == .authorized,
      authorizedDID == did,
      !grantConfirmed,
      let authorizedAt,
      now().timeIntervalSince(authorizedAt) < Self.consentRetryInterval
    {
      return .consentDidNotHelp
    }
    invalidate(for: did)
    return .consentNeeded
  }

  /// True when a Circle read failed for want of an AppView grant for the given DID.
  func needsAuthorization(for did: String) -> Bool {
    guard !did.isEmpty else { return true }
    if state == .authorized, authorizedDID == did {
      return false
    }
    if state == .authorizing, authorizingDID == did, isFreshAttempt {
      return false
    }
    if confirmedDIDs.contains(did) {
      return false
    }
    return true
  }

  /// True when a Circle read failed for want of an AppView grant.
  var needsAuthorization: Bool {
    switch state {
    case .idle, .failed: return true
    case .authorizing, .authorized: return false
    }
  }

  /// Requires completed consent, not merely an authorization attempt.
  func ensureAuthorization(did: DID, using session: WebAuthenticationSession) async throws {
    let targetDID = did.didString()
    if (state == .authorized && authorizedDID == targetDID)
      || (authorizingDID != targetDID && confirmedDIDs.contains(targetDID))
    {
      return
    }
    if needsAuthorization(for: targetDID) {
      await authorize(did: did, using: session)
    }
    switch state {
    case .authorized where authorizedDID == targetDID:
      return
    case .idle:
      throw CancellationError()
    case .failed(let message):
      throw CircleError.networkError(message)
    default:
      throw CircleError.authRequired
    }
  }

  private func recordConfirmedDID(_ did: String) {
    guard confirmedDIDs.insert(did).inserted else { return }
    persistConfirmedDIDs()
  }

  private func removeConfirmedDID(_ did: String) {
    guard confirmedDIDs.remove(did) != nil else { return }
    persistConfirmedDIDs()
  }

  private func persistConfirmedDIDs() {
    guard let userDefaults else { return }
    if confirmedDIDs.isEmpty {
      userDefaults.removeObject(forKey: Self.confirmedGrantDIDsKey)
    } else {
      userDefaults.set(confirmedDIDs.sorted(), forKey: Self.confirmedGrantDIDsKey)
    }
  }

  /// Presents the AppView-hosted authorization page, resolving when the AppView
  /// redirects to `blue.catbird://oauth/circle-appview`.
  ///
  /// Uses the gateway's `webAuthenticationSession` seam, waiting for its
  /// browser dismissal to finish before presenting the second consent screen.
  func authorize(did: DID, using session: WebAuthenticationSession) async {
    if state == .authorizing {
      guard !isFreshAttempt else { return }
      Self.logger.info("Superseding an unfinished Circle authorization")
    }
    let targetDID = did.didString()
    generation += 1
    let localGeneration = generation
    authorizationStartedAt = now()
    authorizingDID = targetDID
    authorizedDID = nil
    grantConfirmed = false
    authorizedAt = nil
    state = .authorizing

    var components = URLComponents(
      url: baseURL.appendingPathComponent("oauth/start"),
      resolvingAgainstBaseURL: false
    )
    components?.queryItems = [URLQueryItem(name: "did", value: targetDID)]
    guard let startURL = components?.url else {
      guard localGeneration == self.generation, authorizingDID == targetDID else { return }
      removeConfirmedDID(targetDID)
      state = .failed(
        String(
          localized: "Could not build the Circle authorization URL.",
          comment: "Error when constructing the OAuth start URL for Circles fails."))
      authorizingDID = nil
      return
    }

    do {
      #if os(iOS)
        // The preceding gateway session returns its callback before UIKit has
        // finished dismissing its browser. Starting here too early loads an
        // invisible second browser and never completes authorization.
        for scene in UIApplication.shared.connectedScenes {
          guard let scene = scene as? UIWindowScene,
            scene.activationState != .background
          else { continue }
          for window in scene.windows where !window.isHidden {
            if let root = window.rootViewController {
              await Self.waitForPresentationTransition(in: root)
            }
          }
        }
      #endif
      guard localGeneration == self.generation, authorizingDID == targetDID else { return }
      try Task.checkCancellation()
      let callback = try await session.authenticate(
        using: startURL,
        callbackURLScheme: callbackScheme,
        preferredBrowserSession: .ephemeral
      )
      guard localGeneration == self.generation, authorizingDID == targetDID else {
        return
      }
      complete(callback: callback, expectedDID: targetDID)
    } catch
      where error is CancellationError
      || (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
    {
      // User dismissed the sheet. Not a failure; leave it retryable.
      guard localGeneration == self.generation, authorizingDID == targetDID else { return }
      state = .idle
      authorizingDID = nil
    } catch {
      guard localGeneration == self.generation, authorizingDID == targetDID else { return }
      removeConfirmedDID(targetDID)
      Self.logger
        .error("Circle AppView authorization failed: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(
          localized: "authorize Circles", comment: "Action phrase when Circle AppView OAuth authorization fails")
      ) {
        state = .failed(message)
      } else {
        state = .idle
      }
      authorizingDID = nil
    }
  }

  /// True while the current attempt started within `duplicateRequestWindow`.
  private var isFreshAttempt: Bool {
    guard state == .authorizing, let authorizationStartedAt else { return false }
    return now().timeIntervalSince(authorizationStartedAt) < Self.duplicateRequestWindow
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "CircleAuth")

  #if os(iOS)
    /// Waits for UIKit's actual dismissal completion, not an arbitrary delay.
    static func waitForPresentationTransition(in root: UIViewController) async {
      var presenter = root
      while let presented = presenter.presentedViewController {
        presenter = presented
      }
      guard presenter.isBeingDismissed,
        let transition = presenter.transitionCoordinator
      else { return }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        transition.animate(alongsideTransition: nil) { _ in
          continuation.resume()
        }
      }
    }
  #endif

  #if DEBUG
    func beginAuthorizationForTesting(did: String) {
      generation += 1
      authorizationStartedAt = now()
      authorizingDID = did
      authorizedDID = nil
      grantConfirmed = false
      authorizedAt = nil
      state = .authorizing
    }
  #endif

  /// Completes authorization from the deep link.
  ///
  /// Reached from the presented session's return value and from
  /// `CatbirdApp`'s `.onOpenURL` when the redirect lands outside that session.
  /// Returns `false` for a URL this coordinator does not own or when no
  /// matching authorization flow is active so the caller can ignore it without
  /// mutating coordinator state.
  @discardableResult
  func complete(callback url: URL, expectedDID: String? = nil) -> Bool {
    guard url.scheme == callbackScheme,
      url.host == "oauth",
      url.lastPathComponent == "circle-appview"
    else { return false }

    guard state == .authorizing,
      let activeDID = authorizingDID,
      !activeDID.isEmpty
    else { return false }

    if let expectedDID, expectedDID != activeDID {
      return false
    }

    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if let callbackDID = query.first(where: { $0.name == "did" })?.value,
      callbackDID != activeDID
    {
      return false
    }

    if let failure = query.first(where: { $0.name == "error" })?.value {
      removeConfirmedDID(activeDID)
      state = .failed(failure)
      authorizedDID = nil
      authorizingDID = nil
      grantConfirmed = false
      authorizedAt = nil
    } else {
      // Fresh consent starts unconfirmed until the AppView accepts a call under it.
      removeConfirmedDID(activeDID)
      state = .authorized
      authorizedDID = activeDID
      authorizingDID = nil
      grantConfirmed = false
      authorizedAt = now()
    }
    return true
  }
}
