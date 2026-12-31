import Foundation
import Petrel

/// Tracks multi-page starter pack member loading and whole-pack curation selection state.
struct StarterPackMemberCuration: Sendable {
  enum SelectionMode: Sendable, Equatable {
    /// All pack members are selected by default except those in the excluded DID set.
    case allExcept(Set<String>)
    /// Only explicitly included DIDs are selected (e.g. after Clear or when member data is unavailable).
    case explicit(Set<String>)
  }

  enum LoadStatus: Sendable, Equatable {
    case idle
    case loaded
    case unavailable(String)
  }

  static let unavailableMembersDefaultMessage = String(
    localized:
      "Couldn’t load the accounts in this starter pack. You can try again or continue without following accounts.",
    comment: "Message shown in starter pack landing when member list fails to load or is incomplete."
  )

  private(set) var loadedMembers: [AppBskyGraphDefs.ListItemView] = []
  private var loadedMemberDIDs: Set<String> = []
  private(set) var reportedTotalCount: Int?
  private(set) var nextCursor: String?
  private var seenCursors: Set<String> = []
  private(set) var loadStatus: LoadStatus = .idle
  private(set) var selectionMode: SelectionMode = .allExcept([])
  private(set) var pageLoadError: String?

  init() {}

  /// Whether another page of members is available to fetch from the list endpoint.
  var hasMorePages: Bool {
    if case .unavailable = loadStatus {
      return false
    }
    return nextCursor != nil
  }

  /// Total member count to display in the summary strip.
  /// Once all pages have loaded, uses the exact loaded member count so UI and confirmed counts always match.
  var totalMemberCount: Int {
    switch loadStatus {
    case .unavailable:
      return 0
    case .idle, .loaded:
      if hasMorePages, let reportedTotalCount {
        return max(loadedMembers.count, reportedTotalCount)
      }
      return loadedMembers.count
    }
  }

  /// Number of currently selected accounts across the entire pack.
  var selectedMemberCount: Int {
    switch loadStatus {
    case .unavailable:
      return 0
    case .idle, .loaded:
      switch selectionMode {
      case .allExcept(let excluded):
        return max(0, totalMemberCount - excluded.count)
      case .explicit(let included):
        return included.count
      }
    }
  }

  /// Estimated count of remaining unloaded accounts when additional pages exist.
  var remainingUnloadedCount: Int {
    guard hasMorePages else { return 0 }
    return max(0, totalMemberCount - loadedMembers.count)
  }

  /// Whether every account across the pack is currently selected (controls Clear vs Select All).
  var isAllSelected: Bool {
    guard case .loaded = loadStatus, totalMemberCount > 0 else { return false }
    switch selectionMode {
    case .allExcept(let excluded):
      return excluded.isEmpty
    case .explicit(let included):
      return !hasMorePages && !loadedMembers.isEmpty && included.count >= loadedMembers.count
    }
  }

  /// Whether remaining pages must be fetched before confirming so we can snapshot the exact confirmed DIDs.
  var needsRemainingPagesToConfirm: Bool {
    guard case .loaded = loadStatus, hasMorePages else { return false }
    if case .allExcept = selectionMode {
      return true
    }
    return false
  }

  /// Returns the exact confirmed member DIDs in deterministic order, or `nil` if remaining pages must be loaded first.
  var confirmedMemberDIDs: [String]? {
    guard !needsRemainingPagesToConfirm else { return nil }
    switch loadStatus {
    case .idle, .unavailable:
      return []
    case .loaded:
      switch selectionMode {
      case .explicit(let included):
        let orderedLoaded =
          loadedMembers
          .map { $0.subject.did.didString() }
          .filter { included.contains($0) }
        let orderedSet = Set(orderedLoaded)
        let extra = included.subtracting(orderedSet).sorted()
        return orderedLoaded + extra
      case .allExcept(let excluded):
        return
          loadedMembers
          .map { $0.subject.did.didString() }
          .filter { !excluded.contains($0) }
      }
    }
  }

