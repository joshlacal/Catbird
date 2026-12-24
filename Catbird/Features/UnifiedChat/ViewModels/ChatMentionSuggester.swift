import Foundation
import Observation

/// Manages `@handle` type-ahead mention suggestions for both encrypted MLS chats
/// (strictly local, zero network calls) and Bluesky DMs (local members first, then
/// debounced remote `searchActorsTypeahead` deduplicated by DID).
@MainActor
@Observable
final class ChatMentionSuggester {
  // MARK: - Observable State

  private(set) var activeQuery: ChatMentionQuery?
  private(set) var suggestions: [ChatMentionCandidate] = []
  private(set) var selectedIndex: Int = 0
  private(set) var isLoadingRemote: Bool = false

  var isPresented: Bool {
    activeQuery != nil && !suggestions.isEmpty
  }

  /// True when a Bluesky DM suggestion list mixes conversation members with remote search results.
  var showsInChatBadge: Bool {
    guard source.allowsRemoteSearch else { return false }
    var hasLocal = false
    var hasRemote = false
    for candidate in suggestions {
      if candidate.isLocalMember {
        hasLocal = true
      } else {
        hasRemote = true
      }
      if hasLocal && hasRemote {
        return true
      }
    }
    return false
  }

  // MARK: - Configuration

  @ObservationIgnored private var source: ChatMentionSource
  @ObservationIgnored private let debounceDuration: Duration
  @ObservationIgnored private var remoteSearchTask: Task<Void, Never>?
  @ObservationIgnored private var searchGeneration: UInt64 = 0
  @ObservationIgnored private var dismissedRange: NSRange?
  @ObservationIgnored private var dismissedQueryText: String?
  @ObservationIgnored private var lastEvaluatedText: String = ""
  @ObservationIgnored private var lastEvaluatedUTF16Range: NSRange = NSRange(location: 0, length: 0)

  /// Optional UIKit observer callback fired whenever visibility, rows, or selection changes.
  @ObservationIgnored var onStateChange: (() -> Void)?

  init(
    source: ChatMentionSource,
    debounceDuration: Duration = .milliseconds(200)
  ) {
    self.source = source
    self.debounceDuration = debounceDuration
  }

  isolated deinit {
    self.remoteSearchTask?.cancel()
  }

  // MARK: - Source Updates

  /// Replaces the backing mention source (for example when toggling a new direct chat
  /// between Encrypted and Bluesky DM). Switching to encrypted mode immediately cancels
  /// any in-flight remote search task.
  func updateSource(_ newSource: ChatMentionSource) {
    let wasRemoteCapable = source.allowsRemoteSearch
    source = newSource
    if !newSource.allowsRemoteSearch {
      cancelRemoteSearch()
      if activeQuery != nil {
        evaluate(query: activeQuery)
      }
    } else if activeQuery != nil, !wasRemoteCapable {
      evaluate(query: activeQuery)
    }
  }

  // MARK: - Text & Cursor Updates

  func update(text: String, selectedUTF16Range: NSRange) {
    lastEvaluatedText = text
    lastEvaluatedUTF16Range = selectedUTF16Range
    let query = ChatMentionDetector.activeMention(in: text, selectedUTF16Range: selectedUTF16Range)
    applyDetectedQuery(query)
  }

  func update(text: String, cursorIndex: String.Index) {
    lastEvaluatedText = text
    let utf16Offset = text.utf16.distance(
      from: text.utf16.startIndex,
      to: cursorIndex.samePosition(in: text.utf16) ?? text.utf16.endIndex
    )
    lastEvaluatedUTF16Range = NSRange(location: utf16Offset, length: 0)
    let query = ChatMentionDetector.activeMention(in: text, cursorIndex: cursorIndex)
    applyDetectedQuery(query)
  }

  /// Re-evaluates the active query against the latest local roster (useful if member profiles finish loading).
  func refreshIfActive() {
    guard activeQuery != nil else { return }
    let query = ChatMentionDetector.activeMention(
      in: lastEvaluatedText,
      selectedUTF16Range: lastEvaluatedUTF16Range
    )
    applyDetectedQuery(query)
  }

  // MARK: - Keyboard Navigation & Selection

  func moveSelectionUp() {
    guard isPresented, !suggestions.isEmpty else { return }
    selectedIndex = (selectedIndex - 1 + suggestions.count) % suggestions.count
    onStateChange?()
  }

  func moveSelectionDown() {
    guard isPresented, !suggestions.isEmpty else { return }
    selectedIndex = (selectedIndex + 1) % suggestions.count
    onStateChange?()
  }

  func acceptSelected(in text: String) -> ChatMentionDetector.SelectionResult? {
    guard isPresented, suggestions.indices.contains(selectedIndex) else { return nil }
    return selectCandidate(suggestions[selectedIndex], in: text)
  }

