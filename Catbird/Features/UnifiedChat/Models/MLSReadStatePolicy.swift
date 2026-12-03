import Foundation

/// Who decides when an encrypted conversation is marked read.
enum MLSReadStatePolicy: Equatable, Sendable {
  /// Every load and refresh marks the loaded rows read (the macOS views).
  case automatic
  /// Only the transcript's read gate (`ChatReadGate`) marks rows read, plus any
  /// refresh that lands while the gate reports the transcript eligible (iOS).
  case transcriptDriven

  static var platformDefault: MLSReadStatePolicy {
    #if os(iOS)
    .transcriptDriven
    #else
    .automatic
    #endif
  }
}
