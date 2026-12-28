import Foundation
import OSLog
import Petrel
import PetrelCatbird

// MARK: - Domain Value Types

public enum OnboardingMacroCategory: String, CaseIterable, Identifiable, Sendable {
  case all
  case citiesCraftFood = "cities_craft_food"
  case filmTVAnime = "film_tv_anime"
  case scienceNature = "science_nature"
  case artsIllustration = "arts_illustration"
  case booksWritingComics = "books_writing_comics"
  case softwareAITech = "software_ai_tech"
  case gamesInteractive = "games_interactive"
  case musicAudio = "music_audio"
  case sportsMotorsport = "sports_motorsport"
  case queerFandomHangout = "queer_fandom_hangout"
  case newsCivicsHistory = "news_civics_history"
  case worldLanguages = "world_languages"

  public var id: String { rawValue }

  public var queryValue: String? {
    self == .all ? nil : rawValue
  }

  public var title: String {
    switch self {
    case .all: String(localized: "All", comment: "Onboarding filter chip showing all community scenes.")
    case .citiesCraftFood: String(localized: "Home & Craft", comment: "Onboarding macro category title.")
    case .filmTVAnime: String(localized: "Film & TV", comment: "Onboarding macro category title.")
    case .scienceNature: String(localized: "Science & Nature", comment: "Onboarding macro category title.")
    case .artsIllustration: String(localized: "Art & Photo", comment: "Onboarding macro category title.")
    case .booksWritingComics: String(localized: "Books & Comics", comment: "Onboarding macro category title.")
    case .softwareAITech: String(localized: "Tech & Code", comment: "Onboarding macro category title.")
    case .gamesInteractive: String(localized: "Games & Play", comment: "Onboarding macro category title.")
    case .musicAudio: String(localized: "Music & Sound", comment: "Onboarding macro category title.")
    case .sportsMotorsport: String(localized: "Sports", comment: "Onboarding macro category title.")
    case .queerFandomHangout: String(localized: "Fandom & Hangout", comment: "Onboarding macro category title.")
    case .newsCivicsHistory: String(localized: "News & History", comment: "Onboarding macro category title.")
    case .worldLanguages: String(localized: "Global Scenes", comment: "Onboarding macro category title.")
    }
  }

  public var symbolName: String {
    switch self {
    case .all: "sparkles"
    case .citiesCraftFood: "house.fill"
    case .filmTVAnime: "film.stack.fill"
    case .scienceNature: "leaf.fill"
    case .artsIllustration: "paintbrush.pointed.fill"
    case .booksWritingComics: "book.pages.fill"
    case .softwareAITech: "chevron.left.forwardslash.chevron.right"
    case .gamesInteractive: "gamecontroller.fill"
    case .musicAudio: "music.quarternote.3"
    case .sportsMotorsport: "figure.run"
    case .queerFandomHangout: "sparkles.tv.fill"
    case .newsCivicsHistory: "newspaper.fill"
    case .worldLanguages: "globe.americas.fill"
    }
  }
}

public enum CommunityRole: String, CaseIterable, Identifiable, Hashable, Sendable {
  case anchorCreator = "anchor_creator"
  case visualMaker = "visual_maker"
  case conversationalist = "conversationalist"
  case sceneCurator = "scene_curator"
  case projectOrStudio = "project_or_studio"

  public var id: String { rawValue }

  public init(rawRole: String?) {
    switch rawRole?.lowercased() {
    case "anchor_creator", "anchor":
      self = .anchorCreator
    case "visual_maker", "maker":
      self = .visualMaker
    case "conversationalist":
      self = .conversationalist
    case "scene_curator", "curator", "curator_scout":
      self = .sceneCurator
    case "project_or_studio", "wildcard", "bridge":
      self = .projectOrStudio
    default:
      self = .anchorCreator
    }
  }

  public var displayTitle: String {
    switch self {
    case .anchorCreator: String(localized: "Widely Followed", comment: "Onboarding community role section title.")
    case .visualMaker: String(localized: "Regular Poster", comment: "Onboarding community role section title.")
    case .conversationalist: String(localized: "Active in Replies", comment: "Onboarding community role section title.")
    case .sceneCurator: String(localized: "Link & Repost Sharer", comment: "Onboarding community role section title.")
    case .projectOrStudio: String(localized: "Project / Group", comment: "Onboarding community role section title.")
    }
  }

  public var badgeTitle: String {
    switch self {
    case .anchorCreator: String(localized: "Widely Followed", comment: "Short badge label for widely followed role.")
    case .visualMaker: String(localized: "Regular Poster", comment: "Short badge label for regular poster role.")
    case .conversationalist: String(localized: "Active in Replies", comment: "Short badge label for active in replies role.")
    case .sceneCurator: String(localized: "Link & Repost Sharer", comment: "Short badge label for link and repost sharer role.")
    case .projectOrStudio: String(localized: "Project / Group", comment: "Short badge label for project or group role.")
    }
  }

  public var subtitle: String {
    switch self {
    case .anchorCreator:
      String(localized: "Followed by many accounts in this group", comment: "Onboarding community role description.")
    case .visualMaker:
      String(localized: "Posts original text, photos, or links", comment: "Onboarding community role description.")
    case .conversationalist:
      String(localized: "Frequently replies and joins threads", comment: "Onboarding community role description.")
    case .sceneCurator:
      String(localized: "Frequently shares links and reposts (can mute reposts)", comment: "Onboarding community role description.")
    case .projectOrStudio:
      String(localized: "Project, publication, or group account", comment: "Onboarding community role description.")
    }
  }

  public var symbolName: String {
    switch self {
    case .anchorCreator: "shield.checkered"
    case .visualMaker: "hammer.fill"
    case .conversationalist: "bubble.left.and.bubble.right.fill"
    case .sceneCurator: "safari.fill"
    case .projectOrStudio: "building.columns.fill"
    }
  }
}

public struct HydratedSamplePost: Identifiable, Hashable, Sendable {
  public let id: String
  public let uri: String
  public let authorDID: String
  public let authorHandle: String
  public let authorDisplayName: String
  public let authorAvatarURL: URL?
  public let text: String
  public let createdAt: Date?
  public let likeCount: Int
  public let repostCount: Int
  public let replyCount: Int
  public let imageThumbURLs: [URL]
  public let communityId: Int?
  public let communityTitle: String?
  public let authorRole: CommunityRole?

  public init(
    uri: String,
    authorDID: String,
    authorHandle: String,
    authorDisplayName: String,
    authorAvatarURL: URL? = nil,
    text: String,
    createdAt: Date? = nil,
    likeCount: Int = 0,
    repostCount: Int = 0,
    replyCount: Int = 0,
    imageThumbURLs: [URL] = [],
    communityId: Int? = nil,
    communityTitle: String? = nil,
    authorRole: CommunityRole? = nil
  ) {
    self.id = uri
    self.uri = uri
    self.authorDID = authorDID
    self.authorHandle = authorHandle
    self.authorDisplayName = authorDisplayName
    self.authorAvatarURL = authorAvatarURL
    self.text = text
    self.createdAt = createdAt
    self.likeCount = likeCount
    self.repostCount = repostCount
    self.replyCount = replyCount
    self.imageThumbURLs = imageThumbURLs
    self.communityId = communityId
    self.communityTitle = communityTitle
    self.authorRole = authorRole
  }

  public func withAttribution(
    communityId: Int?,
    communityTitle: String?,
    authorRole: CommunityRole?
  ) -> HydratedSamplePost {
    HydratedSamplePost(
      uri: uri,
      authorDID: authorDID,
      authorHandle: authorHandle,
      authorDisplayName: authorDisplayName,
      authorAvatarURL: authorAvatarURL,
      text: text,
      createdAt: createdAt,
      likeCount: likeCount,
      repostCount: repostCount,
      replyCount: replyCount,
      imageThumbURLs: imageThumbURLs,
      communityId: communityId ?? self.communityId,
      communityTitle: communityTitle ?? self.communityTitle,
      authorRole: authorRole ?? self.authorRole
    )
  }
}

public struct HydratedRecommendedProfile: Identifiable, Hashable, Sendable {
  public let id: String
  public let did: String
  public let handle: String
  public let displayName: String
  public let bio: String
  public let avatarURL: URL?
  public let followersCount: Int?
  public let alreadyFollowing: Bool
  public let isBlockedOrMuted: Bool

  public init(
    did: String,
    handle: String,
    displayName: String,
    bio: String,
    avatarURL: URL? = nil,
    followersCount: Int? = nil,
    alreadyFollowing: Bool = false,
    isBlockedOrMuted: Bool = false
  ) {
    self.id = did
    self.did = did
    self.handle = handle
    self.displayName = displayName
    self.bio = bio
    self.avatarURL = avatarURL
    self.followersCount = followersCount
    self.alreadyFollowing = alreadyFollowing
    self.isBlockedOrMuted = isBlockedOrMuted
  }
}

public struct HydratedFeedOption: Identifiable, Hashable, Sendable {
  public let id: String
  public let uri: String
  public let displayName: String
  public let creatorHandle: String
  public let description: String
  public let avatarURL: URL?
  public let likeCount: Int
  public let communityTitle: String

  public init(
    uri: String,
    displayName: String,
    creatorHandle: String,
    description: String,
    avatarURL: URL? = nil,
    likeCount: Int = 0,
    communityTitle: String
  ) {
    self.id = uri
    self.uri = uri
    self.displayName = displayName
    self.creatorHandle = creatorHandle
    self.description = description
    self.avatarURL = avatarURL
    self.likeCount = likeCount
    self.communityTitle = communityTitle
  }
}

public struct HydratedStarterPackOption: Identifiable, Hashable, Sendable {
  public let id: String
  public let uri: String
  public let name: String
  public let creatorHandle: String
  public let joinedAllTimeCount: Int
  public let communityTitle: String

