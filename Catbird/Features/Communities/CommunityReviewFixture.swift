import Foundation

extension CommunityReviewDependencies {
  /// The offline chooser exercises the same transaction as a signed-in account.
  /// Its mutations and receipts live only for the lifetime of this fixture.
  static func fixture(accountDID: String, catalogVersion: String, failFirst: Bool) -> Self {
    var applied = Set<Target>()
    var shouldFail = failFirst
    return Self(
      accountDID: accountDID,
      isCurrent: { true },
      inspect: { targets, version in
        guard version == catalogVersion else { throw CommunityReviewContextError.catalogChanged }
        return targets.reduce(into: [:]) { result, target in
          result[target] = applied.contains(target) ? .alreadySatisfied : .ready
        }
      },
      submit: { target, stillCurrent in
        guard stillCurrent() else { return .pending }
        if shouldFail {
          shouldFail = false
          return .failed
        }
        return applied.insert(target).inserted ? .confirmed : .alreadySatisfied
      },
      receipts: CommunityReviewReceiptStore(defaults: nil))
  }
}
