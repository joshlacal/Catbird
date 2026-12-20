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
      detail: subject.plainTitle(for: .actionOnViewer),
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
      detail: subject.plainTitle(for: .sentReport),
      date: report.createdAt.toDate,
      isUnread: !report.isRead
    ) {
      CatbirdBadge(
        LocalizedStringKey(ModerationInboxCopy.reportStatus(report.status)),
        tone: report.status == "resolved" ? .success : .neutral)
    }
  }
}

// MARK: - Subject Context Hydration

/// Best-effort resolved preview for a Moderation Inbox subject (post or profile).
enum ModerationSubjectPreview: Equatable, Sendable {
  case idle
  case loading
  case post(
    uri: ATProtocolURI, authorHandle: String, authorDisplayName: String?, text: String, createdAt: Date?,
    earlierVersion: Bool = false)
  case profile(did: String, handle: String, displayName: String?)
  case unavailable(archivedText: String?)

  /// Hydrates a subject via `getPosts` or `getProfile`, falling back gracefully when content
  /// has been deleted, taken down, or cannot be fetched.
  static func hydrate(
    subject: ModerationSubjectRef,
    embeddedRecord: ATProtocolUnknown? = nil,
    client: ATProtoClient?
  ) async -> ModerationSubjectPreview {
    let archivedPostText = extractArchivedPostText(from: embeddedRecord)

    switch subject {
    case .account(let did):
      guard let client else { return .unavailable(archivedText: nil) }
      return await fetchProfile(did: did.didString(), client: client)

    case .record(let ref):
      guard let client else { return .unavailable(archivedText: archivedPostText) }
      if ref.uri.description.contains("/app.bsky.feed.post/") {
        do {
          let (code, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: [ref.uri]))
          if (200..<300).contains(code), let current = output?.posts.first, current.uri == ref.uri {
            // A report refers to the content at its CID, even after the author edits it.
            let post: AppBskyFeedDefs.PostView
            if current.cid == ref.cid {
              post = current
            } else {
              let (_, history) = try await client.app.bsky.feed.getPostVersions(input: .init(uri: ref.uri))
              guard let version = history?.versions.first(where: { $0.uri == ref.uri && $0.cid == ref.cid }) else {
                return .unavailable(archivedText: archivedPostText)
              }
              post = version
            }
            let feedPost = post.record.decoded(AppBskyFeedPost.self)
            return .post(
              uri: post.uri,
              authorHandle: post.author.handle.description,
              authorDisplayName: post.author.displayName,
              text: feedPost?.text ?? archivedPostText ?? "",
              createdAt: post.editedAt?.date ?? feedPost?.createdAt.date ?? post.indexedAt.date,
              earlierVersion: current.cid != ref.cid
            )
          }
        } catch {
          // Fall through to unavailable preview.
        }
        return .unavailable(archivedText: archivedPostText)
      } else {
        let authority = ref.uri.authority
        if authority.hasPrefix("did:") {
          return await fetchProfile(did: authority, client: client)
        }
        return .unavailable(archivedText: archivedPostText)
      }

    case .chatMessage(let messageRef):
      guard let client else { return .idle }
      return await fetchProfile(did: messageRef.did.didString(), client: client)

    case .chatConversation, .unknown:
      return .idle
    }
  }

  private static func fetchProfile(did: String, client: ATProtoClient) async -> ModerationSubjectPreview {
    do {
      let (code, profile) = try await client.app.bsky.actor.getProfile(
        input: .init(actor: ATIdentifier(string: did))
      )
      if (200..<300).contains(code), let profile {
        return .profile(
          did: profile.did.didString(),
          handle: profile.handle.description,
          displayName: profile.displayName
        )
      }
    } catch {
      // Fall through to unavailable preview.
    }
    return .unavailable(archivedText: nil)
  }

  private static func extractArchivedPostText(from record: ATProtocolUnknown?) -> String? {
    guard let record else { return nil }
    if let feedPost = record.decoded(AppBskyFeedPost.self) {
      let trimmed = feedPost.text.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
    if let text = record.rawData?["text"]?.stringValue {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
    return nil
  }
}

/// Renders hydrated subject context (post snippet + date or @handle, with View Post/Profile link
/// or graceful deleted/taken-down fallback) inside Moderation Inbox detail screens.
struct ModerationSubjectContextSection: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?

  let preview: ModerationSubjectPreview
  let subject: ModerationSubjectRef

  var body: some View {
    switch preview {
    case .idle:
      EmptyView()

    case .loading:
      Section {
        HStack(spacing: Space.sm) {
          ProgressView()
          Text("Loading content preview…", comment: "Moderation inbox subject preview loading")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(minHeight: ControlHeight.minHitTarget)
      } header: {
        Text("Content", comment: "Moderation inbox subject context section header")
      }

    case .post(let uri, let authorHandle, let authorDisplayName, let text, let createdAt, let earlierVersion):
      Section {
        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.xs) {
            if let displayName = authorDisplayName, !displayName.isEmpty {
              Text(displayName)
                .appFont(AppTextRole.subheadline.weight(.semibold))
                .foregroundStyle(theme.text(.primary))
                .lineLimit(1)
            }
            Text(verbatim: "@\(authorHandle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
            Spacer(minLength: 0)
            if let createdAt {
              Text(ModerationInboxCopy.formatted(createdAt))
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.tertiary))
            }
          }
          if earlierVersion {
            CatbirdBadge("Earlier version", tone: .info)
          }
          if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(text)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .lineLimit(4)
          } else {
            Text("Media or attachment post", comment: "Moderation inbox preview fallback for post with no text")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if let sceneContext {
          Button {
            sceneContext.navigationManager.navigate(to: .post(uri))
          } label: {
            Label(
              String(localized: "View Post", comment: "Moderation inbox button to open reported or actioned post"),
              systemImage: "arrow.up.right.square"
            )
            .appFont(AppTextRole.body)
            .frame(minHeight: ControlHeight.minHitTarget)
          }
        }
      } header: {
        Text("Content", comment: "Moderation inbox subject context section header")
      }

    case .profile(let did, let handle, let displayName):
      Section {
        VStack(alignment: .leading, spacing: Space.hairline) {
          if let displayName, !displayName.isEmpty {
            Text(displayName)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
          }
          Text(verbatim: "@\(handle)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if let sceneContext {
          Button {
            sceneContext.navigationManager.navigate(to: .profile(did))
          } label: {
            Label(
              String(localized: "View Profile", comment: "Moderation inbox button to open reported or actioned account"),
              systemImage: "person.crop.circle"
            )
            .appFont(AppTextRole.body)
            .frame(minHeight: ControlHeight.minHitTarget)
          }
        }
      } header: {
        Text("Account", comment: "Moderation inbox subject context section header for account")
      }

    case .unavailable(let archivedText):
      Section {
        VStack(alignment: .leading, spacing: Space.xs) {
          if let archivedText, !archivedText.isEmpty {
            Text(archivedText)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .lineLimit(4)
          }
          Text(unavailableCopy)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } header: {
        Text("Content", comment: "Moderation inbox subject context section header")
      }
    }
  }

  private var unavailableCopy: String {
    switch subject {
    case .account:
      return String(
        localized: "Account details aren’t available right now — the account may have been deactivated or taken down.",
        comment: "Moderation inbox fallback when account profile cannot be hydrated"
      )
    default:
      return String(
        localized: "This content is no longer publicly available — it may have been deleted or taken down.",
        comment: "Moderation inbox fallback when post or record cannot be hydrated"
      )
    }
  }
}
