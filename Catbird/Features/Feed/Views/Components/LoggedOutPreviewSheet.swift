//
//  LoggedOutPreviewSheet.swift
//  Catbird
//
//  Read-only half-sheet modal showing how a public post or profile looks to
//  logged-out visitors via https://public.api.bsky.app (zero session credentials).
//

import Petrel
import SwiftUI

struct LoggedOutPreviewSheet: View {
  let target: LoggedOutPreviewTarget
  var service: LoggedOutPublicPreviewService = .shared

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  @State private var isLoading = true
  @State private var postSnapshot: LoggedOutPostPreviewSnapshot?
  @State private var profileSnapshot: LoggedOutProfilePreviewSnapshot?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          headerBadgeRow

          if isLoading {
            loadingView
          } else {
            previewBody
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.md)
      }
      .background(theme.surface(.canvas))
      .navigationTitle(
        Text("Logged-Out Preview", comment: "Navigation title for read-only logged-out preview sheet")
      )
      .modifier(LoggedOutPreviewToolbarTitleModifier())
      .toolbar { toolbarContent }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .task(id: target) {
      await load(forceRefresh: false)
    }
    .accessibilityIdentifier("loggedOutPreview.sheet")
  }

  @ToolbarContentBuilder
  private var toolbarContent: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button {
        dismiss()
      } label: {
        Image(systemName: "xmark")
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(Text("Close", comment: "Closes the logged-out preview sheet"))
      .accessibilityIdentifier("loggedOutPreview.close")
    }

    ToolbarItem(placement: .primaryAction) {
      Button {
        Task { await load(forceRefresh: true) }
      } label: {
        Image(systemName: "arrow.clockwise")
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .disabled(isLoading)
      .accessibilityLabel(Text("Refresh public preview", comment: "Refreshes the logged-out public preview"))
      .accessibilityIdentifier("loggedOutPreview.refresh")
    }
  }

  private var headerBadgeRow: some View {
    HStack(spacing: Space.sm) {
      CatbirdBadge(
        Text("Logged-Out Public View", comment: "Badge indicating content was fetched unauthenticated"),
        systemImage: "eye.slash",
        tone: .info
      )
      .accessibilityIdentifier("loggedOutPreview.badge")

      Spacer(minLength: Space.xs)

      Text(verbatim: "public.api.bsky.app")
        .appFont(AppTextRole.caption.monospaced())
        .foregroundStyle(theme.text(.tertiary))
        .lineLimit(1)
    }
  }

  private var loadingView: some View {
    HStack(spacing: Space.md) {
      ProgressView()
      Text("Checking public AppView…", comment: "Loading status in logged-out preview sheet")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.panel, radius: .md)
  }

  @ViewBuilder
  private var previewBody: some View {
    switch target {
    case .post:
      if let postSnapshot {
        postPreviewContent(postSnapshot)
      }
    case .profile:
      if let profileSnapshot {
        profilePreviewContent(profileSnapshot)
      }
    }
  }

  @ViewBuilder
  private func postPreviewContent(_ snapshot: LoggedOutPostPreviewSnapshot) -> some View {
    ForEach(snapshot.explanations) { explanation in
      CatbirdNotice(
        tone: explanation.tone,
        title: Text(verbatim: explanation.title),
        message: Text(verbatim: explanation.detail)
      )
    }

    if snapshot.isPubliclyVisible, let post = snapshot.post {
      if snapshot.explanations.isEmpty {
        CatbirdNotice(
          tone: .success,
          title: Text("Publicly visible", comment: "Notice title when a post is visible to logged-out visitors"),
          message: Text(
            "Anyone browsing without an account can read this post on the public Bluesky AppView.",
            comment: "Notice detail when a post is visible to logged-out visitors"
          )
        )
      }
      LoggedOutPublicPostCard(post: post)
    }
  }

  @ViewBuilder
  private func profilePreviewContent(_ snapshot: LoggedOutProfilePreviewSnapshot) -> some View {
    ForEach(snapshot.explanations) { explanation in
      CatbirdNotice(
        tone: explanation.tone,
        title: Text(verbatim: explanation.title),
        message: Text(verbatim: explanation.detail)
      )
    }

    if snapshot.isPubliclyVisible, let profile = snapshot.profile {
      if snapshot.explanations.isEmpty {
        CatbirdNotice(
          tone: .success,
          title: Text(
            "Publicly visible profile", comment: "Notice title when a profile is visible to logged-out visitors"),
          message: Text(
            "Logged-out visitors can view this profile and its public posts.",
            comment: "Notice detail when a profile is visible to logged-out visitors"
          )
        )
      }
      LoggedOutPublicProfileCard(profile: profile)

      if !snapshot.recentPosts.isEmpty {
        VStack(alignment: .leading, spacing: Space.sm) {
          CatbirdSectionHeader(
            title: Text("Recent Public Posts", comment: "Section header for recent public posts in logged-out preview")
          )
          ForEach(snapshot.recentPosts.prefix(3), id: \.post.uri) { item in
            LoggedOutPublicPostCard(post: item.post)
          }
        }
      }
    }
  }

  private func load(forceRefresh: Bool) async {
    isLoading = true
    defer { isLoading = false }

    switch target {
    case .post(let context):
      postSnapshot = await service.fetchPostPreview(context: context, forceRefresh: forceRefresh)
    case .profile(let context):
      profileSnapshot = await service.fetchProfilePreview(context: context, forceRefresh: forceRefresh)
    }
  }
}

