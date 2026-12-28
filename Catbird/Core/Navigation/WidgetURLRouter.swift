import CatbirdShared
import Foundation
import Petrel

/// Resolved routing decision for an incoming widget custom-scheme URL.
struct WidgetRouteResolution: Equatable, Sendable {
  let targetDID: String
  let command: SceneRouteCommand
  let opensComposer: Bool
  /// A compose tap that names an account we cannot confirm. The composer stays closed.
  var isRefusedCompose = false
}

/// Pure resolver for widget deep links (`compose`, `feed`, `profile`, `post`, `search`).
///
/// Cross-account switching is permitted only when the incoming URL carries an
/// unexpired `WidgetHandoffStore` token registered in the shared App Group for
/// the matching route host. Raw `?account=<did>` parameters and untrusted
/// `feed?url=` web links are ignored.
enum WidgetURLRouter {
  /// Hosts emitted by the Compose, Feed, and Trending widgets (and post links from widget timelines).
  static let supportedHosts: Set<String> = WidgetDeepLink.Host.allNames

  static func resolve(
    components: URLComponents,
    host: String,
    activeAccountDID: String,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    now: Date = Date()
  ) -> WidgetRouteResolution {
    let routeHost = WidgetDeepLink.Host(rawValue: host.lowercased())
    if routeHost == .search {
      return WidgetRouteResolution(
        targetDID: activeAccountDID,
        command: .showTab(1, resetPath: false),
        opensComposer: false
      )
    }

    let queryItems = components.queryItems ?? []
    let token = queryItems.first(where: { $0.name == WidgetDeepLink.QueryParam.token })?.value
    let authenticatedDID = token.flatMap {
      WidgetHandoffStore.resolveAccountDID(
        forToken: $0, expectedHost: host, defaults: defaults, now: now
      )
    }
    let targetDID = authenticatedDID ?? activeAccountDID

    switch routeHost {
    case .compose:
      return composeResolution(
        queryItems: queryItems, hasToken: token != nil, authenticatedDID: authenticatedDID,
        activeAccountDID: activeAccountDID)
    case .profile:
      let actor = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      let command: SceneRouteCommand =
        actor.isEmpty ? .showTab(0, resetPath: false) : .navigate(.profile(actor), tabIndex: 0)
      return WidgetRouteResolution(targetDID: targetDID, command: command, opensComposer: false)
    case .post:
      let command: SceneRouteCommand
      if let rawURI = queryItems.first(where: { $0.name == WidgetDeepLink.QueryParam.uri })?.value,
        let uri = try? ATProtocolURI(uriString: rawURI)
      {
        command = .navigate(.post(uri), tabIndex: 0)
      } else {
        command = .showTab(0, resetPath: false)
      }
      return WidgetRouteResolution(targetDID: targetDID, command: command, opensComposer: false)
    case .feed, .search, nil:
      return WidgetRouteResolution(
        targetDID: targetDID,
        command: resolveFeedCommand(queryItems: queryItems),
        opensComposer: false
      )
    }
  }

  private static func composeResolution(
    queryItems: [URLQueryItem], hasToken: Bool, authenticatedDID: String?, activeAccountDID: String
  ) -> WidgetRouteResolution {
    // Widgets from before handoff tokens named the account in `account=`.
    let legacyDID = queryItems.first(where: { $0.name == "account" })?.value
    let namesAnotherAccount =
      hasToken ? authenticatedDID == nil : legacyDID != nil && legacyDID != activeAccountDID
    return WidgetRouteResolution(
      targetDID: namesAnotherAccount ? activeAccountDID : authenticatedDID ?? activeAccountDID,
      command: .showTab(0, resetPath: false),
      opensComposer: !namesAnotherAccount,
      isRefusedCompose: namesAnotherAccount
    )
  }

  private static func resolveFeedCommand(queryItems: [URLQueryItem]) -> SceneRouteCommand {
    guard let rawFeed = queryItems.first(where: { $0.name == WidgetDeepLink.QueryParam.url })?.value,
      !rawFeed.isEmpty,
      let uri = try? ATProtocolURI(uriString: rawFeed)
    else {
      return .showTab(0, resetPath: false)
    }

    switch uri.collection {
    case WidgetDeepLink.FeedCollection.generator:
      return .navigate(.feed(uri), tabIndex: 0)
    case WidgetDeepLink.FeedCollection.list:
      return .navigate(.listFeed(uri), tabIndex: 0)
    default:
      return .showTab(0, resetPath: false)
    }
  }
}
