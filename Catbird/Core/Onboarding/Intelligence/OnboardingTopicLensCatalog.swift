import Foundation
import Petrel
import PetrelCatbird

// MARK: - Canonical Catbird Topic Lenses & Feed Fallback Registry

/// Canonical registry of first-party Catbird Topic Lenses and discovery feeds on
/// `did:plc:xg4h4n7w5mh3m4uoi27me4hh`, shared across `feed-proto`, `catbird-intel`, and Catbird iOS.
public enum OnboardingTopicLens: String, CaseIterable, Identifiable, Hashable, Sendable {
  case interiorHome = "topic-interior-home"
  case houseplantsGarden = "topic-houseplants-garden"
  case chickensHomestead = "topic-chickens-homestead"
  case streamingTV = "topic-streaming-tv"
  case cozyTV = "topic-cozy-tv"
  case craftsMakers = "topic-crafts-makers"
  case homeCooking = "topic-home-cooking"

  public var id: String { rawValue }
  public var slug: String { rawValue }

  public var feedURI: String {
    "at://\(OnboardingTopicLensCatalog.publisherDID)/app.bsky.feed.generator/\(rawValue)"
  }

  public var displayName: String {
    switch self {
    case .interiorHome:
      String(localized: "Interior Design & Home Decor", comment: "Canonical Catbird Topic Lens feed title.")
    case .houseplantsGarden:
      String(localized: "Houseplants, Flowers & Gardening", comment: "Canonical Catbird Topic Lens feed title.")
    case .chickensHomestead:
      String(localized: "Backyard Chickens & Homesteading", comment: "Canonical Catbird Topic Lens feed title.")
    case .streamingTV:
      String(localized: "Netflix & Streaming TV", comment: "Canonical Catbird Topic Lens feed title.")
    case .cozyTV:
      String(localized: "Cozy TV, Bake Off & Reality", comment: "Canonical Catbird Topic Lens feed title.")
    case .craftsMakers:
      String(localized: "Fiber Arts, Sewing & Makers", comment: "Canonical Catbird Topic Lens feed title.")
    case .homeCooking:
      String(localized: "Home Cooking & Baking", comment: "Canonical Catbird Topic Lens feed title.")
    }
  }

  public var shortChipTitle: String {
    switch self {
    case .interiorHome:
      String(localized: "Interior & Home", comment: "Short chip label for Interior Design & Home Decor topic lens.")
    case .houseplantsGarden:
      String(localized: "Houseplants & Garden", comment: "Short chip label for Houseplants & Gardening topic lens.")
    case .chickensHomestead:
      String(localized: "Chickens & Homestead", comment: "Short chip label for Backyard Chickens & Homesteading topic lens.")
    case .streamingTV:
      String(localized: "Netflix & TV", comment: "Short chip label for Netflix & Streaming TV topic lens.")
    case .cozyTV:
      String(localized: "Cozy TV & Bake Off", comment: "Short chip label for Cozy TV & Bake Off topic lens.")
    case .craftsMakers:
      String(localized: "Sewing & Makers", comment: "Short chip label for Fiber Arts, Sewing & Makers topic lens.")
    case .homeCooking:
      String(localized: "Cooking & Baking", comment: "Short chip label for Home Cooking & Baking topic lens.")
    }
  }

  public var feedDescription: String {
    switch self {
    case .interiorHome:
      String(
        localized: "Interior design, room makeovers, renovations, mid-century styling, and home architecture.",
        comment: "Description for the Interior Design & Home Decor topic lens feed."
      )
    case .houseplantsGarden:
      String(
        localized: "Houseplants, orchids, succulents, dahlias, native plants, and flower or kitchen gardening.",
        comment: "Description for the Houseplants, Flowers & Gardening topic lens feed."
      )
    case .chickensHomestead:
      String(
        localized: "Backyard chickens, laying hens, coops, flock care, beekeeping, waterfowl, and hobby farms.",
        comment: "Description for the Backyard Chickens & Homesteading topic lens feed."
      )
    case .streamingTV:
      String(
        localized: "Netflix, Bridgerton, Severance, Stranger Things, The Diplomat, mysteries, and streaming series.",
        comment: "Description for the Netflix & Streaming TV topic lens feed."
      )
    case .cozyTV:
      String(
        localized: "Great British Bake Off, comfort British mysteries, Survivor, Bravo, and reality TV.",
        comment: "Description for the Cozy TV, Bake Off & Reality topic lens feed."
      )
    case .craftsMakers:
      String(
        localized: "Quilting, knitting, crochet, home sewing, dressmaking, pottery, ceramics, and woodworking.",
        comment: "Description for the Fiber Arts, Sewing & Makers topic lens feed."
      )
    case .homeCooking:
      String(
        localized: "Sourdough, weeknight recipes, home cooking, baking, pastry, and cookbooks.",
        comment: "Description for the Home Cooking & Baking topic lens feed."
      )
    }
  }