  public init(
    uri: String,
    name: String,
    creatorHandle: String,
    joinedAllTimeCount: Int = 0,
    communityTitle: String
  ) {
    self.id = uri
    self.uri = uri
    self.name = name
    self.creatorHandle = creatorHandle
    self.joinedAllTimeCount = joinedAllTimeCount
    self.communityTitle = communityTitle
  }
}

public struct OnboardingCommitReceipt: Equatable, Sendable {
  public let followedCount: Int
  public let batchCount: Int
  public let originalsOnlyCount: Int
  public let pinnedFeedsCount: Int

  public init(
    followedCount: Int,
    batchCount: Int,
    originalsOnlyCount: Int,
    pinnedFeedsCount: Int
  ) {
    self.followedCount = followedCount
    self.batchCount = batchCount
    self.originalsOnlyCount = originalsOnlyCount
    self.pinnedFeedsCount = pinnedFeedsCount
  }
}

struct ClusterTrendNotFoundError: UserFacingLocalizedError {
  var errorDescription: String? {
    String(localized: "This trend is no longer available. Go back to see current trends.")
  }
}

public enum CatbirdIntelligenceError: LocalizedError, Equatable, Sendable {
  case clientUnavailable
  case serviceUnavailable
  case invalidResponse(Int)
  case commitFailed(String)

  public var errorDescription: String? {
    switch self {
    case .clientUnavailable:
      String(localized: "Sign in to load community recommendations.", comment: "Error shown when scene recommendations require an active signed-in session.")
    case .serviceUnavailable:
      String(localized: "Scene recommendations are temporarily unavailable.", comment: "Error shown when the community intelligence service returns 502/503.")
    case .invalidResponse(let code):
      String(localized: "Couldn’t load community intelligence (HTTP \(code)).", comment: "Error shown when community intelligence returns an unexpected HTTP status code.")
    case .commitFailed(let reason):
      reason
    }
  }
}

public struct PostAttributionMetadata: Sendable {
  public let communityId: Int?
  public let communityTitle: String?
  public let authorRole: CommunityRole?

  public init(communityId: Int? = nil, communityTitle: String? = nil, authorRole: CommunityRole? = nil) {
    self.communityId = communityId
    self.communityTitle = communityTitle
    self.authorRole = authorRole
  }
}

// MARK: - Service Protocol

public protocol CatbirdIntelligenceServicing: Sendable {
  func fetchSeedFollowDIDs(limit: Int) async -> [String]
  func getCatalog(
    seedFollowDIDs: [String],
    query: String?,
    macroCategory: String?,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output
  func listCommunities(
    query: String?,
    macroCategory: String?,
    sceneSlug: String?,
    limit: Int,
    cursor: String?
  ) async throws -> BlueCatbirdIntelListCommunities.Output
  func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output
  func getClusterTrends(
    communityIds: [Int]?,
    sceneSlug: String?,
    scope: String,
    dedup: Bool,
    excludePolitical: Bool,
    includePosts: Bool,
    limit: Int,
    cursor: String?
  ) async throws -> ClusterTrendsOutput
  func getClusterTrendFeed(
    trendId: String,
    limit: Int,
    cursor: String?
  ) async throws -> ClusterTrendFeedOutput
  func getSpamLabels(dids: [String]) async -> [String: [ComAtprotoLabelDefs.Label]]
  func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String],
    maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output
  func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output
  func solveBundle(
    input: BlueCatbirdOnboardingSolveBundle.Input
  ) async throws -> BlueCatbirdOnboardingSolveBundle.Output
  func hydratePosts(
    uris: [ATProtocolURI],
    attributionByURI: [String: PostAttributionMetadata]
  ) async -> [HydratedSamplePost]
  func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile]
  func hydrateFeeds(recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]) async -> [HydratedFeedOption]
  func hydrateStarterPacks(recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]) async -> [HydratedStarterPackOption]
  func fetchSuggestedTopics(limit: Int) async -> [String]
  func searchPopularFeeds(query: String, limit: Int) async -> [HydratedFeedOption]
  @MainActor
  func commitLineup(
    followDIDs: [String],
    originalsOnlyDIDs: Set<String>,
    pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt
}

/// Setup needs the lookup status as well as the eligible records. A single
/// resolution keeps people, feeds and samples on the same viewer revision.
protocol CommunitySetupResolving: CatbirdIntelligenceServicing {
  @MainActor
  func resolveCommunity(_ request: CommunityVisibility.Request) async -> CommunityVisibility.Resolved
}

extension LiveCatbirdIntelligenceService: CommunitySetupResolving {}

extension CatbirdIntelligenceServicing {
  @MainActor
  func hydrateSetup(
    _ request: CommunityVisibility.Request, attributionByURI: [String: PostAttributionMetadata] = [:]
  ) async -> CommunityVisibility.Resolved {
    guard !Task.isCancelled else { return .interrupted }
    guard !request.people.isEmpty || !request.feeds.isEmpty || !request.posts.isEmpty else { return .empty }
    if let resolver = self as? any CommunitySetupResolving {
      var result = await resolver.resolveCommunity(request)
      result.posts = attributedPosts(result.posts, attributionByURI)
      return result
    }
    #if DEBUG
      // Offline fixtures supply already-hydrated values. A public-only lookup
      // cannot attest to the current viewer's eligibility.
      guard !(self is UnavailableCatbirdIntelligenceService),
        !(self is LoopbackShowcaseIntelligenceService)
      else { return .interrupted }
      async let profiles = request.people.isEmpty ? [:] : hydrateProfiles(dids: request.people)
      async let feeds = request.feeds.isEmpty ? [] : hydrateFeeds(recommended: request.feeds)
      async let posts =
        request.posts.isEmpty ? [] : hydratePosts(uris: request.posts, attributionByURI: attributionByURI)
      let byDID = await profiles
      let people = CommunityVisibility.unique(request.people).compactMap { did in
        let profile = byDID[did.didString()]
        return profile?.did == did.didString() ? profile : nil
      }
      return await .init(posts: posts, people: people, feeds: feeds)
    #else
      return .interrupted
    #endif
  }

  fileprivate func attributedPosts(
    _ posts: [HydratedSamplePost], _ attributionByURI: [String: PostAttributionMetadata]
  ) -> [HydratedSamplePost] {
    posts.map { post in
      guard let attribution = attributionByURI[post.uri] else { return post }
      return post.withAttribution(
        communityId: attribution.communityId, communityTitle: attribution.communityTitle,
        authorRole: attribution.authorRole)
    }
  }

  func getLocalizedClusterTrends() async throws -> ClusterTrendsOutput {
    try await getClusterTrends(
      communityIds: nil, sceneSlug: nil, scope: "auto", dedup: true,
      excludePolitical: true, includePosts: true, limit: 15, cursor: nil
    ).validatedForActiveViewer()
  }
}

extension ClusterTrendsOutput {
  func validatedForActiveViewer() throws -> Self {
    guard unauthenticated != true else { throw CatbirdIntelligenceError.clientUnavailable }
    return self
  }
}

