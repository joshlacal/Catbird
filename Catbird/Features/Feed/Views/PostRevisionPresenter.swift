import Petrel
import SwiftUI

enum PostRevisionSheet: String, Identifiable {
  case edit, history
  var id: String { rawValue }
}

extension Notification.Name {
  static let confirmedPostEdit = Notification.Name("Catbird.confirmedPostEdit")
}

struct PostRevisionPresenter: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Bindable var state: PostState
  let viewModel: PostViewModel
  let menu: PostContextMenuViewModel

  func body(content: Content) -> some View {
    content.sheet(item: $state.revisionSheet) { request in
      switch request {
      case .edit:
        PostComposerViewUIKit(
          editing: state.currentPost, appState: appState, editingSession: sceneContext.composerEditingSession
        ) { updated in
          guard updated.author.did.didString() == appState.userDID else { return }
          if state.currentPost.uri == updated.uri {
            state.currentPost = updated
            viewModel.configure(post: updated, appState: appState)
            menu.configure(
              appState: appState, post: updated, allowsThreadSummary: menu.threadSummaryRequested,
              visibilityContext: menu.visibilityContext,
              rootPostURI: menu.rootPostURI, rootAuthorDID: menu.rootAuthorDID,
              isReplyHiddenByThreadgate: menu.isReplyHiddenByThreadgate)
          }
          NotificationCenter.default.post(name: .confirmedPostEdit, object: updated)
        }
      case .history:
        PostRevisionHistory(uri: state.currentPost.uri)
      }
    }
    .onChange(of: appState.userDID) { state.revisionSheet = nil }
  }
}

struct PostRevisionHistory: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  let uri: ATProtocolURI
  @State private var versions: [AppBskyFeedDefs.PostView] = []
  @State private var failed = false
  @State private var attempt = 0

  var body: some View {
    NavigationStack {
      Group {
        if failed {
          ErrorStateView(
            message: LoadFailureCopy.suggestion(for: .other),
            title: String(
              localized: "Couldn’t Load Edit History",
              comment: "Error state title when a post's edit history fails to load."),
            style: .overlay,
            retryAction: { attempt += 1 }
          )
        } else if versions.isEmpty {
          ProgressView("Loading edit history…")
        } else {
          List(versions.indices, id: \.self) { index in
            version(versions[index], latest: index == 0)
          }
          .settingsPageBackground()
        }
      }
      .navigationTitle("Edit History")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
      .task(id: attempt) { await load() }
    }
  }

  @ViewBuilder
  private func version(_ post: AppBskyFeedDefs.PostView, latest: Bool) -> some View {
    let presentation = PostModerationPresentation.make(
      post: post, policy: appState.moderationPolicy, surface: .contentView)
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(latest ? "Current version" : "Original post")
        .appFont(AppTextRole.headline)
      Text((post.editedAt ?? post.indexedAt).date, format: .dateTime.month().day().year().hour().minute().second())
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
      if !appState.moderationPolicy.isConfirmed || presentation.isFilteredFromList || presentation.concealsBody {
        Text("This version is hidden by your moderation settings.")
      } else if let record = try? post.record.toData() {
        let draft = PostEditDraft(record: record)
        if !draft.text.isEmpty {
          Text(verbatim: draft.text).textSelection(.enabled)
        }
        if !presentation.concealsMedia {
          ForEach(draft.alts.indices, id: \.self) { index in
            Text("Image \(index + 1) description").appFont(AppTextRole.caption)
            Text(verbatim: draft.alts[index].isEmpty ? String(localized: "No description") : draft.alts[index])
          }
        }
        if !draft.languages.isEmpty {
          Text("Languages · \(draft.languages)").appFont(AppTextRole.caption)
        }
        if !draft.labels.isEmpty {
          Text("Labels · \(draft.labels.sorted().joined(separator: ", "))").appFont(AppTextRole.caption)
        }
      } else {
        Text("This version couldn’t be read.")
      }
    }
    .appFont(AppTextRole.body)
    .padding(.vertical, Space.sm)
  }

  private func load() async {
    failed = false
    do {
      guard let client = appState.atProtoClient else {
        failed = true
        return
      }
      let (_, result) = try await client.app.bsky.feed.getPostVersions(input: .init(uri: uri))
      guard !Task.isCancelled, client === appState.atProtoClient, let result,
        result.uri == uri, !result.versions.isEmpty, result.versions.allSatisfy({ $0.uri == uri })
      else {
        failed = true
        return
      }
      versions = result.versions
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }
}
