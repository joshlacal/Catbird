import SwiftUI

/// What the status line under an outgoing message says. "Delivered" and "Read"
/// appear only when the data source reports them; nothing here infers them.
enum ChatMessageStatus: Equatable, Sendable {
  case sending
  case sent
  case delivered
  case read
  case retrying(attempt: Int, reason: String)
  case waitingForPeer(reason: String)
  case failed(reason: String)

  /// The status shown for `state`. Problems (failed, retrying, waiting) show on
  /// any outgoing message; the ordinary progress only on the newest one.
  static func resolve(_ state: MessageSendState, ownsStatusLine: Bool) -> ChatMessageStatus? {
    switch state {
    case .failed(let reason): return .failed(reason: reason)
    case .retrying(let attempt, _, let reason): return .retrying(attempt: attempt, reason: reason)
    case .waitingForPeer(let reason): return .waitingForPeer(reason: reason)
    case .sending: return ownsStatusLine ? .sending : nil
    case .sent: return ownsStatusLine ? .sent : nil
    case .delivered: return ownsStatusLine ? .delivered : nil
    case .read: return ownsStatusLine ? .read : nil
    }
  }
}

/// The small line under an outgoing message: "Sending…", "Sent", "Delivered",
/// "Read", or "Not delivered" with a Retry button.
struct ChatMessageStatusLine: View {
  let status: ChatMessageStatus
  var onRetry: (() -> Void)?

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    switch status {
    case .sending:
      plain(Text("Sending…", comment: "Status under the newest outgoing chat message while it is being sent."))
    case .sent:
      plain(Text("Sent", comment: "Status under the newest outgoing chat message once the server has it."))
    case .delivered:
      plain(Text("Delivered", comment: "Status under the newest outgoing chat message once delivered."))
    case .read:
      plain(Text("Read", comment: "Status under the newest outgoing chat message once the recipient read it."))
    case .retrying(let attempt, let reason):
      HStack(spacing: Space.xs) {
        Image(systemName: "arrow.clockwise")
        Text(
          "Retrying (attempt \(attempt))",
          comment: "Status under an outgoing chat message being sent again. %lld is the attempt number."
        )
      }
      .appFont(AppTextRole.caption2)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(
        "Retrying message send: \(reason)",
        comment: "VoiceOver label for a chat message being sent again. %@ is the reason."
      ))
    case .waitingForPeer(let reason):
      HStack(spacing: Space.xs) {
        Image(systemName: "person.crop.circle.badge.clock")
        Text(verbatim: reason)
      }
      .appFont(AppTextRole.caption2)
      .foregroundStyle(catbirdTheme.semantic(.warning))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(
        "Waiting for another device: \(reason)",
        comment: "VoiceOver label for a chat message waiting on a peer device. %@ is the reason."
      ))
    case .failed(let reason):
      failed(reason: reason)
    }
  }

  private func plain(_ text: Text) -> some View {
    text
      .appFont(AppTextRole.caption2)
      .foregroundStyle(catbirdTheme.text(.secondary))
  }

  private func showsDetailLine(for reason: String) -> Bool {
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let lower = trimmed.lowercased()
    return lower != "not delivered"
      && lower != "failed to send"
      && lower != "failed to send message"
      && lower != "send failed"
  }

  private func failed(reason: String) -> some View {
    VStack(alignment: .trailing, spacing: Space.hairline) {
      HStack(spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Image(systemName: "exclamationmark.circle.fill")
          Text("Not delivered", comment: "Status under an outgoing chat message that failed to send.")
        }
        .appFont(AppTextRole.caption2)
        .foregroundStyle(catbirdTheme.semantic(.danger))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(
          "Message failed to send: \(reason)",
          comment: "VoiceOver label for a chat message that failed to send. %@ is the reason."
        ))

        if let onRetry {
          Button(action: onRetry) {
            Text("Retry", comment: "Button that sends a failed chat message again.")
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityHint(Text(
            "Sends this message again",
            comment: "VoiceOver hint for the Retry button under a failed chat message."
          ))
        }
      }

      if showsDetailLine(for: reason) {
        Text(verbatim: reason)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.trailing)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityHidden(true)
      }
    }
  }
}
