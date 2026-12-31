import Foundation
import Petrel

/// Catalog references are candidates only. Resolve them as the current viewer before
/// exposing text, media, follow choices or examples in an assistant response.
enum CommunityVisibility {
  struct Resolved: Sendable {
    static let empty = Resolved()
    var posts: [HydratedSamplePost] = []
    var postViews: [AppBskyFeedDefs.PostView] = []
    var people: [HydratedRecommendedProfile] = []
    var feeds: [HydratedFeedOption] = []
    var starterPacks: [HydratedStarterPackOption] = []
    var postsFailed = false
    var peopleFailed = false
    var feedsFailed = false
    var starterPacksFailed = false
    var rateLimited = false

    static let interrupted = Resolved(
      postsFailed: true, peopleFailed: true, feedsFailed: true, starterPacksFailed: true)

    func view(for sample: HydratedSamplePost) -> AppBskyFeedDefs.PostView? {
      postViews.first { $0.uri.uriString() == sample.uri && $0.author.did.didString() == sample.authorDID }
    }

    /// A quote embeds a copy of the deleted record. Remove its entire row and
    /// the matching native view, leaving the independently checked suggestions alone.
    @discardableResult
    mutating func removeDeletedExamples(_ deleted: Set<String>) -> Bool {
      guard !deleted.isEmpty else { return false }
      let count = posts.count + postViews.count
      if postViews.isEmpty {
        posts.removeAll { deleted.contains($0.uri) }
      } else {
        postViews.removeAll { view in
          if deleted.contains(view.uri.uriString()) { return true }
          guard let quote = PostModerationPresentation.quotedRecord(in: view) else { return false }
          return deleted.contains(quote.uri.uriString())
        }
        // Removing the last native view must never unlock an unpaired text fallback.
        let remaining = postViews
        posts.removeAll { post in
          !remaining.contains { $0.uri.uriString() == post.uri && $0.author.did.didString() == post.authorDID }
        }
      }
      return count != posts.count + postViews.count
    }

    func examples(
      rendersNativePosts: Bool, isHidden: (String) -> Bool
    ) -> [HydratedSamplePost] {
      // A compact text preview cannot display attachments. Filter before
      // counting authors so an empty row never displaces a readable example.
      CommunityVisibility.diverseExamples(
        posts.filter { sample in
          guard !isHidden(sample.uri) else { return false }
          if !postViews.isEmpty {
            guard let post = view(for: sample) else { return false }
            if let quote = PostModerationPresentation.quotedRecord(in: post), isHidden(quote.uri.uriString()) {
              return false
            }
            if rendersNativePosts { return true }
          }
          return !sample.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
    }
  }

  /// A view can hide its previous result synchronously when a viewer setting changes.
  /// These account-local inputs never leave the device.
  struct Revision: Hashable {
    let account: String
    let suspended: Bool
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let ageRevision: UInt64
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let policy: UInt64
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let loadingDefinitions: Bool
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let labelers: [String]?
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let muted: Set<String>
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let blocked: Set<String>
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let hidden: Set<String>
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let words: [MutedWord]?
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let languages: [String]
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let filterLanguage: Bool
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let hideGated: Bool
  }

  @MainActor
  static func revision(for state: AppState) -> Revision {
    let preferences = try? state.preferencesManager.confirmedFeedFilterPreferences()
    return Revision(
      account: state.userDID, suspended: state.isAccountSwitchSuspended || state.isTransitioningAccounts,
      ageRevision: state.ageAccess.revision,
      policy: state.moderationPolicy.generation,
      loadingDefinitions: state.isLoadingModerationDefinitions,
      labelers: state.preferencesManager.appliedAcceptLabelerDIDs,
      muted: state.graphManager.muteCache, blocked: state.graphManager.blockCache,
      hidden: state.postHidingManager.hiddenPosts, words: preferences?.mutedWords,
      languages: state.appSettings.contentLanguages,
      filterLanguage: state.appSettings.hideNonPreferredLanguages
        || state.feedFilterSettings.isFilterEnabled(name: "Filter by Language"),
      hideGated: state.feedFilterSettings.hideReplyGatedPosts)
  }

  static func validHandle(_ handle: String) -> Bool {
    !handle.isEmpty && handle != "handle.invalid" && (try? Handle(handleString: handle)) != nil
  }

  static func record(_ uri: ATProtocolURI, collection: String) -> Bool {
    !uri.isSpace && uri.collection == collection && uri.recordKey != nil && uri.authority.hasPrefix("did:")
  }
}

extension CommunityVisibility {
  struct Viewer {
    let account: String
    let settings: FeedTunerSettings
    let shadows: PostShadowManager?
    private let filter = ContentFilterService()

