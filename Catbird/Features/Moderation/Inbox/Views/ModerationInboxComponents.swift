import Petrel
import PetrelOzone
import SwiftUI

// MARK: - States

/// A full-screen message with an optional Try Again button.
struct ModerationInboxMessage: View {
  @Environment(\.catbirdTheme) private var theme
  let systemImage: String
  let title: String
  let message: String
  var retry: (() -> Void)?

  var body: some View {
    VStack(spacing: Space.md) {
      Image(systemName: systemImage)
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)
      Text(title)
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.center)
      Text(message)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
      if let retry {
        Button(action: retry) {
          Text("Try Again", comment: "Moderation inbox retry button")
        }
        .buttonStyle(.catbird(.tonal, size: .md))
      }
    }
    .padding(Space.screenMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct ModerationInboxEmpty: View {
  @Environment(\.catbirdTheme) private var theme
  let message: String

  var body: some View {
    Section {
      Text(message)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, Space.xl)
    }
  }
}

struct ModerationInboxListError: View {
  let message: String
  let retry: () -> Void

  var body: some View {
    Section {
      CatbirdNotice(
        tone: .warning,
        message: LocalizedStringKey(message),
        actionTitle: "Try Again",
        action: retry)
    }
    .listRowInsets(EdgeInsets())
    .listRowBackground(Color.clear)
  }
}

struct ModerationInboxLoadingRow: View {
  var body: some View {
    Section {
      ProgressView().frame(maxWidth: .infinity).padding(.vertical, Space.xl)
    }
  }
}

/// The bottom of a list: a spinner while paging, or a plain note if paging failed.
struct ModerationInboxFooter: View {
  @Environment(\.catbirdTheme) private var theme
  let state: String?
  let isLoading: Bool

  var body: some View {
    if isLoading {
      ProgressView().frame(maxWidth: .infinity)
    } else if let state {
      Text(state)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
    }
  }
}

// MARK: - Standing

struct ModerationStandingNotice: View {
  let standing: ModerationStanding

  var body: some View {
    CatbirdNotice(
      tone: standing.standing == "atRisk" || standing.hasActiveSuspension ? .danger : .warning,
      title: LocalizedStringKey(ModerationInboxCopy.standingTitle(standing.standing)),
      message: LocalizedStringKey(message))
  }

  private var message: String {
    var parts = [ModerationInboxCopy.standingMessage(standing.standing)]
    if let state = standing.enforcementState,
      let sentence = ModerationInboxCopy.enforcementSentence(
        state: state, scope: standing.enforcementScope, expiresAt: standing.expiresAt) {
      parts.append(sentence)
    }
    return parts.joined(separator: " ")
  }
}

// MARK: - Rows

private struct ModerationRowLayout<Trailing: View>: View {
  @Environment(\.catbirdTheme) private var theme
  let title: String
  let detail: String?
  let date: Date?
  let isUnread: Bool
  @ViewBuilder var trailing: () -> Trailing

  var body: some View {
    HStack(alignment: .top, spacing: Space.sm) {
      Circle()
        .fill(isUnread ? theme.accentChrome : Color.clear)
        .frame(width: Space.sm, height: Space.sm)
        .padding(.top, Space.xs)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(title)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        if let detail {
          Text(detail)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        if let date {
          Text(ModerationInboxCopy.formatted(date))
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.tertiary))
        }
        trailing()
      }
      Spacer(minLength: 0)
    }
    .frame(minHeight: ControlHeight.minHitTarget, alignment: .top)
    .accessibilityElement(children: .combine)
  }
}

/// One entry in the Activity tab. Opens the action or report it is about.
struct ModerationNotificationRow: View {
  let notification: ToolsOzoneInboxDefs.Notification
  let model: ModerationInboxModel

  var body: some View {
    let text = ModerationInboxCopy.notificationText(reason: notification.reason)
    switch notification.target {
    case .toolsOzoneInboxDefsSubjectRef(let ref):
      NavigationLink {
        ModerationActionDetailView(subject: ModerationSubjectRef(ref.subject), model: model)
      } label: {
        layout(text)
      }
    case .toolsOzoneInboxDefsReportRef(let ref):
      NavigationLink {
        ModerationReportDetailView(reportID: ref.reportId, model: model)
      } label: {
        layout(text)
      }
    default:
      layout(text)
    }
  }

  private func layout(_ text: (title: String, detail: String)) -> some View {
    ModerationRowLayout(
      title: text.title, detail: text.detail, date: notification.createdAt.toDate,
      isUnread: !notification.isRead
    ) { EmptyView() }
  }
}

/// One entry in the Actions on You tab.
struct ModerationActionRow: View {
  let view: ToolsOzoneInboxDefs.SubjectView

  var body: some View {
    let subject = ModerationSubjectRef(view.subject)
    ModerationRowLayout(
      title: ModerationInboxCopy.actionTitle(type: view.latestAction?.type),
      detail: subject.plainTitle,
      date: view.updatedAt.toDate,
      isUnread: !view.isRead
    ) {
      if let badge = view.appeal.flatMap({ ModerationInboxCopy.appealBadge(state: $0.state, outcome: $0.outcome) }) {
        CatbirdBadge(LocalizedStringKey(badge), tone: .info)
      }
    }
  }
}

/// One entry in the Your Reports tab.
struct ModerationReportRow: View {
  let report: ToolsOzoneInboxListReports.ReportView

  var body: some View {
    let subject = ModerationSubjectRef(report.subject)
    ModerationRowLayout(
      title: ModerationInboxCopy.reportReason(report.reasonType),
      detail: subject.plainTitle,
      date: report.createdAt.toDate,
      isUnread: !report.isRead
    ) {
      CatbirdBadge(
        LocalizedStringKey(ModerationInboxCopy.reportStatus(report.status)),
        tone: report.status == "resolved" ? .success : .neutral)
    }
  }
}
