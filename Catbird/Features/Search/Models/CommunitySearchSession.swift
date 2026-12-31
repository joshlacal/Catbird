import Foundation
import Observation

/// Only an explicit Top search for plain text can be sent to the community catalog.
/// A post filter, page cursor or a change of presentation is not a new query.
struct CommunitySearchRequest: Equatable {
  let query: String
  let viewerDID: String
  // periphery:ignore - read only through the synthesized Equatable conformance.
  let clientID: ObjectIdentifier?

  @MainActor
  init?(
    query: String, scope: ContentType, committed: Bool, viewerDID: String,
    clientID: ObjectIdentifier?, allowed: Bool
  ) {
    guard allowed, committed, scope == .top, !viewerDID.isEmpty,
      !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      CommunityDirectoryModel.isCatalogQuery(query)
    else { return nil }
    self.query = query
    self.viewerDID = viewerDID
    self.clientID = clientID
  }

  @MainActor
  init?(search: RefinedSearchViewModel, appState: AppState) {
    self.init(
      query: search.searchQuery, scope: search.selectedContentType,
      committed: search.isCommittedSearch && search.searchState == .results,
      viewerDID: appState.userDID, clientID: appState.atProtoClient.map(ObjectIdentifier.init),
      allowed: appState.communityAccessCheck(for: appState.userDID)()
    )
  }
}

/// The first post moves UIKit from a hosted list to a collection view. Both presentations
/// share one request and its results, including when a post request fails or has no rows.
@MainActor
@Observable
final class CommunitySearchSession {
  static let limit = 3
  private var request: CommunitySearchRequest?
  private var directory: CommunityDirectoryModel?
  @ObservationIgnored private var lookup: Task<Void, Never>?

  private struct MatchFocus {
    let destination: NavigationDestination
    let origin: CatbirdNavigationPath
  }

  @ObservationIgnored private var focused: MatchFocus?
  @ObservationIgnored private var returningTo: MatchFocus?
  private(set) var suggestionsCoverResults = false

  isolated deinit {
    lookup?.cancel()
  }

  func results(for request: CommunitySearchRequest) -> CommunityDirectoryModel? {
    self.request == request ? directory : nil
  }

  func discardUnlessCurrent(_ current: CommunitySearchRequest?) {
    guard request != current else { return }
    lookup?.cancel()
    lookup = nil
    directory?.cancel()
    directory = nil
    request = nil
    focused = nil
    returningTo = nil
  }

  func recordFocus(
    _ destination: NavigationDestination?, for current: CommunitySearchRequest, path: CatbirdNavigationPath
  ) {
    guard request == current, !suggestionsCoverResults else { return }
    focused = destination.map { MatchFocus(destination: $0, origin: path) }
  }

  /// Capture the focused control before UIKit removes or obscures its host.
  /// Losing focus during teardown must leave an earlier navigation target intact.
  func preserveFocus() {
    if returningTo == nil { returningTo = focused }
    focused = nil
  }

  func setSuggestionsCoverResults(_ covered: Bool) {
    guard suggestionsCoverResults != covered else { return }
    if covered { preserveFocus() }
    suggestionsCoverResults = covered
  }

  func takeFocus(
    for current: CommunitySearchRequest, path: CatbirdNavigationPath, visible: [CommunityIdentity]
  ) -> NavigationDestination? {
    guard request == current, !suggestionsCoverResults, let returningTo else { return nil }
    guard path == returningTo.origin else {
      let pushed = returningTo.origin.routes + [.destination(returningTo.destination)]
      if !path.routes.starts(with: pushed) { self.returningTo = nil }
      return nil
    }
    self.returningTo = nil
    switch returningTo.destination {
    case .communities(let query) where query == current.query:
      return returningTo.destination
    case .community(let id) where id.isValid && id.viewerDID == current.viewerDID && visible.contains(id):
      return returningTo.destination
    default:
      return nil
    }
  }

  func load(
    _ current: CommunitySearchRequest,
    service: @autoclosure () -> any CatbirdIntelligenceServicing,
    isActive: @escaping @MainActor () -> Bool,
    retry: Bool = false
  ) {
    guard isActive() else {
      discardUnlessCurrent(nil)
      return
    }
    discardUnlessCurrent(retry ? nil : current)
    guard request == nil else { return }
    let model = CommunityDirectoryModel(
      viewerDID: current.viewerDID, service: service(), pageSize: Self.limit, isActive: isActive
    )
    request = current
    directory = model
    lookup = Task {
      guard !Task.isCancelled, isActive() else { return }
      await model.load(query: current.query)
    }
  }
}