    init?(account: String, settings: FeedTunerSettings, shadows: PostShadowManager? = nil) {
      guard !account.isEmpty, settings.currentUserDid == account,
        settings.moderationPolicy.isConfirmed, settings.moderationPolicy.accountDID == account
      else { return nil }
      self.account = account
      self.settings = settings
      self.shadows = shadows
    }

    @MainActor
    init?(state: AppState) {
      guard !state.isAccountSwitchSuspended, !state.isLoadingModerationDefinitions,
        let preferences = try? state.preferencesManager.confirmedFeedFilterPreferences(),
        preferences.accountDID == state.userDID,
        state.preferencesManager.appliedAcceptLabelerDIDs
          == PreferencesManager.acceptLabelers(
            subscribedDIDs: preferences.labelers.map { $0.did.didString() },
            includeCatbirdSpamLabeler: state.preferencesManager.includeCatbirdSpamLabelerInHeader
          ).map({ $0.did.didString() })
      else { return nil }
      self.init(
        account: state.userDID,
        settings: state.makeFilterSettings(preferences: preferences, feedType: nil),
        shadows: state.postShadowManager)
    }

    /// A profile without signed-in relationship data cannot establish follow eligibility.
    func allows(
      _ subject: some ModerationAccountSubject, handle: String, viewer: AppBskyActorDefs.ViewerState?,
      nativeExampleAuthor: Bool = false
    ) -> Bool {
      guard let viewer, CommunityVisibility.validHandle(handle),
        nativeExampleAuthor || subject.moderationDID != account,
        !settings.mutedUsers.contains(subject.moderationDID),
        !settings.blockedUsers.contains(subject.moderationDID),
        !OnboardingHydrationMapper.hasBlockedLabels(subject.moderationLabels),
        DiscoverySuggestions.permitsDisplay(
          subject, viewer: viewer, account: account, policy: settings.moderationPolicy)
      else { return false }
      let content = settings.moderationPolicy.decide(profile: subject).ui(.contentList)
      return !content.filter && !content.blur
    }

    func profile(_ actor: AppBskyActorDefs.ProfileViewDetailed) -> HydratedRecommendedProfile? {
      guard allows(actor, handle: actor.handle.value, viewer: actor.viewer) else { return nil }
      return OnboardingHydrationMapper.mapProfileDetailed(actor, currentUserDID: account)
    }

    func post(
      _ post: AppBskyFeedDefs.PostView,
      quotes: [ATProtocolURI: AppBskyFeedDefs.PostView] = [:],
      rendersNativePosts: Bool = false
    ) -> HydratedSamplePost? {
      guard permits(post, nativeExampleAuthor: rendersNativePosts) else { return nil }
      switch post.embed {
      case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView:
        // A deleted, detached or blocked record cannot be shown. Re-read quote viewer
        // state independently and require the embedded snapshot to match its revision.
        guard post.author.viewer?.mutedOnlyQuoteposts != true,
          let quoted = PostModerationPresentation.quotedRecord(in: post),
          let current = quotes[quoted.uri], current.cid == quoted.cid,
          current.author.did == quoted.author.did, permits(current),
          !OnboardingHydrationMapper.isViewerBlockedOrMuted(quoted.author.viewer),
          !OnboardingHydrationMapper.hasBlockedLabels(quoted.labels),
          !OnboardingHydrationMapper.hasBlockedLabels(quoted.author.labels)
        else { return nil }
        switch current.embed {
        case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView: return nil
        default: break
        }
        let presentation = PostModerationPresentation.make(quoted: quoted, policy: settings.moderationPolicy)
        guard !presentation.body.filter, !presentation.concealsBody,
          !presentation.concealsAvatar, !presentation.concealsMedia
        else { return nil }
      default: break
      }
      return OnboardingHydrationMapper.mapVisiblePost(
        post, nativeMediaAvailable: rendersNativePosts && hasNativeMedia(post))
    }

    /// EnhancedFeedPost renders video playlists and galleries directly. Compact
    /// text-only callers still require text or a thumbnail they can display.
    private func hasNativeMedia(_ post: AppBskyFeedDefs.PostView) -> Bool {
      func hasImage(_ gallery: AppBskyEmbedGallery.View) -> Bool {
        gallery.items.contains { item in
          guard case .appBskyEmbedGalleryViewImage(let image) = item else { return false }
          return StandardSiteCard.webURL(image.thumbnail) != nil && StandardSiteCard.webURL(image.fullsize) != nil
        }
      }
      switch post.embed {
      case .appBskyEmbedVideoView(let video): return StandardSiteCard.webURL(video.playlist) != nil
      case .appBskyEmbedGalleryView(let gallery): return hasImage(gallery)
      case .appBskyEmbedRecordWithMediaView(let record):
        switch record.media {
        case .appBskyEmbedVideoView(let video): return StandardSiteCard.webURL(video.playlist) != nil
        case .appBskyEmbedGalleryView(let gallery): return hasImage(gallery)
        default: return false
        }
      default: return false
      }
    }

