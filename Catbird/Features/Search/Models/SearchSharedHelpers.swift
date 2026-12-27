import Foundation

/// Coordinates recent-search fill-arrow taps so iPadOS search-controller deactivation
/// during the tap cannot leave the search field unfocused or cleared.
struct SearchHistoryRefillState: Equatable, Sendable {
  private(set) var activeToken: UUID?
  private(set) var targetQuery: String?
  private(set) var observedFocusLoss = false

  @discardableResult
  mutating func begin(query: String, isCurrentlyFocused: Bool, token: UUID = UUID()) -> UUID {
    activeToken = token
    targetQuery = query
    observedFocusLoss = !isCurrentlyFocused
    return token
  }

  mutating func recordFocusChange(_ isFocused: Bool) {
    guard activeToken != nil else { return }
    if !isFocused {
      observedFocusLoss = true
    }
  }

  // periphery:ignore - used by macOS RefinedSearchView and SearchFilterWiringTests.
  func isPending(token: UUID) -> Bool {
    activeToken == token && targetQuery != nil
  }

  // periphery:ignore - used by macOS RefinedSearchView and SearchFilterWiringTests.
  func shouldRestoreFocus(token: UUID, currentText: String, isCurrentlyFocused: Bool) -> Bool {
    guard activeToken == token, let targetQuery else { return false }
    let matchesOrClearedDuringDeactivation =
      currentText == targetQuery || (currentText.isEmpty && !isCurrentlyFocused)
    guard matchesOrClearedDuringDeactivation else { return false }
    return observedFocusLoss || !isCurrentlyFocused
  }

  /// Cancels an active refill if the text diverges due to user input, while ignoring
  /// an empty-string wipe pushed by UIKit while the search bar is unfocused mid-deactivation.
  @discardableResult
  mutating func cancelIfTextDiverged(_ newText: String, isFocused: Bool) -> Bool {
    guard let targetQuery else { return false }
    if newText == targetQuery { return false }
    if newText.isEmpty && !isFocused { return false }
    cancel()
    return true
  }

  mutating func complete(token: UUID) {
    guard activeToken == token else { return }
    cancel()
  }

  mutating func cancel() {
    activeToken = nil
    targetQuery = nil
    observedFocusLoss = false
  }
}

/// Pure launch payload builder for opening Ask Catbird from Search, ensuring typed
/// queries preserve `.search(query:)` context and default to prefilling the composer.
enum AskCatbirdSearchHandoff {
  struct Launch: Equatable, Sendable {
    let context: CopilotContext
    let initialPrompt: String?
    let autoSend: Bool
  }

  static func makeLaunch(
    query: String,
    prefillPrompt: String? = nil,
    autoSend: Bool = false
  ) -> Launch {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedPrompt = prefillPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedPrompt = trimmedPrompt.flatMap { $0.isEmpty ? nil : $0 }
    let contextQuery = trimmedQuery.isEmpty ? (resolvedPrompt ?? "") : trimmedQuery
    let targetContext: CopilotContext = contextQuery.isEmpty ? .general : .search(query: contextQuery)
    return Launch(
      context: targetContext,
      initialPrompt: resolvedPrompt,
      autoSend: autoSend
    )
  }
}
