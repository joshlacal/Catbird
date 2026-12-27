import CatbirdMLSCore
import SwiftUI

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
        VStack(alignment: .leading, spacing: Space.xs) {
          // Top line: Status Icon + Event Name + Time + Disclosure chevron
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

          // Reason
          Text(verbatim: item.friendlyCode)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .multilineTextAlignment(.leading)

          // Failure-to-recovery pairing line
          if let pairing = item.pairing {
            HStack(spacing: Space.xs) {
              Image(
                systemName: pairing.role == .recoveryResolution
                  ? "arrow.turn.down.right"
                  : "checkmark.circle"
              )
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
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(rowAccessibilityLabel)
      .accessibilityHint(
        Text(
          isExpanded
            ? "Collapse technical details"
            : "Expand technical code and conversation ID",
          comment: "VoiceOver hint on a diagnostic event row"
        )
      )

      if isExpanded {
        technicalDetailCard
      }
    }
    .padding(.vertical, Space.xs)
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
            localized: "Conversation ID", comment: "Label for short conversation ID prefix in expanded diagnostic row"),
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

  // MARK: - Presentation Helpers

  private var eventTitle: String {
    switch record.event {
    case .sendFailed:
      return String(
        localized: "A message didn’t send", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .sendRecovered:
      return String(
        localized: "A message sent after a retry", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .streamPaused:
      return String(localized: "Live updates paused", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .streamResumed:
      return String(localized: "Live updates resumed", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .rejoinWaiting:
      return String(
        localized: "Waiting to rejoin a conversation", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .conversationLoadFailed:
      return String(
        localized: "A conversation didn’t load", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .decryptRefused:
      return String(
        localized: "A message couldn’t be opened", comment: "Encrypted chat diagnostic event, as a plain sentence.")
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