  /// Whether a specific loaded member DID is currently selected.
  func isSelected(did: String) -> Bool {
    switch selectionMode {
    case .allExcept(let excluded):
      return !excluded.contains(did)
    case .explicit(let included):
      return included.contains(did)
    }
  }

  /// Applies the initial page of list items. Marks member data unavailable when the list reports
  /// members but returns an empty page with no continuation cursor.
  mutating func applyInitialPage(
    items: [AppBskyGraphDefs.ListItemView],
    nextCursor: String?,
    reportedTotalCount: Int?
  ) {
    let normalizedCursor = (nextCursor?.isEmpty == false) ? nextCursor : nil
    if items.isEmpty && (reportedTotalCount ?? 0) > 0 && normalizedCursor == nil {
      markMembersUnavailable(message: Self.unavailableMembersDefaultMessage)
      return
    }

    loadedMembers = []
    loadedMemberDIDs = []
    appendEligibleItems(items)
    self.reportedTotalCount = reportedTotalCount
    self.nextCursor = normalizedCursor
    self.seenCursors = []
    self.loadStatus = .loaded
    self.selectionMode = .allExcept([])
    self.pageLoadError = nil
  }

  /// Appends a subsequent page of list items while preserving the user's current whole-pack selection mode.
  mutating func appendPage(
    items: [AppBskyGraphDefs.ListItemView],
    requestedCursor: String,
    nextCursor: String?
  ) {
    seenCursors.insert(requestedCursor)
    appendEligibleItems(items)
    if let nextCursor, !nextCursor.isEmpty, !seenCursors.contains(nextCursor) {
      self.nextCursor = nextCursor
    } else {
      self.nextCursor = nil
    }
    self.pageLoadError = nil
  }

  /// Marks member data as unavailable and resets selection to an explicit empty set so finalization
  /// will not follow unconfirmed accounts.
  mutating func markMembersUnavailable(message: String) {
    loadedMembers = []
    loadedMemberDIDs = []
    reportedTotalCount = nil
    nextCursor = nil
    seenCursors = []
    loadStatus = .unavailable(message)
    selectionMode = .explicit([])
    pageLoadError = nil
  }

  /// Records a pagination failure while preserving already-loaded members and selection state.
  mutating func markPageLoadFailed(message: String) {
    pageLoadError = message
  }

  /// Deselects all accounts across the entire pack, including unloaded pages.
  mutating func clearAllMembers() {
    selectionMode = .explicit([])
  }

  /// Selects all accounts across the entire pack, including unloaded pages.
  mutating func selectAllMembers() {
    guard case .loaded = loadStatus else { return }
    selectionMode = .allExcept([])
  }

  /// Toggles between selecting all accounts across the pack and clearing all accounts.
  mutating func toggleAllMembers() {
    if isAllSelected {
      clearAllMembers()
    } else {
      selectAllMembers()
    }
  }

  /// Toggles selection for a single member DID.
  mutating func toggleMember(did: String) {
    switch selectionMode {
    case .allExcept(var excluded):
      if excluded.contains(did) {
        excluded.remove(did)
      } else {
        excluded.insert(did)
      }
      if !hasMorePages && excluded.count >= loadedMembers.count {
        selectionMode = .explicit([])
      } else {
        selectionMode = .allExcept(excluded)
      }
    case .explicit(var included):
      if included.contains(did) {
        included.remove(did)
      } else {
        included.insert(did)
      }
      selectionMode = .explicit(included)
    }
  }

  private mutating func appendEligibleItems(_ items: [AppBskyGraphDefs.ListItemView]) {
    for item in items where item.subjectOptedOut != true {
      let did = item.subject.did.didString()
      if loadedMemberDIDs.insert(did).inserted {
        loadedMembers.append(item)
      }
    }
  }
}
