import Foundation
import Petrel
import PetrelCatbird

// MARK: - Catbird's own feeds

/// Catbird's own feed generators. Topic feeds are not listed here: the intelligence catalog attaches
/// them to groups (`feedGeneratorUris`), so a new topic needs no app release.
public enum OnboardingFirstPartyFeeds {
  public static let publisherDID = "did:plc:xg4h4n7w5mh3m4uoi27me4hh"
  public static let creatorHandle = "catbird.blue"
  public static let discoverFeedURI = uri(forSlug: "discover")
  public static let forYouFeedURI = uri(forSlug: "for-you")

  private static let generatorPrefix = "at://\(publisherDID)/app.bsky.feed.generator/"

  public static func uri(forSlug slug: String) -> String { generatorPrefix + slug }

  /// The record key of a Catbird feed URI, or nil for anyone else's feed.
  public static func slug(for uri: String) -> String? {
    let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix(generatorPrefix) else { return nil }
    let slug = String(trimmed.dropFirst(generatorPrefix.count))
    return slug.isEmpty ? nil : slug
  }

  /// A Catbird topic feed: one of ours, other than the general Discover and For You feeds.
  public static func isTopicFeed(_ uri: String) -> Bool {
    guard let slug = slug(for: uri) else { return false }
    return slug != "discover" && slug != "for-you"
  }

  /// Any valid `app.bsky.feed.generator` AT-URI suitable as a community or searched topic feed,
  /// excluding Catbird's general Discover and For You feeds.
  public static func isGeneratorTopicFeed(_ uri: String) -> Bool {
    let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("at://"), trimmed.contains("/app.bsky.feed.generator/") else {
      return false
    }
    if let slug = slug(for: trimmed) {
      return slug != "discover" && slug != "for-you"
    }
    return true
  }

  /// Offline metadata for Discover and For You, the only feeds onboarding offers without a catalog.
  public static func builtInHydratedFeed(
    for uri: String,
    preferredCommunityTitle: String? = nil
  ) -> HydratedFeedOption? {
    let community = preferredCommunityTitle.flatMap { $0.isEmpty ? nil : $0 }
    switch slug(for: uri) {
    case "discover":
      return HydratedFeedOption(
        uri: discoverFeedURI,
        displayName: String(localized: "Catbird Discover", comment: "Display name for Catbird Discover feed."),
        creatorHandle: creatorHandle,
        description: String(
          localized: "Recent posts across your selected topics and public Bluesky groups.",
          comment: "Description for Catbird Discover feed in onboarding."
        ),
        avatarURL: nil,
        likeCount: 0,
        communityTitle: community
          ?? String(localized: "Catbird Discovery", comment: "Default attribution label for Catbird Discover feed.")
      )
    case "for-you":
      return HydratedFeedOption(
        uri: forYouFeedURI,
        displayName: String(localized: "For You", comment: "Display name for Catbird For You feed."),
        creatorHandle: creatorHandle,
        description: String(
          localized: "Posts from accounts and topics you interact with.",
          comment: "Description for Catbird For You feed in onboarding."
        ),
        avatarURL: nil,
        likeCount: 0,
        communityTitle: community
          ?? String(localized: "Catbird Personal", comment: "Default attribution label for Catbird For You feed.")
      )
    default:
      return nil
    }
  }
}

// MARK: - Topic feeds from the catalog

/// A Catbird topic feed offered in onboarding, taken from the groups the catalog returned.
public struct OnboardingTopicFeed: Identifiable, Hashable, Sendable {
  public let uri: String
  /// The feed's own name once hydrated; until then the title of the group that carries it.
  public let title: String
  public let symbolName: String
  /// The group the feed came from, used as its attribution in Feeds & Accounts.
  public let communityTitle: String

  public var id: String { uri }
  public var slug: String {
    OnboardingFirstPartyFeeds.slug(for: uri)
      ?? uri.split(separator: "/").last.map(String.init)
      ?? uri
  }

  public init(uri: String, title: String, symbolName: String, communityTitle: String) {
    self.uri = uri
    self.title = title
    self.symbolName = symbolName
    self.communityTitle = communityTitle
  }

  /// Topic feeds attached to `communities`, in group order, without duplicates.
  /// Set `includeExternalGenerators` to surface community-linked third-party generators alongside Catbird feeds.
  static func collect(
    from communities: [BlueCatbirdIntelDefs.CommunitySummary],
    names: [String: String],
    includeExternalGenerators: Bool = false,
    limit: Int = .max
  ) -> [OnboardingTopicFeed] {
    var out: [OnboardingTopicFeed] = []
    var seen = Set<String>()
    for community in communities {
      for generator in community.feedGeneratorUris {
        let uri = generator.uriString()
        let allowed =
          includeExternalGenerators
          ? OnboardingFirstPartyFeeds.isGeneratorTopicFeed(uri)
          : OnboardingFirstPartyFeeds.isTopicFeed(uri)
        guard allowed, seen.insert(uri).inserted else { continue }
        out.append(
          OnboardingTopicFeed(
            uri: uri,
            title: names[uri] ?? community.title,
            symbolName: community.symbolName,
            communityTitle: community.title
          )
        )
        if out.count >= limit { return out }
      }
    }
    return out
  }
}

// MARK: - Bluesky interests

/// Bluesky's interest ids for a catalog group, from the catalog's macro category. Bluesky uses these
/// for its own suggestions; the categories are the catalog's fixed top-level taxonomy.
enum OnboardingInterestBridge {
  static func blueskyInterestIDs(forMacroCategory category: String) -> [String] {
    switch category {
    case "cities_craft_food": ["food", "art"]
    case "film_tv_anime": ["tv", "movies"]
    case "science_nature": ["science", "nature"]
    case "arts_illustration": ["art", "photography"]
    case "books_writing_comics": ["books", "comics", "writers"]
    case "software_ai_tech": ["tech", "dev"]
    case "games_interactive": ["gaming"]
    case "music_audio": ["music"]
    case "sports_motorsport": ["sports"]
    case "queer_fandom_hangout": ["culture"]
    case "news_civics_history": ["news", "education"]
    default: []
    }
  }
}