  public var communityTitle: String {
    switch self {
    case .interiorHome, .craftsMakers, .homeCooking:
      String(localized: "Home, Craft & Food", comment: "Category attribution label for home, craft, and cooking topic lenses.")
    case .houseplantsGarden, .chickensHomestead:
      String(localized: "Nature & Homestead", comment: "Category attribution label for garden and homestead topic lenses.")
    case .streamingTV, .cozyTV:
      String(localized: "Film & TV", comment: "Category attribution label for TV and streaming topic lenses.")
    }
  }

  public var symbolName: String {
    switch self {
    case .interiorHome: "lamp.table.fill"
    case .houseplantsGarden: "leaf.fill"
    case .chickensHomestead: "bird.fill"
    case .streamingTV: "play.tv.fill"
    case .cozyTV: "tv.fill"
    case .craftsMakers: "scissors"
    case .homeCooking: "fork.knife"
    }
  }

  public var macroCategory: OnboardingMacroCategory {
    switch self {
    case .interiorHome, .craftsMakers, .homeCooking:
      .citiesCraftFood
    case .houseplantsGarden, .chickensHomestead:
      .scienceNature
    case .streamingTV, .cozyTV:
      .filmTVAnime
    }
  }

  public var blueskyInterestIDs: [String] {
    switch self {
    case .interiorHome: ["art", "culture"]
    case .houseplantsGarden: ["nature"]
    case .chickensHomestead: ["animals", "nature"]
    case .streamingTV: ["tv", "movies"]
    case .cozyTV: ["tv", "culture"]
    case .craftsMakers: ["art"]
    case .homeCooking: ["food"]
    }
  }
}

public enum OnboardingTopicLensCatalog {
  public static let publisherDID = "did:plc:xg4h4n7w5mh3m4uoi27me4hh"
  public static let creatorHandle = "catbird.blue"
  public static let discoverFeedURI = "at://\(publisherDID)/app.bsky.feed.generator/discover"
  public static let forYouFeedURI = "at://\(publisherDID)/app.bsky.feed.generator/for-you"

  private static let chickenPolysemyExclusions: [String] = [
    "rooster teeth",
    "chicken nugget",
    "chicken sandwich",
    "fried chicken",
    "rotisserie chicken",
    "chicken wing",
    "chicken tender",
    "chicken parm",
    "chicken salad",
    "butter chicken",
    "orange chicken",
    "anaheim ducks",
    "oregon ducks",
    "mighty ducks",
  ]

