import Foundation

/// Monotonic per-turn taint latch tracking whether private account data has entered a turn.
///
/// Once tainted — either because the turn started with private context or because any private
/// read tool executed — the latch remains tainted for the lifetime of the turn and any retry
/// or safety fallback carrying over its evidence. No API clears the latch.
actor AskCatbirdPrivateDataTaintLatch {
  private var tainted: Bool
  /// Saves the mark with the conversation. It runs as the private read happens, so a retry,
  /// a reset response or a cancelled turn cannot lose it.
  private let onTaint: (@Sendable () async -> Void)?

  init(initiallyTainted: Bool = false, onTaint: (@Sendable () async -> Void)? = nil) {
    self.tainted = initiallyTainted
    self.onTaint = onTaint
  }

  var isTainted: Bool { tainted }

  func markTainted() async {
    guard !tainted else { return }
    tainted = true
    await onTaint?()
  }
}
