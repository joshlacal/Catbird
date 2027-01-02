import Foundation
import Petrel
import SwiftUI

enum DiscoverySuggestions {
  enum Surface: Equatable, Sendable {
    case discover
    case explore(String)
    case seeMore(String?)

    init(category: String?, expanded: Bool = false) {
      let trimmed = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value = trimmed?.isEmpty == false ? trimmed : nil
      if expanded {
        self = .seeMore(value)
      } else if let value {
        self = .explore(value)
      } else {
        self = .discover
      }
    }

    var category: String? {
      switch self {
      case .discover: nil
      case .explore(let value): value
      case .seeMore(let value): value
      }
    }
  }

  static func unsupported(_ code: Int) -> Bool {
    code == 404 || code == 501
  }

  static func unsupported(_ error: any Error) -> Bool {
    switch error {
    case Petrel.NetworkError.responseError(let code), Petrel.NetworkError.serverError(let code, _):
      return unsupported(code)
    default: return false
    }
  }

  /// Fall back only for endpoints absent on an older server. A transport
  /// outage, stale session, or rate limit should not trigger extra requests.
  static func people(
    client: ATProtoClient, surface: Surface
  ) async throws -> [AppBskyActorDefs.ProfileView] {
    try await BlueskyTopicsHeader.perform(client: client) {
      do {
        let code: Int
        let actors: [AppBskyActorDefs.ProfileView]?
        switch surface {
        case .discover:
          let response = try await client.app.bsky.unspecced.getSuggestedUsersForDiscover(input: .init(limit: 25))
          code = response.responseCode
          actors = response.data?.actors
        case .explore(let category):
          let response = try await client.app.bsky.unspecced.getSuggestedUsersForExplore(
            input: .init(category: category, limit: 25)
          )
          code = response.responseCode
          actors = response.data?.actors
        case .seeMore(let category):
          let response = try await client.app.bsky.unspecced.getSuggestedUsersForSeeMore(
            input: .init(category: category, limit: 50)
          )
          code = response.responseCode
          actors = response.data?.actors
        }
        guard code == 200, let actors else { throw Petrel.NetworkError.responseError(statusCode: code) }
        return actors
      } catch {
        guard unsupported(error) else { throw error }
        try Task.checkCancellation()
        let (code, response) = try await client.app.bsky.unspecced.getSuggestedUsers(
          input: .init(category: surface.category, limit: 25)
        )
        guard code == 200, let response else { throw Petrel.NetworkError.responseError(statusCode: code) }
        return response.actors
      }
    }
  }

  /// The rows render names and bios directly, so omit any recommendation
  /// requiring a moderation interstitial. This is local to suggestions.
  static func allows(
    _ profile: some ModerationSubjectProfile,
    viewer: AppBskyActorDefs.ViewerState?, account: String, policy: ModerationPolicy
  ) -> Bool {
    profile.did.didString() != account && permitsDisplay(profile, viewer: viewer, account: account, policy: policy)
  }

  /// A post can belong to the reader even though a follow suggestion never can.
  static func permitsDisplay(
    _ profile: some ModerationSubjectProfile,
    viewer: AppBskyActorDefs.ViewerState?, account: String, policy: ModerationPolicy
  ) -> Bool {
    guard !account.isEmpty,
      policy.accountDID == nil || policy.accountDID == account,
      viewer?.blockedBy != true, viewer?.blocking == nil, viewer?.blockingByList == nil,
      viewer?.muted != true, viewer?.mutedByList == nil
    else { return false }
    let decision = policy.decide(profile: profile)
    return !decision.ui(.profileList).filter && !decision.ui(.profileView).blur
      && !decision.ui(.displayName).blur && !decision.ui(.avatar).blur
  }

  static func visiblePeople(
    _ actors: [AppBskyActorDefs.ProfileView], account: String, policy: ModerationPolicy
  ) -> [AppBskyActorDefs.ProfileView] {
    var seen: Set<DID> = []
    return actors.filter {
      allows($0, viewer: $0.viewer, account: account, policy: policy)
        && seen.insert($0.did).inserted
    }
  }

