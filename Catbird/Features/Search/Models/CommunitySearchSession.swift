import Foundation
import Observation

/// Only an explicit Top search for plain text can be sent to the community catalog.
/// A post filter, page cursor or a change of presentation is not a new query.
struct CommunitySearchRequest: Equatable {
  let query: String
  let viewerDID: String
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
