import Foundation

extension CommunityReviewDependencies {
  /// Setup may stop suggesting someone as soon as a follow succeeds. Recheck
  /// the missing identifiers independently. A stale negative or failed read
  /// must preserve the receipt and the cross-window duplicate-follow guard.
  func recoverableEntries(
    from receipt: CommunityReviewReceipt, offered: Set<Target>
  ) async -> [CommunityReviewReceipt.Entry]? {
    var sources: [String: Int] = [:]
    for entry in receipt.entries where !offered.contains(entry.target) {
      guard entry.uncertainFollow, case .follow(let did) = entry.target,
        !did.isEmpty, did != accountDID, let source = entry.sourceID,
        source >= 0, recoverySources.contains(source)
      else { return nil }
      sources[did] = source
    }
    guard !sources.isEmpty else { return receipt.entries }
    guard let confirmOmittedFollows,
      let confirmed = try? await confirmOmittedFollows(sources, receipt.catalogVersion),
      confirmed == Set(sources.keys), !Task.isCancelled, isCurrent(),
      receipts.isCurrent(receipt, accountDID: accountDID)
    else { return nil }
    // Reconcile the remaining offers against the original revision. The store
    // removes verified entries only if that same receipt is still current.
    return receipt.entries.filter { offered.contains($0.target) }
  }
}
