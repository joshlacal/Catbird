//
//  MLSChatDiagnosticsSupport.swift
//  Catbird
//
//  Filter categories, failure-to-recovery pairing helpers, and expandable row
//  presentation for MLS encrypted chat diagnostics.
//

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
        localized: "Pauses",
        comment: "Filter chip showing paused or waiting encrypted chat diagnostic events"
      )
    case .recoveries:
      return String(
        localized: "Recoveries",
        comment: "Filter chip showing recovered encrypted chat diagnostic events"
      )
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
          guard candidate.event == expectedOrigin, candidate.occurredAt <= recovery.occurredAt else { return false }
          if let recConvo = recovery.conversationIDPrefix, let origConvo = candidate.conversationIDPrefix {
            return recConvo == origConvo
          }
          return true
        })
      else { continue }

      claimedOrigins.insert(originIndex)
      let origin = newestFirstRecords[originIndex]
      let durationLabel = formatRecoveryDuration(max(0, recovery.occurredAt.timeIntervalSince(origin.occurredAt)))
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

// MARK: - Row View

struct DiagnosticRecordRow: View {
  let item: IndexedDiagnosticRecord
  let isExpanded: Bool
  let onToggleExpand: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var record: MLSDiagnosticRecord { item.record }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Button(action: onToggleExpand) {
        rowSummary
          .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(rowAccessibilityLabel)
      .accessibilityHint(
        Text(
          isExpanded ? "Collapse technical details" : "Expand technical code and conversation ID",
          comment: "VoiceOver hint on a diagnostic event row"
        )
      )

      if isExpanded {
        technicalDetailCard
      }
    }
    .padding(.vertical, Space.xs)
  }

  private var rowSummary: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(alignment: .center, spacing: Space.sm) {
        eventIcon
          .catbirdSymbol(.inline)
          .accessibilityHidden(true)

        Text(eventTitle)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(eventColor)
          .multilineTextAlignment(.leading)

        Spacer(minLength: Space.sm)

        Text(verbatim: item.formattedTime)
          .appFont(AppTextRole.caption2)
          .monospacedDigit()
          .foregroundStyle(catbirdTheme.text(.secondary))

        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
          .catbirdSymbol(.inline)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .accessibilityHidden(true)
      }

      Text(verbatim: item.friendlyCode)
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.leading)

      if let pairing = item.pairing {
        HStack(spacing: Space.xs) {
          Image(systemName: pairing.role == .recoveryResolution ? "arrow.turn.down.right" : "checkmark.circle")
            .catbirdSymbol(.inline)
            .foregroundStyle(catbirdTheme.semantic(.success))
            .accessibilityHidden(true)

          Text(verbatim: pairing.summary)
            .appFont(AppTextRole.caption2)
            .monospacedDigit()
            .foregroundStyle(catbirdTheme.semantic(.success))
        }
      }
    }
  }

  private var technicalDetailCard: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      technicalField(
        label: String(
          localized: "Technical Code", comment: "Label for technical error code in expanded diagnostic row"),
        value: record.code
      )
      if let conversationPrefix = record.conversationIDPrefix, !conversationPrefix.isEmpty {
        technicalField(
          label: String(
            localized: "Conversation ID",
            comment: "Label for short conversation ID prefix in expanded diagnostic row"
          ),
          value: conversationPrefix
        )
      }
      if let epoch = record.epoch {
        technicalField(
          label: String(localized: "Epoch", comment: "Label for MLS epoch in expanded diagnostic row"),
          value: String(epoch)
        )
      }
      if let attempt = record.attempt {
        technicalField(
          label: String(localized: "Attempt", comment: "Label for retry attempt count in expanded diagnostic row"),
          value: String(attempt)
        )
      }
      if let retryAfter = record.retryAfter, retryAfter > 0 {
        technicalField(
          label: String(localized: "Retry After", comment: "Label for retry delay in expanded diagnostic row"),
          value: MLSDiagnosticInspector.formatRecoveryDuration(retryAfter)
        )
      }
      if let pairing = item.pairing {
        technicalField(
          label: String(localized: "Recovery Pairing", comment: "Label for failure-to-recovery pairing status"),
          value: pairing.summary
        )
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.md)
    .catbirdCard(.embed, radius: .sm)
    .accessibilityIdentifier("mls-diagnostics-detail-\(item.id)")
  }

  private func technicalField(label: String, value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Text(label)
        .appFont(AppTextRole.caption2)
        .foregroundStyle(catbirdTheme.text(.tertiary))
      Spacer(minLength: Space.sm)
      Text(verbatim: value)
        .appFont(AppTextRole.caption.monospaced())
        .monospacedDigit()
        .foregroundStyle(catbirdTheme.text(.primary))
        .textSelection(.enabled)
        .multilineTextAlignment(.trailing)
    }
  }

  private var rowAccessibilityLabel: String {
    var parts = ["\(eventTitle), \(item.friendlyCode), at \(item.formattedTime)"]
    if let pairing = item.pairing {
      parts.append(pairing.summary)
    }
    return parts.joined(separator: ", ")
  }

  private var eventTitle: String {
    switch record.event {
    case .sendFailed:
      return String(
        localized: "A message didn’t send", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .sendRecovered:
      return String(
        localized: "A message sent after a retry",
        comment: "Encrypted chat diagnostic event, as a plain sentence."
      )
    case .streamPaused:
      return String(localized: "Live updates paused", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .streamResumed:
      return String(localized: "Live updates resumed", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .rejoinWaiting:
      return String(
        localized: "Waiting to rejoin a conversation",
        comment: "Encrypted chat diagnostic event, as a plain sentence."
      )
    case .conversationLoadFailed:
      return String(
        localized: "A conversation didn’t load",
        comment: "Encrypted chat diagnostic event, as a plain sentence."
      )
    case .decryptRefused:
      return String(
        localized: "A message couldn’t be opened",
        comment: "Encrypted chat diagnostic event, as a plain sentence."
      )
    }
  }

  private var eventColor: Color {
    switch record.event {
    case .sendFailed, .conversationLoadFailed, .decryptRefused:
      return catbirdTheme.semantic(.danger)
    case .streamPaused, .rejoinWaiting:
      return catbirdTheme.semantic(.warning)
    case .sendRecovered, .streamResumed:
      return catbirdTheme.semantic(.success)
    }
  }

  @ViewBuilder
  private var eventIcon: some View {
    switch record.event {
    case .sendFailed:
      Image(systemName: "exclamationmark.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.danger))
    case .sendRecovered:
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.success))
    case .streamPaused:
      Image(systemName: "pause.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.warning))
    case .streamResumed:
      Image(systemName: "play.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.success))
    case .rejoinWaiting:
      Image(systemName: "clock.arrow.circlepath")
        .foregroundStyle(catbirdTheme.semantic(.warning))
    case .conversationLoadFailed:
      Image(systemName: "xmark.octagon.fill")
        .foregroundStyle(catbirdTheme.semantic(.danger))
    case .decryptRefused:
      Image(systemName: "lock.slash.fill")
        .foregroundStyle(catbirdTheme.semantic(.danger))
    }
  }
}