  /// Built-in metadata fallback for Catbird `discover`, `for-you`, and `topic-*` feeds whenever
  /// `app.bsky.feed.getFeedGenerators` omits unpublished records or runs offline in Simulator/tests.
  public static func builtInHydratedFeed(
    for uri: String,
    preferredCommunityTitle: String? = nil
  ) -> HydratedFeedOption? {
    let normalized = uri.trimmingCharacters(in: .whitespacesAndNewlines)
    let prefix = "at://\(publisherDID)/app.bsky.feed.generator/"
    guard normalized.hasPrefix(prefix) else { return nil }
    let rkey = String(normalized.dropFirst(prefix.count))

    if rkey == "discover" {
      let community = nonEmptyTitle(preferredCommunityTitle)
        ?? String(localized: "Catbird Discovery", comment: "Default attribution label for Catbird Discover feed.")
      return HydratedFeedOption(
        uri: normalized,
        displayName: String(localized: "Catbird Discover", comment: "Display name for Catbird's flagship Discover feed."),
        creatorHandle: creatorHandle,
        description: String(
          localized: "Fresh, spam-filtered highlights blended from your topics, scenes, and trusted voices.",
          comment: "Description for Catbird Discover feed in onboarding."
        ),
        avatarURL: nil,
        likeCount: 0,
        communityTitle: community
      )
    }

    if rkey == "for-you" {
      let community = nonEmptyTitle(preferredCommunityTitle)
        ?? String(localized: "Catbird Personal", comment: "Default attribution label for Catbird For You feed.")
      return HydratedFeedOption(
        uri: normalized,
        displayName: String(localized: "For You", comment: "Display name for Catbird For You feed."),
        creatorHandle: creatorHandle,
        description: String(
          localized: "Personalized posts ranked from creators and communities you engage with most.",
          comment: "Description for Catbird For You feed in onboarding."
        ),
        avatarURL: nil,
        likeCount: 0,
        communityTitle: community
      )
    }

    guard let lens = OnboardingTopicLens(rawValue: rkey) else { return nil }
    let community = nonEmptyTitle(preferredCommunityTitle) ?? lens.communityTitle
    return HydratedFeedOption(
      uri: lens.feedURI,
      displayName: lens.displayName,
      creatorHandle: creatorHandle,
      description: lens.feedDescription,
      avatarURL: nil,
      likeCount: 0,
      communityTitle: community
    )
  }

  /// Matches user free-text topics or search queries (e.g. "interior decorators", "chicken news",
  /// "Netflix mysteries") to canonical Catbird Topic Lenses while excluding polysemy traps.
  public static func matchLenses(forQuery rawQuery: String) -> [OnboardingTopicLens] {
    let text = normalizeSearchText(rawQuery)
    guard text.count >= 2 else { return [] }
    let words = Set(text.split(separator: " ").map(String.init))

    var matched: [OnboardingTopicLens] = []

    if matchesAnyPhrase(
      text: text,
      words: words,
      phrases: [
        "interior design", "interior decor", "home decor", "room makeover", "mid century",
        "midcentury", "home styling", "living room",
      ],
      wordPrefixes: ["interior", "decorat", "renovat", "architect", "furnitur"]
    ) {
      matched.append(.interiorHome)
    }

    if matchesAnyPhrase(
      text: text,
      words: words,
      phrases: [
        "house plant", "native plant", "flower farm", "kitchen garden", "flower garden",
      ],
      wordPrefixes: [
        "houseplant", "orchid", "succulent", "dahlia", "garden", "botan", "monstera", "perennial",
      ]
    ) || words.contains("plants") || words.contains("flowers") {
      matched.append(.houseplantsGarden)
    }

    let excludedChickenPolysemy = chickenPolysemyExclusions.contains { text.contains($0) }
    if !excludedChickenPolysemy,
       matchesAnyPhrase(
         text: text,
         words: words,
         phrases: [
           "backyard chicken", "chicken news", "laying hen", "chicken coop", "hobby farm",
           "backyard flock", "home grower",
         ],
         wordPrefixes: [
           "chicken", "poultry", "homestead", "beekeep", "apiar", "waterfowl",
         ]
       ) || words.contains("hens") || words.contains("coops") || words.contains("flock")
    {
      matched.append(.chickensHomestead)
    }

    if matchesAnyPhrase(
      text: text,
      words: words,
      phrases: [
        "stranger things", "the diplomat", "nobody wants this", "squid game", "love is blind",
        "streaming tv", "streaming show", "streaming series", "netflix show", "netflix series",
        "netflix myster", "prestige tv", "the rookie", "tv fandom",
      ],
      wordPrefixes: [
        "netflix", "bridgerton", "severance", "outlander", "polin",
      ]
    ) || words.contains("wednesday") || words.contains("streaming") {
      matched.append(.streamingTV)
    }

    if matchesAnyPhrase(
      text: text,
      words: words,
      phrases: [
        "bake off", "british bake", "cozy tv", "comfort tv", "british tv", "british myster",
        "reality tv", "uk reality",
      ],
      wordPrefixes: ["gbbo", "survivor", "taskmaster"]
    ) || words.contains("bravo") || words.contains("traitors") {
      matched.append(.cozyTV)
    }

    if matchesAnyPhrase(
      text: text,
      words: words,
      phrases: [
        "fiber art", "home sewing", "cross stitch", "needle felt",
      ],
      wordPrefixes: [
        "quilt", "knit", "crochet", "sewing", "dressmak", "potter", "ceramic", "woodwork",
        "embroider", "yarn",
      ]
    ) || words.contains("sew") || words.contains("crafts") {
      matched.append(.craftsMakers)
    }

    if matchesAnyPhrase(
      text: text,
      words: words,
      phrases: [
        "home cooking", "bread baking", "weeknight dinner", "recipe",
      ],
      wordPrefixes: [
        "sourdough", "cookbook", "baking", "pastry", "recipes",
      ]
    ) || words.contains("cooking") || words.contains("baker") {
      matched.append(.homeCooking)
    }

    return matched
  }

