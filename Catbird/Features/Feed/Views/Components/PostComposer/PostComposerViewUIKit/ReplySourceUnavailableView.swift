import SwiftUI

/// Shown in place of the reply source while a restored reply draft's original post is loading,
/// or when it can't be loaded, with a way to retry or post the text as a new post.
struct ReplySourceUnavailableView: View {
  let vm: PostComposerViewModel
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if vm.parentRestoreFailed {
        Label("The post you’re replying to is unavailable.", systemImage: "exclamationmark.bubble")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Space.md) {
            Button("Try Again") { vm.retryParentRestore() }
              .buttonStyle(.catbird(.tonal))
            Button("Post as New Post") { vm.detachUnavailableParent() }
              .buttonStyle(.catbird(.tonal))
          }
          VStack(alignment: .leading, spacing: Space.sm) {
            Button("Try Again") { vm.retryParentRestore() }
              .buttonStyle(.catbird(.tonal))
            Button("Post as New Post") { vm.detachUnavailableParent() }
              .buttonStyle(.catbird(.tonal))
          }
        }
        .appFont(AppTextRole.subheadline)
      } else {
        HStack(spacing: Space.sm) {
          ProgressView()
          Text("Loading the original post…")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("reply-source-loading")
  }
}

/// Shown under a Circle reply whose Circle can no longer be posted to. The reply stays in its
/// Circle, so the only way to choose another audience is to post the text as a new post.
struct UnresolvedCircleReplyPrompt: View {
  let vm: PostComposerViewModel
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Label("Replies stay in their Circle. Post this as a new post to choose another audience.",
            systemImage: "person.2.slash")
        .appFont(AppTextRole.subheadline)
      .foregroundStyle(theme.text(.secondary))
      Button("Post as New Post") { vm.detachUnavailableParent() }
        .buttonStyle(.catbird(.tonal))
        .appFont(AppTextRole.subheadline)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Space.lg)
    .padding(.bottom, Space.lg)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("circle-reply-new-post")
  }
}