extension CatbirdIntelligenceServicing {
  public func getClusterTrends(
    communityIds: [Int]? = nil,
    sceneSlug: String? = nil,
    scope: String = "auto",
    dedup: Bool = true,
    excludePolitical: Bool = true,
    includePosts: Bool = true,
    limit: Int = 15,
    cursor: String? = nil
  ) async throws -> ClusterTrendsOutput {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  public func getClusterTrendFeed(
    trendId: String,
    limit: Int = 30,
    cursor: String? = nil
  ) async throws -> ClusterTrendFeedOutput {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  public func getSpamLabels(dids: [String]) async -> [String: [ComAtprotoLabelDefs.Label]] {
    [:]
  }

  public func fetchSuggestedTopics(limit: Int) async -> [String] {
    []
  }

  public func searchPopularFeeds(query: String, limit: Int) async -> [HydratedFeedOption] {
    []
  }
}

// MARK: - Shared Hydration Cache & Moderation Safety Helpers

actor OnboardingHydrationCache {
  private var posts: [String: HydratedSamplePost] = [:]
  private var profiles: [String: HydratedRecommendedProfile] = [:]
  private var feeds: [String: HydratedFeedOption] = [:]
  private var starterPacks: [String: HydratedStarterPackOption] = [:]
  private var hasRegisteredServiceDIDs = false
  private(set) var lookupCount = 0
  private(set) var storeCount = 0

  func markServiceDIDsRegistered() -> Bool {
    let wasRegistered = hasRegisteredServiceDIDs
    hasRegisteredServiceDIDs = true
    return wasRegistered
  }

  func cachedPost(for uri: String) -> HydratedSamplePost? {
    lookupCount += 1
    return posts[uri]
  }

  func cachedPosts(for uris: [String]) -> [String: HydratedSamplePost] {
    lookupCount += 1
    var result: [String: HydratedSamplePost] = [:]
    result.reserveCapacity(uris.count)
    for uri in uris {
      if let post = posts[uri] {
        result[uri] = post
      }
    }
    return result
  }

  func storePosts(_ items: [HydratedSamplePost]) {
    storeCount += 1
    for item in items { posts[item.uri] = item }
  }

  func cachedProfile(for did: String) -> HydratedRecommendedProfile? {
    lookupCount += 1
    return profiles[did]
  }

  func cachedProfiles(for dids: [String]) -> [String: HydratedRecommendedProfile] {
    lookupCount += 1
    var result: [String: HydratedRecommendedProfile] = [:]
    result.reserveCapacity(dids.count)
    for did in dids {
      if let profile = profiles[did] {
        result[did] = profile
      }
    }
    return result
  }

  func storeProfiles(_ items: [HydratedRecommendedProfile]) {
    storeCount += 1
    for item in items { profiles[item.did] = item }
  }

  func cachedFeed(for uri: String) -> HydratedFeedOption? {
    lookupCount += 1
    return feeds[uri]
  }

  func cachedFeeds(for uris: [String]) -> [String: HydratedFeedOption] {
    lookupCount += 1
    var result: [String: HydratedFeedOption] = [:]
    result.reserveCapacity(uris.count)
    for uri in uris {
      if let feed = feeds[uri] {
        result[uri] = feed
      }
    }
    return result
  }

  func storeFeeds(_ items: [HydratedFeedOption]) {
    storeCount += 1
    for item in items { feeds[item.uri] = item }
  }

  func cachedStarterPack(for uri: String) -> HydratedStarterPackOption? {
    lookupCount += 1
    return starterPacks[uri]
  }

  func cachedStarterPacks(for uris: [String]) -> [String: HydratedStarterPackOption] {
    lookupCount += 1
    var result: [String: HydratedStarterPackOption] = [:]
    result.reserveCapacity(uris.count)
    for uri in uris {
      if let pack = starterPacks[uri] {
        result[uri] = pack
      }
    }
    return result
  }

  func storeStarterPacks(_ items: [HydratedStarterPackOption]) {
    storeCount += 1
    for item in items { starterPacks[item.uri] = item }
  }
}

enum OnboardingHydrationMapper {
  private static let adultLabels: Set<String> = [
    "porn", "sexual", "nudity", "graphic-media", "nsfw", "!hide", "!warn"
  ]

  static func hasBlockedLabels(_ labels: [ComAtprotoLabelDefs.Label]?) -> Bool {
    guard let labels else { return false }
    for label in labels {
      if !ReportingService.isLabelActive(label) { continue }
      if adultLabels.contains(label.val.lowercased()) {
        return true
      }
    }
    return false
  }

  static func isViewerBlockedOrMuted(_ viewer: AppBskyActorDefs.ViewerState?) -> Bool {
    guard let viewer else { return false }
    return viewer.muted == true
      || viewer.mutedByList != nil
      || viewer.blocking != nil
      || viewer.blockingByList != nil
      || viewer.blockedBy == true
  }

  static func mapPostView(
    _ postView: AppBskyFeedDefs.PostView, currentUserDID: String,
    nativeMediaAvailable: Bool = false
  ) -> HydratedSamplePost? {
    guard postView.author.did.didString() != currentUserDID else { return nil }
    return mapVisiblePost(postView, nativeMediaAvailable: nativeMediaAvailable)
  }

  /// The caller has checked the author for this surface. Keep the same record,
  /// label, relationship and media checks for suggestions and native examples.
  static func mapVisiblePost(
    _ postView: AppBskyFeedDefs.PostView, nativeMediaAvailable: Bool
  ) -> HydratedSamplePost? {
    let authorDID = postView.author.did.didString()
    if isViewerBlockedOrMuted(postView.author.viewer) { return nil }
    if hasBlockedLabels(postView.labels) || hasBlockedLabels(postView.author.labels) { return nil }

    guard let feedPost = postView.record.decoded(AppBskyFeedPost.self) else {
      return nil
    }
    let trimmed = feedPost.text.trimmingCharacters(in: .whitespacesAndNewlines)
    var thumbs: [URL] = []
    if let embed = postView.embed {
      switch embed {
      case .appBskyEmbedImagesView(let imagesView):
        thumbs = imagesView.images.compactMap { URL(string: $0.thumb.uriString()) }
      case .appBskyEmbedRecordWithMediaView(let rwm):
        if case .appBskyEmbedImagesView(let imagesView) = rwm.media {
          thumbs = imagesView.images.compactMap { URL(string: $0.thumb.uriString()) }
        }
      default:
        break
      }
    }
    guard !trimmed.isEmpty || !thumbs.isEmpty || nativeMediaAvailable else { return nil }

    let display = (postView.author.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let avatarURL = postView.author.avatar.flatMap { URL(string: $0.uriString()) }
    return HydratedSamplePost(
      uri: postView.uri.uriString(),
      authorDID: authorDID,
      authorHandle: postView.author.handle.value,
      authorDisplayName: display.isEmpty ? postView.author.handle.value : display,
      authorAvatarURL: avatarURL,
      text: trimmed,
      createdAt: feedPost.createdAt.date,
      likeCount: postView.likeCount ?? 0,
      repostCount: postView.repostCount ?? 0,
      replyCount: postView.replyCount ?? 0,
      imageThumbURLs: Array(thumbs.prefix(2))
    )
  }

  static func mapProfileDetailed(
    _ profile: AppBskyActorDefs.ProfileViewDetailed,
    currentUserDID: String
  ) -> HydratedRecommendedProfile? {
    let did = profile.did.didString()
    if did == currentUserDID { return nil }
    let blockedOrMuted = hasBlockedLabels(profile.labels) || isViewerBlockedOrMuted(profile.viewer)
    let display = (profile.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let bio = (profile.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return HydratedRecommendedProfile(
      did: did,
      handle: profile.handle.value,
      displayName: display.isEmpty ? profile.handle.value : display,
      bio: bio,
      avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) },
      followersCount: profile.followersCount,
      alreadyFollowing: profile.viewer?.following != nil,
      isBlockedOrMuted: blockedOrMuted
    )
  }
}

// MARK: - Live Authenticated CatbirdIntelligenceService

public final class LiveCatbirdIntelligenceService: CatbirdIntelligenceServicing {
  public static let maxBatchSize = 25
  public static let maxConcurrentHydrationBatches = 4

  private let client: ATProtoClient
  private let currentUserDID: String
  @MainActor private weak var appState: AppState?
  private let cache = OnboardingHydrationCache()
  private let logger = Logger(subsystem: "blue.catbird", category: "CatbirdIntelligence")

  @MainActor
  init(appState: AppState, client: ATProtoClient) {
    self.appState = appState
    self.client = client
    self.currentUserDID = appState.userDID
  }

  static func isAccountContextActive(
    expectedDID: String,
    activeUserDID: String,
    isAccountSwitchSuspended: Bool,
    isSameClient: Bool,
    clientDID: String?
  ) -> Bool {
    guard !expectedDID.isEmpty,
          !isAccountSwitchSuspended,
          activeUserDID == expectedDID,
          isSameClient,
          let clientDID,
          clientDID == expectedDID
    else {
      return false
    }
    return true
  }

  @MainActor
  func matches(viewer: AppState? = nil) -> Bool {
    guard let appState else { return false }
    return !currentUserDID.isEmpty
      && (viewer == nil || viewer === appState)
      && !appState.isAccountSwitchSuspended
      && appState.userDID == currentUserDID
      && appState.atProtoClient === client
  }

  private func isActiveViewerContextValid() async -> Bool {
    guard await matches() else { return false }
    let clientDID = try? await client.getDid()
    return await MainActor.run {
      guard let appState = self.appState else { return false }
      return Self.isAccountContextActive(
        expectedDID: currentUserDID,
        activeUserDID: appState.userDID,
        isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
        isSameClient: appState.atProtoClient === client,
        clientDID: clientDID
      )
    }
  }

  @MainActor
  private func ensureActiveAccountContext() async throws -> AppState {
    guard let appState, matches() else {
      throw CatbirdIntelligenceError.clientUnavailable
    }
    let clientDID = try? await client.getDid()
    guard Self.isAccountContextActive(
      expectedDID: currentUserDID,
      activeUserDID: appState.userDID,
      isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
      isSameClient: appState.atProtoClient === client,
      clientDID: clientDID
    ) else {
      throw CatbirdIntelligenceError.clientUnavailable
    }
    return appState
  }

  private func ensureGatewayServiceDIDs() async {
    let alreadyRegistered = await cache.markServiceDIDsRegistered()
    guard !alreadyRegistered else { return }
    let intelDID = CatbirdGatewayConfiguration.current.intelServiceDID
    await client.setServiceDID(intelDID, for: "blue.catbird.intel")
    await client.setServiceDID(intelDID, for: "blue.catbird.onboarding")
  }

  private func unwrap<T>(code: Int, data: T?) throws -> T {
    if code == 503 || code == 502 || code == 404 {
      throw CatbirdIntelligenceError.serviceUnavailable
    }
    guard (200..<300).contains(code), let data else {
      throw CatbirdIntelligenceError.invalidResponse(code)
    }
    return data
  }

  private func mapError(_ error: Error) -> Error {
    if let intelError = error as? CatbirdIntelligenceError {
      return intelError
    }
    if let xrpcError = error as? ATProtoXRPCError {
      if xrpcError.statusCode == 503 || xrpcError.statusCode == 502 || xrpcError.statusCode == 404
        || xrpcError.error == "UpstreamUnavailable" {
        return CatbirdIntelligenceError.serviceUnavailable
      }
      return CatbirdIntelligenceError.invalidResponse(xrpcError.statusCode)
    }
    let desc = String(describing: error)
    if desc.contains("503") || desc.contains("UpstreamUnavailable") || desc.contains("502") {
      return CatbirdIntelligenceError.serviceUnavailable
    }
    return error
  }

  public func fetchSeedFollowDIDs(limit: Int = 50) async -> [String] {
    await fetchSeedFollowDIDsIfAvailable(limit: limit) ?? []
  }

  /// Only a successful read can establish that the account follows nobody.
  func fetchSeedFollowDIDsIfAvailable(limit: Int) async -> [String]? {
    guard await isActiveViewerContextValid() else { return nil }
    do {
      let actor = try ATIdentifier(string: currentUserDID)
      let (code, response) = try await client.app.bsky.graph.getFollows(
        input: .init(actor: actor, limit: min(max(1, limit), 100))
      )
      guard await isActiveViewerContextValid(), (200..<300).contains(code), let response else { return nil }
      return response.follows.map { $0.did.didString() }
    } catch {
      logger.debug("Seed follow lookup skipped: \(error.localizedDescription)")
      return nil
    }
  }

  public func getCatalog(
    seedFollowDIDs: [String],
    query: String?,
    macroCategory: String?,
    limit: Int = 48
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    _ = try await ensureActiveAccountContext()
    await ensureGatewayServiceDIDs()
    let dids = seedFollowDIDs.prefix(100).compactMap { try? DID(didString: $0) }
    do {
      let (code, data) = try await client.blue.catbird.onboarding.getCatalog(
        input: .init(
          seedFollowDids: dids.isEmpty ? nil : dids,
          q: query,
          macroCategory: macroCategory,
          limit: limit
        )
      )
      return try unwrap(code: code, data: data)
    } catch {
      throw mapError(error)
    }
  }

  public func listCommunities(
    query: String?,
    macroCategory: String?,
    sceneSlug: String?,
    limit: Int = 40,
    cursor: String? = nil
  ) async throws -> BlueCatbirdIntelListCommunities.Output {
    _ = try await ensureActiveAccountContext()
    await ensureGatewayServiceDIDs()
    do {
      let (code, data) = try await client.blue.catbird.intel.listCommunities(
        input: .init(
          q: query,
          macroCategory: macroCategory,
          sceneSlug: sceneSlug,
          limit: limit,
          cursor: cursor
        )
      )
      return try unwrap(code: code, data: data)
    } catch {
      throw mapError(error)
    }
  }

  public func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    _ = try await ensureActiveAccountContext()
    await ensureGatewayServiceDIDs()
    do {
      let (code, data) = try await client.blue.catbird.intel.getCommunity(
        input: .init(communityId: communityId)
      )
      return try unwrap(code: code, data: data)
    } catch {
      if Self.isMissingCommunity(error) { throw CommunityResolutionError.notFound }
      throw mapError(error)
    }
  }

  static func isMissingCommunity(_ error: any Error) -> Bool {
    if let typed = error as? ATProtoError<BlueCatbirdIntelGetCommunity.Error> {
      return typed.error == .communityNotFound
    }
    return (error as? ATProtoXRPCError)?.error == BlueCatbirdIntelGetCommunity.Error.communityNotFound.rawValue
  }

  private func getIntelXRPC<Out: Decodable>(
    endpoint: String,
    queryItems: [URLQueryItem]
  ) async throws -> Out {
    _ = try await ensureActiveAccountContext()
    await ensureGatewayServiceDIDs()
    do {
      let network = await client.networkService
      let urlRequest = try await network.createURLRequest(
        endpoint: endpoint,
        method: "GET",
        headers: ["Accept": "application/json"],
        body: nil,
        queryItems: queryItems.isEmpty ? nil : queryItems
      )
      let serviceDID = await network.getServiceDID(for: endpoint)
        ?? CatbirdGatewayConfiguration.current.intelServiceDID
      let (responseData, response) = try await network.performRequestReturningHTTPErrorResponses(
        urlRequest,
        skipTokenRefresh: false,
        additionalHeaders: ["atproto-proxy": serviceDID]
      )
      let code = response.statusCode
      if code == 503 || code == 502 || code == 404 {
        throw CatbirdIntelligenceError.serviceUnavailable
      }
      guard (200..<300).contains(code) else {
        throw CatbirdIntelligenceError.invalidResponse(code)
      }
      return try JSONDecoder().decode(Out.self, from: responseData)
    } catch {
      throw mapError(error)
    }
  }

  public func getClusterTrends(
    communityIds: [Int]? = nil,
    sceneSlug: String? = nil,
    scope: String = "auto",
    dedup: Bool = true,
    excludePolitical: Bool = true,
    includePosts: Bool = true,
    limit: Int = 15,
    cursor: String? = nil
  ) async throws -> ClusterTrendsOutput {
    var items: [URLQueryItem] = [
      URLQueryItem(name: "scope", value: scope),
      URLQueryItem(name: "dedup", value: dedup ? "true" : "false"),
      URLQueryItem(name: "excludePolitical", value: excludePolitical ? "true" : "false"),
      URLQueryItem(name: "includePosts", value: includePosts ? "true" : "false"),
      URLQueryItem(name: "limit", value: String(min(max(1, limit), 50)))
    ]
    if let communityIds, !communityIds.isEmpty {
      let joined = communityIds.prefix(30).map(String.init).joined(separator: ",")
      items.append(URLQueryItem(name: "communityIds", value: joined))
    }
    if let sceneSlug, !sceneSlug.isEmpty {
      items.append(URLQueryItem(name: "sceneSlug", value: sceneSlug))
    }
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await getIntelXRPC(endpoint: "blue.catbird.intel.getClusterTrends", queryItems: items)
  }

  public func getClusterTrendFeed(
    trendId: String,
    limit: Int = 30,
    cursor: String? = nil
  ) async throws -> ClusterTrendFeedOutput {
    var items: [URLQueryItem] = [
      URLQueryItem(name: "trendId", value: trendId),
      URLQueryItem(name: "limit", value: String(min(max(1, limit), 100)))
    ]
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await getIntelXRPC(endpoint: "blue.catbird.intel.getClusterTrendFeed", queryItems: items)
  }

  public func getSpamLabels(dids: [String]) async -> [String: [ComAtprotoLabelDefs.Label]] {
    guard await isActiveViewerContextValid() else { return [:] }
    return await CatbirdSpamLabelHydrator.shared.getSpamLabels(dids: dids, client: client)
  }

  /// A missing route or a gateway outage can also return 404. Only the
  /// dedicated endpoint's explicit missing-topic response withdraws live rows.
  static func decodeClusterTrendFeed(
    _ data: Data, statusCode: Int, trendId: String
  ) throws -> ClusterTrendFeedOutput {
    struct Failure: Decodable { let error: String }
    let decoder = JSONDecoder()
    if statusCode == 404, (try? decoder.decode(Failure.self, from: data))?.error == "TrendNotFound" {
      throw ClusterTrendNotFoundError()
    }
    if statusCode == 503 || statusCode == 502 || statusCode == 404 {
      throw CatbirdIntelligenceError.serviceUnavailable
    }
    guard (200..<300).contains(statusCode) else {
      throw CatbirdIntelligenceError.invalidResponse(statusCode)
    }
    let output = try decoder.decode(ClusterTrendFeedOutput.self, from: data)
    guard output.unauthenticated != true, output.trendId == trendId else {
      throw CatbirdIntelligenceError.invalidResponse(statusCode)
    }
    if let trend = output.trend, trend.verifiedTrendFeedURI?.uriString() != ClusterTrendItem.feedURIPrefix + trendId {
      throw CatbirdIntelligenceError.invalidResponse(statusCode)
    }
    return output
  }

  /// Fetches a localized cluster trend's post skeleton from `blue.catbird.intel.getClusterTrendFeed`
  /// via the Nest gateway (`atproto-proxy: did:web:intel.catbird.blue#catbird_intel`) and hydrates
  /// the posts via `app.bsky.feed.getPosts` in batches of 25 while preserving exact server rank order.
  ///
  /// Used by `FeedManager.fetchCustomFeed` when opening `at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-<id>`,
  /// because `did:web:intel.catbird.blue` is gateway-routed rather than a public Bluesky-indexed feed generator.
  public static func fetchClusterTrendFeedPosts(
    client: ATProtoClient,
    trendId: String,
    cursor: String? = nil,
    limit: Int = 30
  ) async throws -> (posts: [AppBskyFeedDefs.FeedViewPost], cursor: String?, trend: ClusterTrendItem?) {
    let intelDID = CatbirdGatewayConfiguration.current.intelServiceDID
    await client.setServiceDID(intelDID, for: "blue.catbird.intel")

    var items: [URLQueryItem] = [
      URLQueryItem(name: "trendId", value: trendId),
      URLQueryItem(name: "limit", value: String(min(max(1, limit), 100)))
    ]
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }

    let endpoint = "blue.catbird.intel.getClusterTrendFeed"
    let network = await client.networkService
    let urlRequest = try await network.createURLRequest(
      endpoint: endpoint,
      method: "GET",
      headers: ["Accept": "application/json"],
      body: nil,
      queryItems: items
    )
    let serviceDID = await network.getServiceDID(for: endpoint) ?? intelDID
    let (responseData, response) = try await network.performRequestReturningHTTPErrorResponses(
      urlRequest,
      skipTokenRefresh: false,
      additionalHeaders: ["atproto-proxy": serviceDID]
    )
    let skeleton = try decodeClusterTrendFeed(responseData, statusCode: response.statusCode, trendId: trendId)

    var seen = Set<String>()
    var orderedURIs: [ATProtocolURI] = []
    orderedURIs.reserveCapacity(skeleton.feed.count)
    for item in skeleton.feed {
      let trimmed = item.post.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed).inserted,
            let parsed = try? ATProtocolURI(uriString: trimmed) else {
        continue
      }
      orderedURIs.append(parsed)
    }

    guard !orderedURIs.isEmpty else {
      return ([], skeleton.cursor, skeleton.trend)
    }

    var hydratedByURI: [String: AppBskyFeedDefs.PostView] = [:]
    hydratedByURI.reserveCapacity(orderedURIs.count)
    var index = 0
    while index < orderedURIs.count {
      try Task.checkCancellation()
      let end = min(index + maxBatchSize, orderedURIs.count)
      let batch = Array(orderedURIs[index..<end])
      let (postsCode, postsOutput) = try await client.app.bsky.feed.getPosts(input: .init(uris: batch))
      if (200..<300).contains(postsCode), let postsOutput {
        for post in postsOutput.posts {
          hydratedByURI[post.uri.uriString()] = post
        }
      }
      index = end
    }

    let orderedFeedPosts = assembleOrderedFeedViewPosts(
      orderedURIs: orderedURIs.map { $0.uriString() },
      hydratedPostsByURI: hydratedByURI
    )
    return (orderedFeedPosts, skeleton.cursor, skeleton.trend)
  }