  /// Suggestions and V2 search both return full views. The shared row uses
  /// the backing list's count because the member sample is incomplete.
  static func summary(_ pack: AppBskyGraphDefs.StarterPackView) -> AppBskyGraphDefs.StarterPackViewBasic {
    .init(
      uri: pack.uri, cid: pack.cid, record: pack.record, creator: pack.creator,
      listItemCount: pack.list?.listItemCount, joinedWeekCount: pack.joinedWeekCount,
      joinedAllTimeCount: pack.joinedAllTimeCount, labels: pack.labels, indexedAt: pack.indexedAt
    )
  }

  static func visiblePacks(
    _ packs: [AppBskyGraphDefs.StarterPackView], account: String, policy: ModerationPolicy
  ) -> [AppBskyGraphDefs.StarterPackViewBasic] {
    var seen: Set<ATProtocolURI> = []
    return packs.compactMap { pack in
      // The profile decider does not handle labels on a pack or its list.
      // Only suggest unlabelled records and never surface an opted-out pack.
      guard let list = pack.list, list.viewer?.referenceListOptOut == nil,
        list.viewer?.blocked == nil, list.viewer?.muted != true,
        pack.labels?.isEmpty != false, list.labels?.isEmpty != false,
        allows(pack.creator, viewer: pack.creator.viewer, account: account, policy: policy),
        seen.insert(pack.uri).inserted
      else { return nil }
      return summary(pack)
    }
  }

  static func packs(client: ATProtoClient, interests: [String]?) async throws -> [AppBskyGraphDefs.StarterPackView] {
    if let interests {
      let (code, response) = try await BlueskyTopicsHeader.perform(interests: interests) {
        try await client.app.bsky.unspecced.getOnboardingSuggestedStarterPacks(input: .init(limit: 5))
      }
      guard code == 200, let response else { throw Petrel.NetworkError.responseError(statusCode: code) }
      return response.starterPacks
    }
    let (code, response) = try await BlueskyTopicsHeader.perform(client: client) {
      try await client.app.bsky.unspecced.getSuggestedStarterPacks(input: .init(limit: 5))
    }
    guard code == 200, let response else { throw Petrel.NetworkError.responseError(statusCode: code) }
    return response.starterPacks
  }
}

/// Optional recommendations. Failures leave the account picker and all
/// other discovery controls available, with no automatic follow writes.
struct SuggestedStarterPacksSection: View {
  var interests: [String]?
  var refreshID = 0
  var onOpen: ((ATProtocolURI) -> Void)?
  @Environment(AppState.self) private var appState
  @State private var packs: [AppBskyGraphDefs.StarterPackView] = []
  @State private var sourceAccount = ""
  @State private var selection: AppBskyGraphDefs.StarterPackViewBasic?
  @State private var path = CatbirdNavigationPath()

  private struct Request: Hashable {
    let account: String
    let interests: [String]?
    let refreshID: Int
  }

  var body: some View {
    let request = Request(account: appState.userDID, interests: interests, refreshID: refreshID)
    let visible = DiscoverySuggestions.visiblePacks(
      packs, account: request.account, policy: appState.moderationPolicy
    )
    VStack(alignment: .leading, spacing: 0) {
      if sourceAccount == request.account && !visible.isEmpty && !appState.isAccountSwitchSuspended {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text("Suggested Starter Packs")
            .appFont(AppTextRole.headline)
            .padding(.horizontal, Space.screenMargin)
          ForEach(visible.prefix(3), id: \.uri) { pack in
            Button {
              if let onOpen {
                onOpen(pack.uri)
              } else {
                path = CatbirdNavigationPath()
                selection = pack
              }
            } label: {
              StarterPackRowView(pack: pack)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
    .task(id: request) {
      if request.account != sourceAccount {
        packs = []
        selection = nil
      }
      guard !request.account.isEmpty, !appState.isAccountSwitchSuspended,
        let client = appState.atProtoClient,
        let result = try? await DiscoverySuggestions.packs(client: client, interests: request.interests),
        !Task.isCancelled, !appState.isAccountSwitchSuspended,
        appState.userDID == request.account, appState.atProtoClient === client
      else { return }
      sourceAccount = request.account
      packs = result
    }
    .sheet(
      isPresented: Binding(
        get: { selection != nil && sourceAccount == appState.userDID },
        set: { if !$0 { selection = nil } }
      )
    ) {
      if let selection {
        NavigationStack(path: $path) {
          StarterPackView(uri: selection.uri, path: $path)
            .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { self.selection = nil })
            .modifier(CatbirdRouteDestinationModifier(appState: appState, path: $path, selectedTab: .constant(0)))
        }
        .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      }
    }
  }
}