  func selectCandidate(
    _ candidate: ChatMentionCandidate,
    in text: String
  ) -> ChatMentionDetector.SelectionResult? {
    guard let activeQuery else { return nil }
    if case .bluesky(_, _, _, let onDidSelectCandidate) = source {
      onDidSelectCandidate?(candidate)
    }
    let result = ChatMentionDetector.applySelection(
      handle: candidate.handle,
      to: text,
      query: activeQuery
    )
    dismiss(rememberCurrentQuery: false)
    return result
  }

  func dismiss(rememberCurrentQuery: Bool = false) {
    cancelRemoteSearch()
    if rememberCurrentQuery, let activeQuery {
      dismissedRange = activeQuery.utf16Range
      dismissedQueryText = activeQuery.query
    } else {
      dismissedRange = nil
      dismissedQueryText = nil
    }
    let changed = activeQuery != nil || !suggestions.isEmpty || selectedIndex != 0 || isLoadingRemote
    activeQuery = nil
    suggestions = []
    selectedIndex = 0
    isLoadingRemote = false
    if changed {
      onStateChange?()
    }
  }

  // MARK: - Private Evaluation

  private func applyDetectedQuery(_ query: ChatMentionQuery?) {
    guard let query else {
      dismiss(rememberCurrentQuery: false)
      return
    }

    if let dismissedRange,
      let dismissedQueryText,
      dismissedRange == query.utf16Range,
      dismissedQueryText == query.query
    {
      return
    }

    dismissedRange = nil
    dismissedQueryText = nil
    activeQuery = query
    evaluate(query: query)
  }

  private func evaluate(query: ChatMentionQuery?) {
    guard let query else {
      dismiss(rememberCurrentQuery: false)
      return
    }

    switch source {
    case .encryptedLocalOnly(let currentUserDID, let membersProvider):
      cancelRemoteSearch()
      let localResults = ChatMentionDetector.filterAndRankLocal(
        membersProvider(),
        query: query.query,
        excludingDID: currentUserDID
      )
      applySuggestions(localResults)

    case .bluesky(let currentUserDID, let localMembersProvider, let remoteSearch, _):
      let localResults = ChatMentionDetector.filterAndRankLocal(
        localMembersProvider(),
        query: query.query,
        excludingDID: currentUserDID
      )
      cancelRemoteSearch()

      // On bare `@` (empty query), show local conversation members immediately with zero network calls.
      guard !query.query.isEmpty else {
        applySuggestions(localResults)
        return
      }

      applySuggestions(localResults)
      scheduleRemoteSearch(queryText: query.query, remoteSearch: remoteSearch)
    }
  }

  private func scheduleRemoteSearch(
    queryText: String,
    remoteSearch: @escaping @MainActor @Sendable (_ query: String) async -> [ChatMentionCandidate]
  ) {
    isLoadingRemote = true
    searchGeneration &+= 1
    let generation = searchGeneration
    let debounce = debounceDuration

    remoteSearchTask = Task { @MainActor [weak self] in
      if debounce > .zero {
        do {
          try await Task.sleep(for: debounce)
        } catch {
          return
        }
      }
      guard !Task.isCancelled,
        let self,
        self.searchGeneration == generation,
        self.activeQuery?.query == queryText
      else {
        return
      }

      let remoteResults = await remoteSearch(queryText)

      guard !Task.isCancelled,
        self.searchGeneration == generation,
        self.activeQuery?.query == queryText,
        case .bluesky(let latestSelfDID, let latestLocalProvider, _, _) = self.source
      else {
        return
      }

      let latestLocal = ChatMentionDetector.filterAndRankLocal(
        latestLocalProvider(),
        query: queryText,
        excludingDID: latestSelfDID
      )
      let merged = ChatMentionDetector.merge(
        local: latestLocal,
        remote: remoteResults,
        excludingDID: latestSelfDID
      )
      self.isLoadingRemote = false
      self.applySuggestions(merged)
    }
  }

  private func applySuggestions(_ newSuggestions: [ChatMentionCandidate]) {
    let previousSelectedID =
      suggestions.indices.contains(selectedIndex)
      ? suggestions[selectedIndex].id
      : nil

    suggestions = newSuggestions
    if let previousSelectedID,
      let preservedIndex = newSuggestions.firstIndex(where: { $0.id == previousSelectedID })
    {
      selectedIndex = preservedIndex
    } else {
      selectedIndex = 0
    }
    onStateChange?()
  }

  private func cancelRemoteSearch() {
    remoteSearchTask?.cancel()
    remoteSearchTask = nil
    searchGeneration &+= 1
    isLoadingRemote = false
  }
}
