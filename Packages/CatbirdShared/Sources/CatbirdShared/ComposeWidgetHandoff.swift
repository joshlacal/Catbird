import Foundation

/// What the Quick Compose widget shows and the link it opens.
///
/// A widget that stands for an account must never link to a bare `compose` URL, which
/// composes as whichever account is active.
public struct ComposeWidgetHandoff: Equatable, Sendable {
  public let accountDID: String?
  public let displayName: String?
  public let handle: String?
  public let isSignedIn: Bool
  public let url: URL?

  /// Sent in place of a token that could not be issued; the app refuses it.
  public static let unavailableToken = "unavailable"

  public static func resolve(
    configuredAccountID: String?,
    accounts: [WidgetAccount],
    activeAccountDID: String?,
    isAppLockEnabled: Bool,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    now: Date = Date()
  ) -> ComposeWidgetHandoff {
    let slotKey = "\(WidgetDeepLink.Host.compose.rawValue):\(configuredAccountID ?? "active")"
    func link(to did: String) -> URL? {
      WidgetDeepLink.compose(
        token: WidgetHandoffStore.registerToken(
          forAccountDID: did,
          host: WidgetDeepLink.Host.compose.rawValue,
          slotKey: slotKey,
          defaults: defaults,
          now: now
        )
          ?? unavailableToken
      ).url
    }

    // Under App Lock the widget names nobody, but a configured account still applies.
    if isAppLockEnabled {
      return ComposeWidgetHandoff(
        accountDID: configuredAccountID,
        displayName: nil,
        handle: nil,
        isSignedIn: true,
        url: configuredAccountID.map(link(to:)) ?? WidgetDeepLink.compose().url
      )
    }

    let account =
      accounts.first { $0.did == configuredAccountID }
      ?? accounts.first { $0.did == activeAccountDID }
    guard let account else {
      return ComposeWidgetHandoff(
        accountDID: nil, displayName: nil, handle: nil, isSignedIn: false,
        url: WidgetDeepLink.compose().url)
    }
    return ComposeWidgetHandoff(
      accountDID: account.did,
      displayName: account.displayName,
      handle: account.handle,
      isSignedIn: true,
      url: link(to: account.did)
    )
  }
}
