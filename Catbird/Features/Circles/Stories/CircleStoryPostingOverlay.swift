import Petrel
import SwiftUI

/// Progress, the question about members left out, and failure, over the editor.
struct CircleStoryPostingOverlay: View {
  let circle: CircleSummary
  let model: CircleStoryPostingModel
  let retry: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    switch model.state {
    case .idle, .posted:
      EmptyView()
    case .posting:
      card {
        ProgressView()
          .controlSize(.large)
        title(Text("Posting…", comment: "Shown while a story is being posted."))
      }
    case .confirming(let exclusions):
      card {
        CircleStoryLeftOut(exclusions: exclusions)
        Button {
          model.resolve(postWithoutThem: true)
        } label: {
          Text("Post Without Them", comment: "Posts a story although some members can’t see it.")
        }
        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
        .accessibilityIdentifier("circles.story.postWithout")
        Button {
          model.resolve(postWithoutThem: false)
        } label: {
          Text("Cancel", comment: "Goes back to the story editor without posting.")
        }
        .buttonStyle(.catbird(.muted, size: .md, fullWidth: true))
        .accessibilityIdentifier("circles.story.cancelPost")
      }
    case .failed(let message):
      card {
        title(Text("Not Posted", comment: "Title when posting a story failed."))
        Text(message)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
          .accessibilityIdentifier("circles.story.postFailure")
        if model.canRetry {
          Button(action: retry) {
            Text("Try Again", comment: "Posts the same story again.")
          }
          .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
          .accessibilityIdentifier("circles.story.postRetry")
        }
        Button {
          model.dismissFailure()
        } label: {
          Text("Keep Editing", comment: "Returns to the story editor.")
        }
        .buttonStyle(.catbird(.muted, size: .md, fullWidth: true))
        .accessibilityIdentifier("circles.story.keepEditing")
      }
    }
  }

  private func title(_ text: Text) -> some View {
    text
      .appFont(AppTextRole.headline)
      .foregroundStyle(theme.text(.primary))
      .multilineTextAlignment(.center)
      .accessibilityAddTraits(.isHeader)
  }

  /// Covers the editor, which keeps the work underneath. Scrolls when large
  /// text or a long list does not fit.
  private func card(@ViewBuilder content: () -> some View) -> some View {
    let stack = VStack(spacing: Space.md) { content() }
      .padding(Space.xl)
      .frame(maxWidth: 420)
    return ZStack {
      theme.surface(.canvas).ignoresSafeArea()
      ViewThatFits(in: .vertical) {
        stack
        ScrollView { stack.frame(maxWidth: .infinity) }
      }
    }
    .accessibilityAddTraits(.isModal)
  }
}

/// Who would not see the story, and why.
private struct CircleStoryLeftOut: View {
  let exclusions: CircleStoryExclusions

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var handles: [String: String] = [:]

  private struct Row: Identifiable {
    let id: String
    let reason: String
  }

  private var rows: [Row] {
    exclusions.excluded.map { account in
      Row(
        id: account.did,
        reason: account.unreachable
          ? String(
            localized: "Their keys couldn’t be looked up just now.",
            comment: "Why a member can’t see a story: a lookup failed.")
          : String(
            localized: "They can’t receive Circle keys yet.",
            comment: "Why a member can’t see a story: their account isn’t set up for it."))
    }
      + exclusions.missing.map { did in
        Row(
          id: did,
          reason: String(
            localized: "The server no longer lists them.",
            comment: "Why a member can’t see a story: not on the server’s member list."))
      }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text("Some members won’t see this", comment: "Title when a story would leave out members.")
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.primary))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("circles.story.leftOut")
      Text("Nobody can be added after you post.", comment: "Warns that a story’s audience is fixed.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
      ForEach(rows) { row in
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(verbatim: handles[row.id].map { "@\($0)" } ?? row.id)
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .truncationMode(.middle)
          Text(verbatim: row.reason)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .accessibilityElement(children: .combine)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .task {
      let resolve = appState.circleOwnerHandleResolver
      for row in rows {
        guard let did = try? DID(didString: row.id), let handle = await resolve(did) else { continue }
        handles[row.id] = handle
      }
    }
  }
}
