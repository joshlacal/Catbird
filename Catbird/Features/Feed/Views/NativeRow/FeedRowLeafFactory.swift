#if os(iOS)
  import Petrel
  import SwiftUI

  // MARK: - Feed Row Leaf Factory

  /// Builds the SwiftUI views that stand in feed rows, with the environment the same views get on the
  /// app's SwiftUI screens.
  @MainActor
  struct FeedRowLeafFactory {
    let appState: AppState
    let sceneContext: SceneNavigationContext
    let navigationPath: Binding<CatbirdNavigationPath>
    let feedInteractionTarget: FeedInteractionTarget?
    let viewportSize: CGSize?
    let scenePhase: ScenePhase
    /// The feed item the views stand in.
    let rowID: String

    // MARK: - In Place of a Post

    func collapsedCard(
      ruleID: String, author: AppBskyActorDefs.ProfileViewBasic, onShow: @escaping () -> Void
    ) -> AnyView {
      wrapped(
        SmartFilterCollapsedCard(
          ruleID: ruleID, authorName: SmartFilterCollapsedCard.authorName(for: author), onReveal: onShow))
    }

    func hiddenPost(_ moderation: PostModerationPresentation, onShow: @escaping () -> Void) -> AnyView {
      wrapped(ModerationHiddenPostRow(presentation: moderation, onReveal: onShow))
    }

    func revealedPostBar(_ moderation: PostModerationPresentation, onHide: @escaping () -> Void) -> AnyView {
      wrapped(ModerationRevealedPostBar(presentation: moderation, onHide: onHide))
    }

    func card(
      _ card: FeedRowPreparedExtras.Card, post: AppBskyFeedDefs.PostView
    ) -> AnyView {
      switch card {
      case .blocked(let blocked): wrapped(blockedCard(blocked))
      case .unreadable: wrapped(PostNotFoundView(uri: post.uri, reason: .parseError, path: navigationPath))
      }
    }

    private func blockedCard(_ blocked: AppBskyFeedDefs.BlockedPost) -> some View {
      BlockedContentCard(
        relationship: BlockRelationship(blockedPost: blocked), authorDid: blocked.author.did.didString(),
        postUri: blocked.uri, variant: .feed, path: navigationPath)
    }

    // MARK: - Above the Parent Post

    func hiddenPosts(count: Int, root: AppBskyFeedDefs.PostView?) -> AnyView {
      wrapped(
        ThreadSeparatorView(hiddenPostCount: count) {
          guard let root else { return }
          ThreadManager.storePrefillPost(root, userDID: appState.userDID)
          navigationPath.wrappedValue.append(NavigationDestination.post(root.uri))
        })
    }

    func unavailableParent(
      _ parent: FeedRowPreparedEarlier.Unavailable
    ) -> AnyView {
      switch parent {
      case .notFound(let uri):
        wrapped(
          PostNotFoundView(uri: uri, reason: .notFound, path: navigationPath)
            .padding(.vertical, Space.xs))
      case .blocked(let blocked):
        wrapped(blockedCard(blocked).padding(.top, Space.xs))
      case .unknown:
        wrapped(
          Text("Post unavailable")
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, Space.xs))
      }
    }

    // MARK: - In a Post

    func topic(_ topic: String) -> AnyView {
      wrapped(
        PostTopicBreadcrumb(topic: topic) {
          navigationPath.wrappedValue.append(NavigationDestination.topic(topic))
        }
        .frame(maxWidth: .infinity, alignment: .leading))
    }

    func gateBar(_ moderation: ModerationUI, isRevealed: Bool, onToggle: @escaping () -> Void) -> AnyView {
      wrapped(ModerationContentGateBar(moderation: moderation, isRevealed: isRevealed, onToggle: onToggle))
    }

    func labels(_ causes: [ModerationCause]) -> AnyView {
      wrapped(ContentLabelView(causes: causes))
    }

    /// The post's embed as the other screens draw it, with its own moderation gates.
    func embed(of post: AppBskyFeedDefs.PostView, media: ModerationUI, createdAt: Date) -> AnyView {
      guard let embed = post.embed else { return AnyView(EmptyView()) }
      return wrapped(
        PostEmbed(
          embed: embed, mediaModeration: media, path: navigationPath, visibilityContext: .public,
          authorDID: post.author.did, parentRecord: post.record
        )
        .environment(\.postID, "\(rowID)-\(post.uri.uriString())\(post.cid.string)")
        .environment(\.moderationRevealSubject, post.uri.uriString())
        .environment(\.videoAutoplayPostDate, createdAt))
    }

    func player(
      for external: NativeFeedRowEmbedContent.ExternalContent, type: ExternalMediaType,
      onCollapse: @escaping () -> Void
    ) -> AnyView {
      wrapped(
        ExternalMediaPlayerCard(
          url: external.url, embedType: type, title: external.title,
          onOpen: { _ = sceneContext.urlHandler.handle(external.url) }, onCollapse: onCollapse))
    }

    func failedGif(url: URL, onRetry: @escaping () -> Void) -> AnyView {
      wrapped(
        GifLoadFailedCard(
          error: String(
            localized: "Unable to load MP4 version", comment: "Error when loading the MP4 video version of a GIF fails"),
          onRetry: onRetry, onOpenLink: { _ = sceneContext.urlHandler.handle(url) }))
    }

    // MARK: - Environment

    private func wrapped(_ content: some View) -> AnyView {
      AnyView(
        content
          .environment(\.feedPostID, rowID)
          .trackingModerationPolicy(of: appState)
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
          .environment(\.fontManager, appState.fontManager)
          .environment(\.feedInteractionTarget, feedInteractionTarget)
          .environment(\.containerViewportSize, viewportSize)
          .environment(\.scenePhase, scenePhase))
    }
  }
#endif