  /// Matches a live community summary's title, scene metadata, and curated tags to Topic Lenses.
  public static func matchLenses(
    forCommunity community: BlueCatbirdIntelDefs.CommunitySummary
  ) -> [OnboardingTopicLens] {
    let corpus = (
      [community.title, community.sceneTitle, community.sceneSlug] + community.curatedListTags
    ).joined(separator: " ")
    return matchLenses(forQuery: corpus)
  }

  /// Infers canonical `BlueskyInterests` IDs from a user topic and its matched Topic Lenses.
  public static func inferredBlueskyInterestIDs(
    forTopic rawTopic: String,
    matchedLenses: [OnboardingTopicLens]
  ) -> [String] {
    var ordered: [String] = []
    var seen = Set<String>()
    func appendID(_ id: String) {
      if seen.insert(id).inserted {
        ordered.append(id)
      }
    }

    if let direct = BlueskyInterests.normalizedID(rawTopic) {
      appendID(direct)
    }
    for lens in matchedLenses {
      for id in lens.blueskyInterestIDs {
        appendID(id)
      }
    }

    let text = normalizeSearchText(rawTopic)
    let words = Set(text.split(separator: " ").map(String.init))
    let keywordMap: [(prefixes: [String], interest: String)] = [
      (["swift", "ios", "xcode", "rust", "linux", "python", "coding", "developer"], "dev"),
      (["tech", "ai", "gadget", "hardware"], "tech"),
      (["game", "gaming", "indiegame", "nintendo", "playstation", "steam"], "gaming"),
      (["book", "novel", "scifi", "sci fi", "reading", "author", "fantasy"], "books"),
      (["comic", "manga", "webtoon"], "comics"),
      (["photo", "camera", "analog", "leica"], "photography"),
      (["music", "jazz", "synth", "vinyl", "indie rock", "album"], "music"),
      (["movie", "cinema", "film", "letterboxd"], "movies"),
      (["tv", "show", "series", "television", "sitcom", "mystery"], "tv"),
      (["astronomy", "space", "physics", "biology", "science", "math"], "science"),
      (["bird", "wildlife", "ecology", "forest", "hike", "plant", "garden"], "nature"),
      (["cat", "dog", "pet", "kitten", "puppy", "chicken"], "animals"),
      (["cook", "food", "bake", "coffee", "tea", "ramen"], "food"),
      (["paint", "illustrat", "sketch", "design", "interior", "craft", "quilt"], "art"),
      (["sport", "soccer", "football", "basketball", "baseball", "f1", "running"], "sports"),
    ]
    for entry in keywordMap {
      let hit = entry.prefixes.contains { prefix in
        if prefix.contains(" ") {
          return text.contains(prefix)
        }
        return words.contains(where: { $0.hasPrefix(prefix) })
      }
      if hit {
        appendID(entry.interest)
      }
    }

    return ordered
  }

  private static func nonEmptyTitle(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private static func normalizeSearchText(_ raw: String) -> String {
    let lowered = raw.lowercased()
    var scalars = String.UnicodeScalarView()
    var lastWasSpace = true
    for scalar in lowered.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) {
        scalars.append(scalar)
        lastWasSpace = false
      } else if !lastWasSpace {
        scalars.append(" ")
        lastWasSpace = true
      }
    }
    return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func matchesAnyPhrase(
    text: String,
    words: Set<String>,
    phrases: [String],
    wordPrefixes: [String]
  ) -> Bool {
    if phrases.contains(where: { text.contains($0) }) {
      return true
    }
    return wordPrefixes.contains { prefix in
      words.contains(where: { $0.hasPrefix(prefix) })
    }
  }
}
