import Petrel
import SwiftUI

/// A list view displaying an activity batch of posts from subscribed accounts
struct NotificationsActivityListView: View {
  let postURIs: [ATProtocolURI]
  @Binding var path: CatbirdNavigationPath
  let initialAuthor: AppBskyActorDefs.ProfileViewBasic?

  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.catbirdTheme) private var theme

  @State private var posts: [AppBskyFeedDefs.PostView] = []
  @State private var isLoading = true
  @State private var errorMessage: String?
  @State private var hasLoaded = false

  init(
    postURIs: [ATProtocolURI],
    path: Binding<CatbirdNavigationPath>,
    author: AppBskyActorDefs.ProfileViewBasic? = nil
  ) {
    self.postURIs = postURIs
    self._path = path
    self.initialAuthor = author
  }

  private var resolvedAuthor: AppBskyActorDefs.ProfileViewBasic? {
    initialAuthor ?? posts.first?.author
  }

  private var resolvedAuthorDID: String? {
    if let author = resolvedAuthor {
      return author.did.didString()
    }
    if let authority = postURIs.first?.authority, authority.hasPrefix("did:") {
      return authority
    }
    return nil
  }

  private var subscribedEntry: ActivitySubscriptionService.SubscriptionEntry? {
    guard let did = resolvedAuthorDID else { return nil }
    return appState.activitySubscriptionService.subscriptions.first { $0.id == did }
  }

  private var resolvedAuthorTitle: String {
    if let author = resolvedAuthor {
      let trimmed = author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
      if let trimmed, !trimmed.isEmpty { return trimmed }
      return "@\(author.handle.description)"
    }
    if let entry = subscribedEntry {
      return entry.profile.displayNameOrHandle
    }
    return String(localized: "Activity Alerts", comment: "Navigation title fallback for subscribed author's posts")
  }

  private var currentSubscription: AppBskyNotificationDefs.ActivitySubscription? {
    guard let did = resolvedAuthorDID else { return nil }
    return appState.activitySubscriptionService.subscription(for: did)
      ?? subscribedEntry?.subscription
  }

  private var hasActiveAlert: Bool {
    guard let sub = currentSubscription else { return false }
    return sub.post || sub.reply
  }

  var body: some View {
    Group {
      if isLoading && posts.isEmpty {
        ProgressView()
          .padding()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let errorMessage = errorMessage {
        VStack(spacing: 12) {
          Text(errorMessage)
            .appBody()
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal)

          Button("Retry") {
            Task { await loadPosts() }
          }
          .buttonStyle(.catbird(.tonal, size: .md))
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if posts.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "bell.slash")
            .appFont(AppTextRole.largeTitle)
            .foregroundStyle(.secondary)
          Text("No posts here")
            .appFont(AppTextRole.headline)
            .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        PostListCollectionView(
          posts: posts,
          onRefresh: { await loadPosts() },
          appState: appState,
          accessibilityIdentifier: "notifications.activity.posts"
        ) { post in
          VStack(spacing: 0) {
            EnhancedFeedPost(
              feedViewPost: AppBskyFeedDefs.FeedViewPost(post: post),
              path: $path
            )

            Rectangle()
              .fill(Color.separator)
              .frame(height: 0.5)
          }
        }
      }
    }
    .background(
      Color.primaryBackground(
        themeManager: appState.themeManager,
        currentScheme: colorScheme
      )
    )
    .navigationTitle(resolvedAuthorTitle)
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      if let did = resolvedAuthorDID {
        ToolbarItem(placement: .primaryAction) {
          alertOptionsMenu(for: did)
        }
      }
    }
    .task {
      if appState.activitySubscriptionService.subscriptions.isEmpty,
         !appState.activitySubscriptionService.isLoading {
        Task { await appState.activitySubscriptionService.refreshSubscriptions() }
      }
      guard !hasLoaded else { return }
      await loadPosts()
    }
    .refreshable {
      await loadPosts()
    }
  }

  private func alertOptionsMenu(for did: String) -> some View {
    let sub = currentSubscription
    let isPostsOnly = sub?.post == true && sub?.reply == false
    let isRepliesOnly = sub?.post == false && sub?.reply == true
    let isPostsAndReplies = sub?.post == true && sub?.reply == true

    return Menu {
      Button {
        path.append(NavigationDestination.profile(did))
      } label: {
        Label("View Profile", systemImage: "person.crop.circle")
      }

      Divider()

      Button {
        updateAlert(for: did, posts: true, replies: false)
      } label: {
        Label("Posts Only", systemImage: isPostsOnly ? "checkmark" : "bell")
      }

      Button {
        updateAlert(for: did, posts: false, replies: true)
      } label: {
        Label("Replies Only", systemImage: isRepliesOnly ? "checkmark" : "arrowshape.turn.up.left")
      }

      Button {
        updateAlert(for: did, posts: true, replies: true)
      } label: {
        Label("Posts & Replies", systemImage: isPostsAndReplies ? "checkmark" : "bubble.left.and.bubble.right")
      }

      if hasActiveAlert {
        Divider()
        Button(role: .destructive) {
          updateAlert(for: did, posts: false, replies: false)
        } label: {
          Label("Turn Off Alerts", systemImage: "bell.slash")
        }
      }
    } label: {
      if appState.activitySubscriptionService.isUpdating(did: did) {
        ProgressView()
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      } else {
        Image(systemName: hasActiveAlert ? "bell.badge.fill" : "bell")
          .foregroundStyle(hasActiveAlert ? theme.accentChrome : theme.text(.primary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      }
    }
    .accessibilityLabel(
      Text(
        "Activity alerts for \(resolvedAuthorTitle)",
        comment: "Accessibility label for quick alert options menu on activity alerts list"
      )
    )
  }

  private func updateAlert(for did: String, posts: Bool, replies: Bool) {
    Task { @MainActor in
      do {
        try await appState.activitySubscriptionService.setSubscription(for: did, posts: posts, replies: replies)
        let message: String
        switch (posts, replies) {
        case (true, true):
          message = String(localized: "Alerts set to posts and replies", comment: "Toast after updating activity alerts")
        case (true, false):
          message = String(localized: "Alerts set to posts only", comment: "Toast after updating activity alerts")
        case (false, true):
          message = String(localized: "Alerts set to replies only", comment: "Toast after updating activity alerts")
        case (false, false):
          message = String(localized: "Activity alerts turned off", comment: "Toast after disabling activity alerts")
        }
        appState.toastManager.show(ToastItem(message: message, icon: posts || replies ? "bell.badge.fill" : "bell.slash"))
      } catch {
        appState.toastManager.show(
          ToastItem(
            message: UserFacingError.message(for: error, action: "update activity alerts")
              ?? String(localized: "Couldn’t update activity alerts. Try again.", comment: "Error toast when updating activity alerts fails"),
            icon: "exclamationmark.triangle.fill"
          )
        )
      }
    }
  }

  private func loadPosts() async {
    guard !postURIs.isEmpty else {
      posts = []
      isLoading = false
      return
    }

    let client = appState.client

    isLoading = true
    errorMessage = nil

    do {
      let (responseCode, output) = try await client.app.bsky.feed.getPosts(
        input: .init(uris: postURIs)
      )

      guard (200 ... 299).contains(responseCode), let fetchedPosts = output?.posts else {
        errorMessage = String(
          localized: "Couldn’t load these posts. Try again.",
          comment: "Error message when activity subscription posts fail to load"
        )
        isLoading = false
        return
      }

      // Build dictionary for fast lookup
      var postMap: [ATProtocolURI: AppBskyFeedDefs.PostView] = [:]
      for post in fetchedPosts {
        postMap[post.uri] = post
      }

      // Restore requested newest-first order and filter out deleted/missing posts
      posts = postURIs.compactMap { postMap[$0] }
      hasLoaded = true
      isLoading = false
    } catch {
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "load these posts",
          comment: "Action phrase interpolated into an error message when activity subscription posts fail to load"
        )
      )
      isLoading = false
    }
  }
}
