import Foundation

/// Monotonic per-turn taint latch tracking whether private account data has entered a turn.
///
/// Once tainted — either because the turn started with private context or because any private
/// read tool executed — the latch remains tainted for the lifetime of the turn and any retry
/// or safety fallback carrying over its evidence. No API clears the latch.
actor AskCatbirdPrivateDataTaintLatch {
  private var tainted: Bool

  init(initiallyTainted: Bool = false) {
    self.tainted = initiallyTainted
  }

  var isTainted: Bool { tainted }

  func markTainted() {
    tainted = true
  }
}