// MARK: - Read-Only Preview Cards

private struct LoggedOutPublicPostCard: View {
  let post: AppBskyFeedDefs.PostView
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let feedPost = post.record.decoded(AppBskyFeedPost.self)
    VStack(alignment: .leading, spacing: Space.md) {
      authorHeader(createdAt: feedPost?.createdAt.date)

      if let text = feedPost?.text, !text.isEmpty {
        Text(verbatim: text)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
      }

      if post.embed != nil {
        CatbirdBadge(
          Text("Includes embedded media or link", comment: "Read-only summary badge for post embed"),
          systemImage: "photo.on.rectangle",
          tone: .neutral
        )
      }

      CatbirdHairline()
      metricsFooter
    }
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .md)
  }

  private func authorHeader(createdAt: Date?) -> some View {
    HStack(alignment: .top, spacing: Space.md) {
      CatbirdAvatar(
        url: post.author.finalAvatarURL(),
        displayName: post.author.displayName,
        handle: post.author.handle.description,
        size: AvatarSize.md,
        did: post.author.did.didString(),
        labels: post.author.labels
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: post.author.displayName ?? post.author.handle.description)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Text(verbatim: "@\(post.author.handle.description)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }

      Spacer(minLength: Space.xs)

      if let createdAt {
        Text(createdAt, style: .relative)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
      }
    }
  }

  private var metricsFooter: some View {
    HStack(spacing: Space.lg) {
      metricLabel(systemImage: "bubble.left", count: post.replyCount ?? 0)
      metricLabel(systemImage: "arrow.2.squarepath", count: post.repostCount ?? 0)
      metricLabel(systemImage: "heart", count: post.likeCount ?? 0)
      Spacer(minLength: 0)
      Text("Read-only", comment: "Caption noting that logged-out preview has no interactive actions")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.tertiary))
    }
  }

  private func metricLabel(systemImage: String, count: Int) -> some View {
    HStack(spacing: Space.xs) {
      Image(systemName: systemImage)
        .catbirdSymbol(.inline)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
      Text(count, format: .number)
        .appFont(AppTextRole.caption.weight(.medium), monospacedDigits: true)
        .foregroundStyle(theme.text(.secondary))
    }
  }
}

private struct LoggedOutPublicProfileCard: View {
  let profile: AppBskyActorDefs.ProfileViewDetailed
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .center, spacing: Space.md) {
        CatbirdAvatar(
          url: profile.finalAvatarURL(),
          displayName: profile.displayName,
          handle: profile.handle.description,
          size: AvatarSize.lg,
          did: profile.did.didString(),
          labels: profile.labels
        )

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(verbatim: profile.displayName ?? profile.handle.description)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)

          Text(verbatim: "@\(profile.handle.description)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)
      }

      if let bio = profile.description, !bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text(verbatim: bio)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
      }

      CatbirdHairline()

      HStack(spacing: Space.lg) {
        statItem(value: profile.followersCount ?? 0, label: Text("Followers", comment: "Follower count"))
        statItem(value: profile.followsCount ?? 0, label: Text("Following", comment: "Following count"))
        statItem(value: profile.postsCount ?? 0, label: Text("Posts", comment: "Post count"))
        Spacer(minLength: 0)
      }
    }
    .padding(Space.lg)
    .catbirdCard(.panel, radius: .md)
  }

  private func statItem(value: Int, label: Text) -> some View {
    HStack(spacing: Space.xs) {
      Text(value, format: .number)
        .appFont(AppTextRole.subheadline.weight(.semibold), monospacedDigits: true)
        .foregroundStyle(theme.text(.primary))
      label
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
  }
}

private struct LoggedOutPreviewToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
