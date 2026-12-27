import CatbirdMLSCore
import SwiftUI

// MARK: - Filter & Pairing Helpers (Pure & Unit-Testable)

enum MLSDiagnosticCategory: String, CaseIterable, Identifiable, Sendable {
  case all
  case failures
  case pauses
  case recoveries

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      return String(localized: "All", comment: "Filter chip showing all encrypted chat diagnostic events")
    case .failures:
      return String(localized: "Failures", comment: "Filter chip showing failed encrypted chat diagnostic events")
    case .pauses:
      return String(
        localized: "Pauses", comment: "Filter chip showing paused or waiting encrypted chat diagnostic events")
    case .recoveries:
      return String(localized: "Recoveries", comment: "Filter chip showing recovered encrypted chat diagnostic events")
    }
  }

  func matches(_ event: MLSDiagnosticEvent) -> Bool {
    switch self {
    case .all:
      return true
    case .failures:
      switch event {
      case .sendFailed, .conversationLoadFailed, .decryptRefused:
        return true
      case .streamPaused, .rejoinWaiting, .sendRecovered, .streamResumed:
        return false
      }
    case .pauses:
      switch event {
      case .streamPaused, .rejoinWaiting:
        return true
      case .sendFailed, .conversationLoadFailed, .decryptRefused, .sendRecovered, .streamResumed:
        return false
      }
    case .recoveries:
      switch event {
      case .sendRecovered, .streamResumed:
        return true
      case .sendFailed, .conversationLoadFailed, .decryptRefused, .streamPaused, .rejoinWaiting:
        return false
      }
    }
  }
}

struct MLSDiagnosticPairing: Equatable, Sendable {
  enum Role: Equatable, Sendable {
    case recoveredOrigin
    case recoveryResolution
  }

  let role: Role
  let summary: String
}

enum MLSDiagnosticInspector {
  /// Pairs recovery events (`.sendRecovered` -> `.sendFailed`, `.streamResumed` -> `.streamPaused`)
  /// in a newest-first diagnostic array and returns per-index pairing summaries.
  nonisolated static func computePairings(
    for newestFirstRecords: [MLSDiagnosticRecord]
  ) -> [Int: MLSDiagnosticPairing] {
    var pairings: [Int: MLSDiagnosticPairing] = [:]
    var claimedOrigins: Set<Int> = []

    for recoveryIndex in newestFirstRecords.indices {
      let recovery = newestFirstRecords[recoveryIndex]
      let expectedOrigin: MLSDiagnosticEvent? =
        switch recovery.event {
        case .sendRecovered: .sendFailed
        case .streamResumed: .streamPaused
        default: nil
        }
      guard let expectedOrigin else { continue }

      // `newestFirstRecords` is ordered newest-first, so earlier events sit at indices > recoveryIndex.
      guard
        let originIndex = ((recoveryIndex + 1)..<newestFirstRecords.count).first(where: { candidateIndex in
          guard !claimedOrigins.contains(candidateIndex) else { return false }
          let candidate = newestFirstRecords[candidateIndex]
          guard candidate.event == expectedOrigin else { return false }
          guard candidate.occurredAt <= recovery.occurredAt else { return false }
          if let recConvo = recovery.conversationIDPrefix,
            let origConvo = candidate.conversationIDPrefix
          {
            return recConvo == origConvo
          }
          return true
        })
      else { continue }

      claimedOrigins.insert(originIndex)
      let origin = newestFirstRecords[originIndex]
      let elapsed = max(0, recovery.occurredAt.timeIntervalSince(origin.occurredAt))
      let durationLabel = formatRecoveryDuration(elapsed)
      let recoveredTime = recovery.occurredAt.formatted(date: .omitted, time: .shortened)

      pairings[recoveryIndex] = MLSDiagnosticPairing(
        role: .recoveryResolution,
        summary: String(
          localized: "Recovered after \(durationLabel)",
          comment: "Diagnostic pairing label on a recovery row showing time since failure or pause"
        )
      )
      pairings[originIndex] = MLSDiagnosticPairing(
        role: .recoveredOrigin,
        summary: String(
          localized: "Recovered at \(recoveredTime)",
          comment: "Diagnostic pairing label on a failure or pause row showing when it recovered"
        )
      )
    }

    return pairings
  }

  nonisolated static func formatRecoveryDuration(_ seconds: TimeInterval) -> String {
    let rounded = Int(seconds.rounded())
    if rounded < 1 {
      return String(localized: "<1s", comment: "Sub-second recovery duration in diagnostics")
    }
    if rounded < 60 {
      return String(localized: "\(rounded)s", comment: "Recovery duration in seconds in diagnostics")
    }
    let minutes = rounded / 60
    let remSeconds = rounded % 60
    if minutes < 60 {
      if remSeconds > 0 {
        return String(localized: "\(minutes)m \(remSeconds)s", comment: "Recovery duration in minutes and seconds")
      }
      return String(localized: "\(minutes)m", comment: "Recovery duration in minutes")
    }
    let hours = minutes / 60
    let remMinutes = minutes % 60
    if remMinutes > 0 {
      return String(localized: "\(hours)h \(remMinutes)m", comment: "Recovery duration in hours and minutes")
    }
    return String(localized: "\(hours)h", comment: "Recovery duration in hours")
  }
}

struct IndexedDiagnosticRecord: Identifiable, Equatable, Sendable {
  let id: String
  let record: MLSDiagnosticRecord
  let formattedTime: String
  let friendlyCode: String
  let pairing: MLSDiagnosticPairing?
}

extension MLSDiagnosticInspector {
  // MARK: - Data Operations (Off Main-Actor Buffer Read)

  nonisolated static func buildIndexedRecords(_ raw: [MLSDiagnosticRecord]) -> [IndexedDiagnosticRecord] {
    let pairings = MLSDiagnosticInspector.computePairings(for: raw)
    var result: [IndexedDiagnosticRecord] = []
    result.reserveCapacity(raw.count)
    for (idx, record) in raw.enumerated() {
      let friendly = friendlyCodeString(for: record.code)
      let timeLabel = record.occurredAt.formatted(date: .omitted, time: .shortened)
      let stableID =
        "\(Int64(record.occurredAt.timeIntervalSince1970 * 1_000))-\(record.event.rawValue)-\(record.code)-\(idx)"
      result.append(
        IndexedDiagnosticRecord(
          id: stableID,
          record: record,
          formattedTime: timeLabel,
          friendlyCode: friendly,
          pairing: pairings[idx]
        )
      )
    }
    return result
  }

  private nonisolated static func friendlyCodeString(for code: String) -> String {
    switch code {
    case "400 StaleCoordinates", "StaleCoordinates":
      return String(localized: "The conversation was out of date", comment: "Plain-language diagnostic reason.")
    case "429 RateLimited", "RateLimited":
      return String(localized: "The server was busy", comment: "Plain-language diagnostic reason.")
    case "502 UpstreamTimeout", "502":
      return String(localized: "The server took too long to respond", comment: "Plain-language diagnostic reason.")
    case "RecipientNotReady":
      return String(localized: "The recipient’s device wasn’t ready yet", comment: "Plain-language diagnostic reason.")
    case "ConversationAlreadyExists":
      return String(localized: "The conversation already exists", comment: "Plain-language diagnostic reason.")
    case "SecretReuse":
      return String(localized: "Messages arrived out of sync", comment: "Plain-language diagnostic reason.")
    case "GenerationMismatch":
      return String(localized: "Messages arrived out of order", comment: "Plain-language diagnostic reason.")
    default:
      return code
    }
  }
}