    private func matchesPostFilters(_ post: AppBskyFeedDefs.PostView) -> Bool {
      guard filter.shouldShowPostView(post, settings: settings) else { return false }
      // The ordinary feed exempts the reader's own posts from two feed filters.
      // A recommended example should still respect both choices.
      guard post.uri.authority == account else { return true }
      if settings.hideReplyGatedPosts && post.viewer?.replyDisabled == true { return false }
      return !settings.hideBlockedEmbeds
        || !ContentFilterService.containsBlockedEmbed(post, blockedUsers: settings.blockedUsers)
    }

    private func permits(_ post: AppBskyFeedDefs.PostView, nativeExampleAuthor: Bool = false) -> Bool {
      let uri = post.uri
      guard CommunityVisibility.record(uri, collection: "app.bsky.feed.post"),
        uri.authority == post.author.did.didString(),
        !settings.hiddenPosts.contains(uri.uriString()),
        shadows?.getShadow(forUri: uri.uriString())?.isDeleted != true,
        allows(
          post.author, handle: post.author.handle.value, viewer: post.author.viewer,
          nativeExampleAuthor: nativeExampleAuthor),
        !OnboardingHydrationMapper.hasBlockedLabels(post.labels),
        post.record.decoded(AppBskyFeedPost.self) != nil,
        matchesPostFilters(post)
      else { return false }
      switch post.embed {
      case .appBskyEmbedExternalView(let link):
        guard permits(link.external) else { return false }
      case .appBskyEmbedRecordWithMediaView(let embedded):
        switch embedded.media {
        case .appBskyEmbedExternalView(let link):
          guard permits(link.external) else { return false }
        case .unexpected: return false
        default: break
        }
      case .unexpected: return false
      default: break
      }
      let presentation = PostModerationPresentation.make(post: post, policy: settings.moderationPolicy)
      return !presentation.isFilteredFromList && !presentation.concealsBody
        && !presentation.concealsMedia && !presentation.concealsAvatar
    }

    private func permits(_ link: AppBskyEmbedExternal.ViewExternal) -> Bool {
      guard !OnboardingHydrationMapper.hasBlockedLabels(link.labels),
        ExternalEmbedSystemLabelVisibility.resolve(link.labels) == .show
      else { return false }
      return (link.associatedProfiles ?? []).allSatisfy {
        allows($0, handle: $0.handle.value, viewer: $0.viewer)
      }
    }

    func feed(_ feed: AppBskyFeedDefs.GeneratorView, title: String) -> HydratedFeedOption? {
      let name = feed.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, CommunityVisibility.record(feed.uri, collection: "app.bsky.feed.generator"),
        feed.uri.authority == feed.creator.did.didString(),
        allows(feed.creator, handle: feed.creator.handle.value, viewer: feed.creator.viewer),
        !OnboardingHydrationMapper.hasBlockedLabels(feed.labels)
      else { return nil }
      let decision = ModerationSubjects.decideCollection(
        labels: feed.labels, creator: feed.creator, options: settings.moderationPolicy.options())
      let list = decision.ui(.contentList)
      guard !list.filter, !list.blur, !decision.ui(.contentMedia).blur else { return nil }
      return HydratedFeedOption(
        uri: feed.uri.uriString(), displayName: name, creatorHandle: feed.creator.handle.value,
        description: (feed.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
        avatarURL: feed.avatar.flatMap { URL(string: $0.uriString()) },
        likeCount: feed.likeCount ?? 0, communityTitle: title)
    }

    func starterPack(_ pack: AppBskyGraphDefs.StarterPackView, title: String) -> HydratedStarterPackOption? {
      guard CommunityVisibility.record(pack.uri, collection: "app.bsky.graph.starterpack"),
        pack.uri.authority == pack.creator.did.didString(),
        allows(pack.creator, handle: pack.creator.handle.value, viewer: pack.creator.viewer),
        let record = pack.record.decoded(AppBskyGraphStarterpack.self),
        pack.list?.uri == record.list, pack.list?.viewer != nil,
        !DiscoverySuggestions.visiblePacks([pack], account: account, policy: settings.moderationPolicy).isEmpty
      else { return nil }
      let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return nil }
      return HydratedStarterPackOption(
        uri: pack.uri.uriString(), name: name, creatorHandle: pack.creator.handle.value,
        joinedAllTimeCount: pack.joinedAllTimeCount ?? 0, communityTitle: title)
    }
  }
}