  public static func assembleOrderedFeedViewPosts(
    orderedURIs: [String],
    hydratedPostsByURI: [String: AppBskyFeedDefs.PostView]
  ) -> [AppBskyFeedDefs.FeedViewPost] {
    var seen = Set<String>()
    var result: [AppBskyFeedDefs.FeedViewPost] = []
    result.reserveCapacity(orderedURIs.count)
    for rawURI in orderedURIs {
      let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty,
            seen.insert(trimmed).inserted,
            let postView = hydratedPostsByURI[trimmed] else {
        continue
      }
      result.append(
        AppBskyFeedDefs.FeedViewPost(
          post: postView,
          reply: nil,
          reason: nil,
          feedContext: nil,
          reqId: nil
        )
      )
    }
    return result
  }

  public func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String],
    maxSwipes: Int = 4
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    _ = try await ensureActiveAccountContext()
    await ensureGatewayServiceDIDs()
    let dids = seedFollowDIDs.prefix(100).compactMap { try? DID(didString: $0) }
    do {
      let (code, data) = try await client.blue.catbird.onboarding.getCalibrationSwipes(
        input: .init(
          selections: Array(selections.prefix(24)),
          seedFollowDids: dids.isEmpty ? nil : dids,
          maxSwipes: maxSwipes
        )
      )
      return try unwrap(code: code, data: data)
    } catch {
      throw mapError(error)
    }
  }

  public func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls,
    limit: Int = 16
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
    _ = try await ensureActiveAccountContext()
    await ensureGatewayServiceDIDs()
    do {
      let (code, data) = try await client.blue.catbird.onboarding.previewTimeline(
        input: .init(
          selections: Array(selections.prefix(24)),
          swipes: swipes.isEmpty ? nil : Array(swipes.prefix(8)),
          controls: controls,
          limit: limit
        )
      )
      return try unwrap(code: code, data: data)
    } catch {
      throw mapError(error)
    }
  }

  public func solveBundle(
    input: BlueCatbirdOnboardingSolveBundle.Input
  ) async throws -> BlueCatbirdOnboardingSolveBundle.Output {
    _ = try await ensureActiveAccountContext()
    await ensureGatewayServiceDIDs()
    do {
      let (code, data) = try await client.blue.catbird.onboarding.solveBundle(input: input)
      return try unwrap(code: code, data: data)
    } catch {
      throw mapError(error)
    }
  }

  @MainActor
  func resolveCommunity(_ request: CommunityVisibility.Request) async -> CommunityVisibility.Resolved {
    guard !Task.isCancelled, let state = try? await ensureActiveAccountContext(),
      CommunityVisibility.Viewer(state: state) != nil
    else { return .interrupted }
    let revision = CommunityVisibility.revision(for: state)
    let result = await CommunityVisibility.fetch(request, client: client) { [weak self] in
      guard let self else { return false }
      return await self.isActiveViewerContextValid()
    }
    guard !Task.isCancelled, let current = try? await ensureActiveAccountContext(),
      current === state, revision == CommunityVisibility.revision(for: current),
      let viewer = CommunityVisibility.Viewer(state: current)
    else { return .interrupted }
    return result.resolve(request, viewer: viewer)
  }

  public func hydratePosts(
    uris: [ATProtocolURI],
    attributionByURI: [String: PostAttributionMetadata] = [:]
  ) async -> [HydratedSamplePost] {
    let resolved = await resolveCommunity(.init(posts: uris))
    return attributedPosts(resolved.posts, attributionByURI)
  }

  public func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] {
    let resolved = await resolveCommunity(.init(people: dids))
    return CommunityVisibility.indexed(resolved.people, by: \.did)
  }

  public func hydrateFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]
  ) async -> [HydratedFeedOption] {
    await resolveCommunity(.init(feeds: recommended)).feeds
  }

  public func hydrateStarterPacks(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]
  ) async -> [HydratedStarterPackOption] {
    await resolveCommunity(.init(starterPacks: recommended)).starterPacks
  }

  public func fetchSuggestedTopics(limit: Int) async -> [String] {
    guard limit > 0 else { return [] }
    var collected: [String] = []
    var seen = Set<String>()

    func appendTopics(_ raw: [String]) {
      for item in raw {
        let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.lowercased()
        guard trimmed.count >= 2, seen.insert(key).inserted else { continue }
        collected.append(trimmed)
        if collected.count >= limit { break }
      }
    }

    if let (status, response) = try? await client.app.bsky.feed.searchTopics(
      input: AppBskyFeedSearchTopics.Parameters(q: nil, limit: limit)
    ), (200..<300).contains(status), let response {
      appendTopics(response.topics.map(\.value))
    }

    if collected.count < limit,
      let (status, trending) = try? await client.app.bsky.unspecced.getTrendingTopics(
        input: AppBskyUnspeccedGetTrendingTopics.Parameters(limit: limit)
      ), (200..<300).contains(status), let trending
    {
      appendTopics((trending.topics + trending.suggested).map(\.topic))
    }

    return collected
  }

  public func searchPopularFeeds(query: String, limit: Int) async -> [HydratedFeedOption] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2, limit > 0 else { return [] }
    let params = AppBskyUnspeccedGetPopularFeedGenerators.Parameters(limit: limit, cursor: nil, query: trimmed)
    guard let (status, output) = try? await client.app.bsky.unspecced.getPopularFeedGenerators(input: params),
      (200..<300).contains(status), let output
    else {
      return []
    }
    var seen = Set<String>()
    return output.feeds.compactMap { gen in
      let uri = gen.uri.uriString()
      guard OnboardingFirstPartyFeeds.isTopicFeed(uri), seen.insert(uri).inserted else { return nil }
      return HydratedFeedOption(
        uri: uri,
        displayName: gen.displayName,
        creatorHandle: gen.creator.handle.description,
        description: gen.description ?? "",
        avatarURL: gen.avatar?.url,
        likeCount: gen.likeCount ?? 0,
        communityTitle: gen.creator.handle.description
      )
    }
  }

  @MainActor
  public func commitLineup(
    followDIDs: [String],
    originalsOnlyDIDs: Set<String>,
    pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt {
    _ = try await ensureActiveAccountContext()
    let parsedDIDs = followDIDs.compactMap { try? DID(didString: $0) }
    var followedCount = 0
    let batchCount = parsedDIDs.isEmpty
      ? 0
      : (parsedDIDs.count + Self.maxBatchSize - 1) / Self.maxBatchSize

    if !parsedDIDs.isEmpty {
      do {
        followedCount = try await StarterPackService.shared.bulkFollow(
          client: client,
          dids: parsedDIDs,
          via: nil,
          accountDID: currentUserDID,
          batchSize: Self.maxBatchSize
        )
      } catch {
        throw CatbirdIntelligenceError.commitFailed(error.localizedDescription)
      }
    }

    let postFollowAppState = try await ensureActiveAccountContext()
    let activeOriginalsOnly = originalsOnlyDIDs.intersection(Set(followDIDs))
    if !activeOriginalsOnly.isEmpty,
       postFollowAppState.feedFilterSettings.accountDID == currentUserDID {
      postFollowAppState.feedFilterSettings.mergeMutedRepostAuthors(activeOriginalsOnly)
    }

    var pinnedCount = 0
    if !postFollowAppState.isAccountSwitchSuspended,
       postFollowAppState.userDID == currentUserDID,
       postFollowAppState.atProtoClient === client {
      let parsedFeedURIs = pinnedFeedURIs.compactMap { try? ATProtocolURI(uriString: $0) }
      if !parsedFeedURIs.isEmpty {
        pinnedCount = (try? await postFollowAppState.feedLibraryActions.add(parsedFeedURIs, to: .pinned)) ?? 0
      }
    }

    return OnboardingCommitReceipt(
      followedCount: followedCount,
      batchCount: batchCount,
      originalsOnlyCount: activeOriginalsOnly.count,
      pinnedFeedsCount: pinnedCount
    )
  }

  // MARK: - Shared Chunked Hydration Helpers (<= 25 per batch)

  static func hydratePostsWithClient(
    client: ATProtoClient,
    cache: OnboardingHydrationCache,
    currentUserDID: String,
    uris: [ATProtocolURI],
    attributionByURI: [String: PostAttributionMetadata],
    interBatchDelayMs: UInt64,
    validateViewerContext: (@Sendable () async -> Bool)? = nil
  ) async -> [HydratedSamplePost] {
    if let validateViewerContext, await !validateViewerContext() {
      return []
    }
    var orderedUnique: [ATProtocolURI] = []
    var uniqueKeys: [String] = []
    var seen = Set<String>()
    for uri in uris {
      let key = uri.uriString()
      if seen.insert(key).inserted {
        orderedUnique.append(uri)
        uniqueKeys.append(key)
      }
    }

    var hydratedByURI = await cache.cachedPosts(for: uniqueKeys)
    let missing = orderedUnique.filter { hydratedByURI[$0.uriString()] == nil }

    if !missing.isEmpty {
      let chunks: [[ATProtocolURI]] = stride(from: 0, to: missing.count, by: maxBatchSize).map { start in
        Array(missing[start..<min(start + maxBatchSize, missing.count)])
      }
      var newlyFetched: [HydratedSamplePost] = []
      newlyFetched.reserveCapacity(missing.count)

      if interBatchDelayMs == 0 {
        if let validateViewerContext, await !validateViewerContext() {
          return []
        }
        let fetchedBatches: [[HydratedSamplePost]]? = await withTaskGroup(of: [HydratedSamplePost].self) { group in
          var nextIndex = 0
          let initialCount = min(maxConcurrentHydrationBatches, chunks.count)
          for _ in 0..<initialCount {
            let batch = chunks[nextIndex]
            nextIndex += 1
            group.addTask {
              guard let (code, output) = try? await client.app.bsky.feed.getPosts(input: .init(uris: batch)),
                    (200..<300).contains(code),
                    let posts = output?.posts else {
                return []
              }
              return posts.compactMap { OnboardingHydrationMapper.mapPostView($0, currentUserDID: currentUserDID) }
            }
          }
          var collected: [[HydratedSamplePost]] = []
          collected.reserveCapacity(chunks.count)
          while let mapped = await group.next() {
            if let validateViewerContext, await !validateViewerContext() {
              group.cancelAll()
              return nil
            }
            collected.append(mapped)
            if nextIndex < chunks.count {
              let batch = chunks[nextIndex]
              nextIndex += 1
              group.addTask {
                guard let (code, output) = try? await client.app.bsky.feed.getPosts(input: .init(uris: batch)),
                      (200..<300).contains(code),
                      let posts = output?.posts else {
                  return []
                }
                return posts.compactMap { OnboardingHydrationMapper.mapPostView($0, currentUserDID: currentUserDID) }
              }
            }
          }
          return collected
        }
        guard let fetchedBatches else { return [] }
        for mapped in fetchedBatches {
          newlyFetched.append(contentsOf: mapped)
        }
      } else {
        for (chunkIndex, batch) in chunks.enumerated() {
          if chunkIndex > 0 {
            try? await Task.sleep(for: .milliseconds(interBatchDelayMs))
          }
          if let validateViewerContext, await !validateViewerContext() {
            return []
          }
          guard let (code, output) = try? await client.app.bsky.feed.getPosts(input: .init(uris: batch)),
                (200..<300).contains(code),
                let posts = output?.posts else {
            continue
          }
          if let validateViewerContext, await !validateViewerContext() {
            return []
          }
          let mapped = posts.compactMap { OnboardingHydrationMapper.mapPostView($0, currentUserDID: currentUserDID) }
          newlyFetched.append(contentsOf: mapped)
        }
      }

      if let validateViewerContext, await !validateViewerContext() {
        return []
      }
      if !newlyFetched.isEmpty {
        for post in newlyFetched {
          hydratedByURI[post.uri] = post
        }
        await cache.storePosts(newlyFetched)
      }
    }

    var result: [HydratedSamplePost] = []
    result.reserveCapacity(orderedUnique.count)
    for key in uniqueKeys {
      if let post = hydratedByURI[key] {
        if let attr = attributionByURI[key] {
          result.append(post.withAttribution(
            communityId: attr.communityId,
            communityTitle: attr.communityTitle,
            authorRole: attr.authorRole
          ))
        } else {
          result.append(post)
        }
      }
    }
    return result
  }

  static func hydrateProfilesWithClient(
    client: ATProtoClient,
    cache: OnboardingHydrationCache,
    currentUserDID: String,
    dids: [DID],
    interBatchDelayMs: UInt64,
    validateViewerContext: (@Sendable () async -> Bool)? = nil
  ) async -> [String: HydratedRecommendedProfile] {
    if let validateViewerContext, await !validateViewerContext() {
      return [:]
    }
    var uniqueDIDs: [DID] = []
    var uniqueKeys: [String] = []
    var seen = Set<String>()
    for did in dids {
      let key = did.didString()
      if seen.insert(key).inserted {
        uniqueDIDs.append(did)
        uniqueKeys.append(key)
      }
    }

    var hydratedByDID = await cache.cachedProfiles(for: uniqueKeys)
    let missing = uniqueDIDs.filter { hydratedByDID[$0.didString()] == nil }

    if !missing.isEmpty {
      let chunks: [[DID]] = stride(from: 0, to: missing.count, by: maxBatchSize).map { start in
        Array(missing[start..<min(start + maxBatchSize, missing.count)])
      }
      var newlyFetched: [HydratedRecommendedProfile] = []
      newlyFetched.reserveCapacity(missing.count)

      if interBatchDelayMs == 0 {
        if let validateViewerContext, await !validateViewerContext() {
          return [:]
        }
        let fetchedBatches: [[HydratedRecommendedProfile]]? = await withTaskGroup(of: [HydratedRecommendedProfile].self) { group in
          var nextIndex = 0
          let initialCount = min(maxConcurrentHydrationBatches, chunks.count)
          for _ in 0..<initialCount {
            let batch = chunks[nextIndex]
            nextIndex += 1
            group.addTask {
              let actors = batch.compactMap { try? ATIdentifier(string: $0.didString()) }
              guard !actors.isEmpty,
                    let (code, output) = try? await client.app.bsky.actor.getProfiles(input: .init(actors: actors)),
                    (200..<300).contains(code),
                    let profiles = output?.profiles else {
                return []
              }
              return profiles.compactMap { OnboardingHydrationMapper.mapProfileDetailed($0, currentUserDID: currentUserDID) }
            }
          }
          var collected: [[HydratedRecommendedProfile]] = []
          collected.reserveCapacity(chunks.count)
          while let mapped = await group.next() {
            if let validateViewerContext, await !validateViewerContext() {
              group.cancelAll()
              return nil
            }
            collected.append(mapped)
            if nextIndex < chunks.count {
              let batch = chunks[nextIndex]
              nextIndex += 1
              group.addTask {
                let actors = batch.compactMap { try? ATIdentifier(string: $0.didString()) }
                guard !actors.isEmpty,
                      let (code, output) = try? await client.app.bsky.actor.getProfiles(input: .init(actors: actors)),
                      (200..<300).contains(code),
                      let profiles = output?.profiles else {
                  return []
                }
                return profiles.compactMap { OnboardingHydrationMapper.mapProfileDetailed($0, currentUserDID: currentUserDID) }
              }
            }
          }
          return collected
        }
        guard let fetchedBatches else { return [:] }
        for mapped in fetchedBatches {
          newlyFetched.append(contentsOf: mapped)
        }
      } else {
        for (chunkIndex, batch) in chunks.enumerated() {
          if chunkIndex > 0 {
            try? await Task.sleep(for: .milliseconds(interBatchDelayMs))
          }
          if let validateViewerContext, await !validateViewerContext() {
            return [:]
          }
          let actors = batch.compactMap { try? ATIdentifier(string: $0.didString()) }
          guard !actors.isEmpty,
                let (code, output) = try? await client.app.bsky.actor.getProfiles(input: .init(actors: actors)),
                (200..<300).contains(code),
                let profiles = output?.profiles else {
            continue
          }
          if let validateViewerContext, await !validateViewerContext() {
            return [:]
          }
          let mapped = profiles.compactMap { OnboardingHydrationMapper.mapProfileDetailed($0, currentUserDID: currentUserDID) }
          newlyFetched.append(contentsOf: mapped)
        }
      }

      if let validateViewerContext, await !validateViewerContext() {
        return [:]
      }
      if !newlyFetched.isEmpty {
        for profile in newlyFetched {
          hydratedByDID[profile.did] = profile
        }
        await cache.storeProfiles(newlyFetched)
      }
    }

    var map: [String: HydratedRecommendedProfile] = [:]
    map.reserveCapacity(uniqueKeys.count)
    for key in uniqueKeys {
      // Blocked and muted accounts stay in the result with their flag set, so every caller can
      // tell them apart from accounts that were not found and leave them out.
      if let prof = hydratedByDID[key] {
        map[key] = prof
      }
    }
    return map
  }

  static func hydrateFeedsWithClient(
    client: ATProtoClient,
    cache: OnboardingHydrationCache,
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed],
    interBatchDelayMs: UInt64
  ) async -> [HydratedFeedOption] {
    var titleByURI: [String: String] = [:]
    var uniqueURIs: [ATProtocolURI] = []
    var uniqueKeys: [String] = []
    for item in recommended {
      let key = item.uri.uriString()
      if titleByURI[key] == nil {
        titleByURI[key] = item.communityTitle
        uniqueURIs.append(item.uri)
        uniqueKeys.append(key)
      }
    }
    let immutableTitleByURI = titleByURI

    var hydratedByURI = await cache.cachedFeeds(for: uniqueKeys)
    let missing = uniqueURIs.filter { hydratedByURI[$0.uriString()] == nil }
    var newlyFetched: [HydratedFeedOption] = []
    newlyFetched.reserveCapacity(missing.count)

    if !missing.isEmpty {
      let chunks: [[ATProtocolURI]] = stride(from: 0, to: missing.count, by: maxBatchSize).map { start in
        Array(missing[start..<min(start + maxBatchSize, missing.count)])
      }

      if interBatchDelayMs == 0 {
        let fetchedBatches: [[HydratedFeedOption]] = await withTaskGroup(of: [HydratedFeedOption].self) { group in
          var nextIndex = 0
          let initialCount = min(maxConcurrentHydrationBatches, chunks.count)
          for _ in 0..<initialCount {
            let batch = chunks[nextIndex]
            nextIndex += 1
            group.addTask {
              guard let (code, output) = try? await client.app.bsky.feed.getFeedGenerators(input: .init(feeds: batch)),
                    (200..<300).contains(code),
                    let feeds = output?.feeds else {
                return []
              }
              return feeds.compactMap { gen in
                if OnboardingHydrationMapper.hasBlockedLabels(gen.labels) { return nil }
                let key = gen.uri.uriString()
                return HydratedFeedOption(
                  uri: key,
                  displayName: gen.displayName,
                  creatorHandle: gen.creator.handle.value,
                  description: (gen.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                  avatarURL: gen.avatar.flatMap { URL(string: $0.uriString()) },
                  likeCount: gen.likeCount ?? 0,
                  communityTitle: immutableTitleByURI[key] ?? "Scene Feed"
                )
              }
            }
          }
          var collected: [[HydratedFeedOption]] = []
          collected.reserveCapacity(chunks.count)
          while let mapped = await group.next() {
            collected.append(mapped)
            if nextIndex < chunks.count {
              let batch = chunks[nextIndex]
              nextIndex += 1
              group.addTask {
                guard let (code, output) = try? await client.app.bsky.feed.getFeedGenerators(input: .init(feeds: batch)),
                      (200..<300).contains(code),
                      let feeds = output?.feeds else {
                  return []
                }
                return feeds.compactMap { gen in
                  if OnboardingHydrationMapper.hasBlockedLabels(gen.labels) { return nil }
                  let key = gen.uri.uriString()
                  return HydratedFeedOption(
                    uri: key,
                    displayName: gen.displayName,
                    creatorHandle: gen.creator.handle.value,
                    description: (gen.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    avatarURL: gen.avatar.flatMap { URL(string: $0.uriString()) },
                    likeCount: gen.likeCount ?? 0,
                    communityTitle: immutableTitleByURI[key] ?? "Scene Feed"
                  )
                }
              }
            }
          }
          return collected
        }
        for mapped in fetchedBatches {
          newlyFetched.append(contentsOf: mapped)
        }
      } else {
        for (chunkIndex, batch) in chunks.enumerated() {
          if chunkIndex > 0 {
            try? await Task.sleep(for: .milliseconds(interBatchDelayMs))
          }
          guard let (code, output) = try? await client.app.bsky.feed.getFeedGenerators(input: .init(feeds: batch)),
                (200..<300).contains(code),
                let feeds = output?.feeds else {
            continue
          }
          let mapped: [HydratedFeedOption] = feeds.compactMap { gen in
            if OnboardingHydrationMapper.hasBlockedLabels(gen.labels) { return nil }
            let key = gen.uri.uriString()
            return HydratedFeedOption(
              uri: key,
              displayName: gen.displayName,
              creatorHandle: gen.creator.handle.value,
              description: (gen.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
              avatarURL: gen.avatar.flatMap { URL(string: $0.uriString()) },
              likeCount: gen.likeCount ?? 0,
              communityTitle: immutableTitleByURI[key] ?? "Scene Feed"
            )
          }
          newlyFetched.append(contentsOf: mapped)
        }
      }

      for feed in newlyFetched {
        hydratedByURI[feed.uri] = feed
      }
    }

    var out: [HydratedFeedOption] = []
    out.reserveCapacity(uniqueKeys.count)
    for key in uniqueKeys {
      if let item = hydratedByURI[key] {
        out.append(item)
      } else if let fallback = OnboardingFirstPartyFeeds.builtInHydratedFeed(
        for: key,
        preferredCommunityTitle: immutableTitleByURI[key]
      ) {
        hydratedByURI[key] = fallback
        newlyFetched.append(fallback)
        out.append(fallback)
      }
    }
    if !newlyFetched.isEmpty {
      await cache.storeFeeds(newlyFetched)
    }
    return out
  }

  static func hydrateStarterPacksWithClient(
    client: ATProtoClient,
    cache: OnboardingHydrationCache,
    recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack],
    interBatchDelayMs: UInt64
  ) async -> [HydratedStarterPackOption] {
    var titleByURI: [String: String] = [:]
    var uniqueURIs: [ATProtocolURI] = []
    var uniqueKeys: [String] = []
    for item in recommended {
      let key = item.uri.uriString()
      if titleByURI[key] == nil {
        titleByURI[key] = item.communityTitle
        uniqueURIs.append(item.uri)
        uniqueKeys.append(key)
      }
    }
    let immutableTitleByURI = titleByURI

    var hydratedByURI = await cache.cachedStarterPacks(for: uniqueKeys)
    let missing = uniqueURIs.filter { hydratedByURI[$0.uriString()] == nil }

    if !missing.isEmpty {
      let chunks: [[ATProtocolURI]] = stride(from: 0, to: missing.count, by: maxBatchSize).map { start in
        Array(missing[start..<min(start + maxBatchSize, missing.count)])
      }
      var newlyFetched: [HydratedStarterPackOption] = []
      newlyFetched.reserveCapacity(missing.count)

      if interBatchDelayMs == 0 {
        let fetchedBatches: [[HydratedStarterPackOption]] = await withTaskGroup(of: [HydratedStarterPackOption].self) { group in
          var nextIndex = 0
          let initialCount = min(maxConcurrentHydrationBatches, chunks.count)
          for _ in 0..<initialCount {
            let batch = chunks[nextIndex]
            nextIndex += 1
            group.addTask {
              guard let (code, output) = try? await client.app.bsky.graph.getStarterPacks(input: .init(uris: batch)),
                    (200..<300).contains(code),
                    let packs = output?.starterPacks else {
                return []
              }
              return packs.compactMap { pack -> HydratedStarterPackOption? in
                if OnboardingHydrationMapper.hasBlockedLabels(pack.labels) { return nil }
                let key = pack.uri.uriString()
                var packName = "Starter Pack"
                if let spRec = pack.record.decoded(AppBskyGraphStarterpack.self) {
                  let trimmed = spRec.name.trimmingCharacters(in: .whitespacesAndNewlines)
                  if !trimmed.isEmpty { packName = trimmed }
                }
                return HydratedStarterPackOption(
                  uri: key,
                  name: packName,
                  creatorHandle: pack.creator.handle.value,
                  joinedAllTimeCount: pack.joinedAllTimeCount ?? 0,
                  communityTitle: immutableTitleByURI[key] ?? "Community Pack"
                )
              }
            }
          }
          var collected: [[HydratedStarterPackOption]] = []
          collected.reserveCapacity(chunks.count)
          while let mapped = await group.next() {
            collected.append(mapped)
            if nextIndex < chunks.count {
              let batch = chunks[nextIndex]
              nextIndex += 1
              group.addTask {
                guard let (code, output) = try? await client.app.bsky.graph.getStarterPacks(input: .init(uris: batch)),
                      (200..<300).contains(code),
                      let packs = output?.starterPacks else {
                  return []
                }
                return packs.compactMap { pack -> HydratedStarterPackOption? in
                  if OnboardingHydrationMapper.hasBlockedLabels(pack.labels) { return nil }
                  let key = pack.uri.uriString()
                  var packName = "Starter Pack"
                  if let spRec = pack.record.decoded(AppBskyGraphStarterpack.self) {
                    let trimmed = spRec.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { packName = trimmed }
                  }
                  return HydratedStarterPackOption(
                    uri: key,
                    name: packName,
                    creatorHandle: pack.creator.handle.value,
                    joinedAllTimeCount: pack.joinedAllTimeCount ?? 0,
                    communityTitle: immutableTitleByURI[key] ?? "Community Pack"
                  )
                }
              }
            }
          }
          return collected
        }
        for mapped in fetchedBatches {
          newlyFetched.append(contentsOf: mapped)
        }
      } else {
        for (chunkIndex, batch) in chunks.enumerated() {
          if chunkIndex > 0 {
            try? await Task.sleep(for: .milliseconds(interBatchDelayMs))
          }
          guard let (code, output) = try? await client.app.bsky.graph.getStarterPacks(input: .init(uris: batch)),
                (200..<300).contains(code),
                let packs = output?.starterPacks else {
            continue
          }
          let mapped: [HydratedStarterPackOption] = packs.compactMap { pack -> HydratedStarterPackOption? in
            if OnboardingHydrationMapper.hasBlockedLabels(pack.labels) { return nil }
            let key = pack.uri.uriString()
            var packName = "Starter Pack"
            if let spRec = pack.record.decoded(AppBskyGraphStarterpack.self) {
              let trimmed = spRec.name.trimmingCharacters(in: .whitespacesAndNewlines)
              if !trimmed.isEmpty { packName = trimmed }
            }
            return HydratedStarterPackOption(
              uri: key,
              name: packName,
              creatorHandle: pack.creator.handle.value,
              joinedAllTimeCount: pack.joinedAllTimeCount ?? 0,
              communityTitle: immutableTitleByURI[key] ?? "Community Pack"
            )
          }
          newlyFetched.append(contentsOf: mapped)
        }
      }

      if !newlyFetched.isEmpty {
        for pack in newlyFetched {
          hydratedByURI[pack.uri] = pack
        }
        await cache.storeStarterPacks(newlyFetched)
      }
    }

    var out: [HydratedStarterPackOption] = []
    out.reserveCapacity(uniqueKeys.count)
    for key in uniqueKeys {
      if let item = hydratedByURI[key] {
        out.append(item)
      }
    }
    return out
  }
}

public struct UnavailableCatbirdIntelligenceService: CatbirdIntelligenceServicing {
  public init() {}
  public func fetchSeedFollowDIDs(limit: Int) async -> [String] { [] }
  public func getCatalog(
    seedFollowDIDs: [String],
    query: String?,
    macroCategory: String?,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func listCommunities(
    query: String?,
    macroCategory: String?,
    sceneSlug: String?,
    limit: Int,
    cursor: String?
  ) async throws -> BlueCatbirdIntelListCommunities.Output {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func getClusterTrends(
    communityIds: [Int]?,
    sceneSlug: String?,
    scope: String,
    dedup: Bool,
    excludePolitical: Bool,
    includePosts: Bool,
    limit: Int,
    cursor: String?
  ) async throws -> ClusterTrendsOutput {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func getClusterTrendFeed(
    trendId: String,
    limit: Int,
    cursor: String?
  ) async throws -> ClusterTrendFeedOutput {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String],
    maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func solveBundle(
    input: BlueCatbirdOnboardingSolveBundle.Input
  ) async throws -> BlueCatbirdOnboardingSolveBundle.Output {
    throw CatbirdIntelligenceError.clientUnavailable
  }
  public func hydratePosts(
    uris: [ATProtocolURI],
    attributionByURI: [String: PostAttributionMetadata]
  ) async -> [HydratedSamplePost] { [] }
  public func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] { [:] }
  public func hydrateFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]
  ) async -> [HydratedFeedOption] {
    var seen = Set<String>()
    return recommended.compactMap { item in
      let key = item.uri.uriString()
      guard seen.insert(key).inserted else { return nil }
      return OnboardingFirstPartyFeeds.builtInHydratedFeed(
        for: key,
        preferredCommunityTitle: item.communityTitle
      )
    }
  }
  public func hydrateStarterPacks(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]
  ) async -> [HydratedStarterPackOption] { [] }
  @MainActor
  public func commitLineup(
    followDIDs: [String],
    originalsOnlyDIDs: Set<String>,
    pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt {
    throw CatbirdIntelligenceError.clientUnavailable
  }
}

#if DEBUG
// MARK: - Loopback Showcase Intelligence Service (DEBUG Simulator Fixture Only)

public final class LoopbackShowcaseIntelligenceService: CatbirdIntelligenceServicing {
  private let intelOrigin: URL
  /// Viewer DID a development intel server signs requests as, sent in `x-debug-viewer-did`.
  private let debugViewerDID: String?
  private let publicAppViewClient: ATProtoClient
  private let currentUserDID: String
  @MainActor private weak var appState: AppState?
  private let cache = OnboardingHydrationCache()
  private let session: URLSession

  @MainActor
  init(
    intelOrigin: URL,
    debugViewerDID: String? = nil,
    publicAppViewClient: ATProtoClient,
    appState: AppState
  ) {
    self.intelOrigin = intelOrigin
    self.debugViewerDID = debugViewerDID
    self.publicAppViewClient = publicAppViewClient
    self.currentUserDID = appState.userDID
    self.appState = appState
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 10
    self.session = URLSession(configuration: config)
  }

  private func applyDebugViewer(to request: inout URLRequest) {
    guard let debugViewerDID, !debugViewerDID.isEmpty else { return }
    request.setValue(debugViewerDID, forHTTPHeaderField: "x-debug-viewer-did")
  }

  private func getXRPC<Out: Decodable>(_ nsid: String, queryItems: [URLQueryItem]) async throws -> Out {
    var comps = URLComponents(url: intelOrigin.appendingPathComponent("xrpc/\(nsid)"), resolvingAgainstBaseURL: false)!
    comps.queryItems = queryItems.isEmpty ? nil : queryItems
    var req = URLRequest(url: comps.url!)
    req.httpMethod = "GET"
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    applyDebugViewer(to: &req)
    let (data, resp) = try await session.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 500
    if code == 503 { throw CatbirdIntelligenceError.serviceUnavailable }
    guard (200..<300).contains(code) else { throw CatbirdIntelligenceError.invalidResponse(code) }
    return try JSONDecoder().decode(Out.self, from: data)
  }

  private func postXRPC<In: Encodable, Out: Decodable>(_ nsid: String, body: In) async throws -> Out {
    let url = intelOrigin.appendingPathComponent("xrpc/\(nsid)")
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    applyDebugViewer(to: &req)
    req.httpBody = try JSONEncoder().encode(body)
    let (data, resp) = try await session.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 500
    if code == 503 { throw CatbirdIntelligenceError.serviceUnavailable }
    guard (200..<300).contains(code) else { throw CatbirdIntelligenceError.invalidResponse(code) }
    return try JSONDecoder().decode(Out.self, from: data)
  }

  public func fetchSeedFollowDIDs(limit: Int) async -> [String] { [] }

  public func getCatalog(
    seedFollowDIDs: [String],
    query: String?,
    macroCategory: String?,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    var items: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
    for did in seedFollowDIDs { items.append(URLQueryItem(name: "seedFollowDids", value: did)) }
    if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
    if let macroCategory, !macroCategory.isEmpty { items.append(URLQueryItem(name: "macroCategory", value: macroCategory)) }
    return try await getXRPC("blue.catbird.onboarding.getCatalog", queryItems: items)
  }

  public func listCommunities(
    query: String?,
    macroCategory: String?,
    sceneSlug: String?,
    limit: Int,
    cursor: String?
  ) async throws -> BlueCatbirdIntelListCommunities.Output {
    var items: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
    if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
    if let macroCategory, !macroCategory.isEmpty { items.append(URLQueryItem(name: "macroCategory", value: macroCategory)) }
    if let sceneSlug, !sceneSlug.isEmpty { items.append(URLQueryItem(name: "sceneSlug", value: sceneSlug)) }
    if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
    return try await getXRPC("blue.catbird.intel.listCommunities", queryItems: items)
  }

  public func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    try await getXRPC(
      "blue.catbird.intel.getCommunity",
      queryItems: [URLQueryItem(name: "communityId", value: String(communityId))]
    )
  }

  public func getClusterTrends(
    communityIds: [Int]?,
    sceneSlug: String?,
    scope: String,
    dedup: Bool,
    excludePolitical: Bool,
    includePosts: Bool,
    limit: Int,
    cursor: String?
  ) async throws -> ClusterTrendsOutput {
    var items: [URLQueryItem] = [
      URLQueryItem(name: "scope", value: scope),
      URLQueryItem(name: "dedup", value: dedup ? "true" : "false"),
      URLQueryItem(name: "excludePolitical", value: excludePolitical ? "true" : "false"),
      URLQueryItem(name: "includePosts", value: includePosts ? "true" : "false"),
      URLQueryItem(name: "limit", value: String(min(max(1, limit), 50)))
    ]
    if let communityIds, !communityIds.isEmpty {
      let joined = communityIds.prefix(30).map(String.init).joined(separator: ",")
      items.append(URLQueryItem(name: "communityIds", value: joined))
    }
    if let sceneSlug, !sceneSlug.isEmpty {
      items.append(URLQueryItem(name: "sceneSlug", value: sceneSlug))
    }
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await getXRPC("blue.catbird.intel.getClusterTrends", queryItems: items)
  }

  public func getClusterTrendFeed(
    trendId: String,
    limit: Int,
    cursor: String?
  ) async throws -> ClusterTrendFeedOutput {
    var items: [URLQueryItem] = [
      URLQueryItem(name: "trendId", value: trendId),
      URLQueryItem(name: "limit", value: String(min(max(1, limit), 100)))
    ]
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await getXRPC("blue.catbird.intel.getClusterTrendFeed", queryItems: items)
  }

  public func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String],
    maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    let dids = seedFollowDIDs.compactMap { try? DID(didString: $0) }
    return try await postXRPC(
      "blue.catbird.onboarding.getCalibrationSwipes",
      body: BlueCatbirdOnboardingGetCalibrationSwipes.Input(
        selections: selections,
        seedFollowDids: dids.isEmpty ? nil : dids,
        maxSwipes: maxSwipes
      )
    )
  }

  public func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
    try await postXRPC(
      "blue.catbird.onboarding.previewTimeline",
      body: BlueCatbirdOnboardingPreviewTimeline.Input(
        selections: selections,
        swipes: swipes.isEmpty ? nil : swipes,
        controls: controls,
        limit: limit
      )
    )
  }

  public func solveBundle(
    input: BlueCatbirdOnboardingSolveBundle.Input
  ) async throws -> BlueCatbirdOnboardingSolveBundle.Output {
    try await postXRPC("blue.catbird.onboarding.solveBundle", body: input)
  }

  public func hydratePosts(
    uris: [ATProtocolURI],
    attributionByURI: [String: PostAttributionMetadata]
  ) async -> [HydratedSamplePost] {
    await LiveCatbirdIntelligenceService.hydratePostsWithClient(
      client: publicAppViewClient,
      cache: cache,
      currentUserDID: currentUserDID,
      uris: uris,
      attributionByURI: attributionByURI,
      interBatchDelayMs: 260
    )
  }

  public func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] {
    await LiveCatbirdIntelligenceService.hydrateProfilesWithClient(
      client: publicAppViewClient,
      cache: cache,
      currentUserDID: currentUserDID,
      dids: dids,
      interBatchDelayMs: 260
    )
  }

  public func hydrateFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]
  ) async -> [HydratedFeedOption] {
    await LiveCatbirdIntelligenceService.hydrateFeedsWithClient(
      client: publicAppViewClient,
      cache: cache,
      recommended: recommended,
      interBatchDelayMs: 260
    )
  }

  public func hydrateStarterPacks(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]
  ) async -> [HydratedStarterPackOption] {
    await LiveCatbirdIntelligenceService.hydrateStarterPacksWithClient(
      client: publicAppViewClient,
      cache: cache,
      recommended: recommended,
      interBatchDelayMs: 260
    )
  }

  @MainActor
  public func commitLineup(
    followDIDs: [String],
    originalsOnlyDIDs: Set<String>,
    pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt {
    let batchCount = followDIDs.isEmpty
      ? 0
      : (followDIDs.count + LiveCatbirdIntelligenceService.maxBatchSize - 1) / LiveCatbirdIntelligenceService.maxBatchSize
    let activeOriginalsOnly = originalsOnlyDIDs.intersection(Set(followDIDs))
    if let appState,
       !currentUserDID.isEmpty,
       !appState.isAccountSwitchSuspended,
       appState.userDID == currentUserDID,
       appState.feedFilterSettings.accountDID == currentUserDID,
       !activeOriginalsOnly.isEmpty {
      appState.feedFilterSettings.mergeMutedRepostAuthors(activeOriginalsOnly)
    }
    return OnboardingCommitReceipt(
      followedCount: followDIDs.count,
      batchCount: batchCount,
      originalsOnlyCount: activeOriginalsOnly.count,
      pinnedFeedsCount: pinnedFeedURIs.count
    )
  }
}
#endif
