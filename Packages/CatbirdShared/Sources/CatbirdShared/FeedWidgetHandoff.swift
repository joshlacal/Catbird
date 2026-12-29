import Foundation

/// Resolved handoff metadata and deep-link URL for the Catbird Feed widget.
///
/// Computed inside `FeedWidgetProvider` during snapshot and timeline generation so
/// `SwiftUI` `View.body` never performs `UserDefaults` writes or token registration.
public struct FeedWidgetHandoff: Equatable, Sendable {
  /// Feed selection mode mirrored from the widget configuration intent.
  public enum FeedKind: String, Equatable, Sendable {
    case timeline
    case pinnedFeed
    case savedFeed
  }

  /// Feed widget configuration inputs needed to resolve a handoff URL.
  public struct Configuration: Equatable, Sendable {
    public let feedKind: FeedKind
    public let selectedFeedURI: String?
    public let configuredAccountID: String?

    public init(
      feedKind: FeedKind,
      selectedFeedURI: String? = nil,
      configuredAccountID: String? = nil
    ) {
      self.feedKind = feedKind
      self.selectedFeedURI = selectedFeedURI
      self.configuredAccountID = configuredAccountID
    }
  }

  public let accountDID: String?
  public let feedURI: String?
  public let url: URL?

  public init(accountDID: String?, feedURI: String?, url: URL?) {
    self.accountDID = accountDID
    self.feedURI = feedURI
    self.url = url
  }

  /// Resolves the feed widget's deep-link URL and registers a host-scoped handoff token
  /// when a specific signed-in account is configured and App Lock is not enabled.
  public static func resolve(
    configuration: Configuration,
    accounts: [WidgetAccount],
    activeAccountDID: String?,
    isAppLockEnabled: Bool,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    now: Date = Date()
  ) -> FeedWidgetHandoff {
    if isAppLockEnabled {
      return FeedWidgetHandoff(
        accountDID: nil,
        feedURI: nil,
        url: AppLockFeedWidgetPrivacy.resolvedWidgetURL(unlockedURL: nil, isLocked: true)
      )
    }

    let trimmedConfiguredAccountID = configuration.configuredAccountID?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let configuredID = (trimmedConfiguredAccountID?.isEmpty == false) ? trimmedConfiguredAccountID : nil
    let resolvedFeedURI = validatedFeedURI(for: configuration)

    if let configuredID {
      guard accounts.contains(where: { $0.did == configuredID }) else {
        return FeedWidgetHandoff(accountDID: nil, feedURI: nil, url: WidgetDeepLink.feed().url)
      }

      let slotKey = "\(WidgetDeepLink.Host.feed.rawValue):\(configuredID)"
      let token = WidgetHandoffStore.registerToken(
        forAccountDID: configuredID,
        host: WidgetDeepLink.Host.feed.rawValue,
        slotKey: slotKey,
        defaults: defaults,
        now: now
      )
      return FeedWidgetHandoff(
        accountDID: configuredID,
        feedURI: resolvedFeedURI,
        url: WidgetDeepLink.feed(feedURI: resolvedFeedURI, token: token).url
      )
    }

    let trimmedActiveDID = activeAccountDID?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedActiveDID = (trimmedActiveDID?.isEmpty == false) ? trimmedActiveDID : nil

    return FeedWidgetHandoff(
      accountDID: resolvedActiveDID,
      feedURI: resolvedFeedURI,
      url: WidgetDeepLink.feed(feedURI: resolvedFeedURI, token: nil).url
    )
  }

  private static func validatedFeedURI(for configuration: Configuration) -> String? {
    switch configuration.feedKind {
    case .timeline:
      return nil
    case .pinnedFeed, .savedFeed:
      guard let candidate = configuration.selectedFeedURI,
        WidgetDeepLink.isSupportedFeedURI(candidate)
      else {
        return nil
      }
      return candidate
    }
  }
}
