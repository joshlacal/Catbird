import Foundation
import Observation
import Petrel
import PetrelCatbird

extension CommunityVisibility {
  struct Request: Sendable {
    static let maximumExamples = 16
    var posts: [ATProtocolURI] = []
    var people: [DID] = []
    var feeds: [BlueCatbirdOnboardingDefs.RecommendedFeed] = []
    var starterPacks: [BlueCatbirdOnboardingDefs.RecommendedStarterPack] = []
    var rendersNativePosts = false

    static func detail(_ detail: BlueCatbirdIntelGetCommunity.Output) -> Self {
      let community = detail.community
      let id = community.communityId
      let posts = detail.samplePosts.filter { $0.communityId == id }.map(\.post)
      let memberPosts = detail.members.compactMap { member -> ATProtocolURI? in
        guard let uri = member.samplePostUri, uri.authority == member.did.didString() else { return nil }
        return uri
      }
      // Load just the open page. One getPosts batch and one getProfiles batch,
      // plus a small number of optional resources with current online/list state.
      let examples = (posts + memberPosts + community.samplePostUris).filter {
        record($0, collection: "app.bsky.feed.post")
      }
      return Self(
        posts: Array(unique(examples).prefix(maximumExamples)),
        people: Array(unique(detail.members.map(\.did)).prefix(LiveCatbirdIntelligenceService.maxBatchSize)),
        feeds: unique(community.feedGeneratorUris).prefix(3).map {
          .init(uri: $0, communityId: id, communityTitle: community.title)
        },
        starterPacks: unique(community.starterPackUris).prefix(3).map {
          .init(uri: $0, communityId: id, communityTitle: community.title)
        })
    }
  }

  static func resolve(
    _ request: Request, for community: BlueCatbirdIntelDefs.CommunitySummary,
    service: any CatbirdIntelligenceServicing
  ) async -> Resolved {
    var resolved = await load(request, service: service)
    let samples = Dictionary(grouping: resolved.posts, by: \.authorDID).mapValues { $0.map(\.text) }
    resolved.people = CommunityMemberRelevanceClassifier.filterAndRankProfiles(
      resolved.people, for: community, postsByAuthorDID: samples)
    resolved.posts = diverseExamples(resolved.posts)
    let views = indexed(resolved.postViews) { $0.uri.uriString() }
    resolved.postViews = resolved.posts.compactMap { views[$0.uri] }
    return Task.isCancelled ? .interrupted : resolved
  }

  /// Re-read the exact approved identifiers. Never expand the review from the latest catalog.
  static func recheck(
    dids: [DID], feedURIs: [ATProtocolURI], service: any CatbirdIntelligenceServicing
  ) async throws -> Resolved {
    let result = await load(
      Request(
        people: unique(dids), feeds: unique(feedURIs).map { .init(uri: $0, communityId: 0, communityTitle: "") }),
      service: service)
    if result.rateLimited { throw CatbirdIntelligenceError.invalidResponse(429) }
    return result
  }

  private static func load(_ request: Request, service: any CatbirdIntelligenceServicing) async -> Resolved {
    guard !Task.isCancelled else { return .interrupted }
    if let live = service as? LiveCatbirdIntelligenceService {
      return await live.resolveCommunity(request)
    }
    // Deterministic UI fixtures return already-resolved presentation values. An
    // unavailable or public-only service cannot attest to signed-in eligibility.
    #if DEBUG
      guard !(service is UnavailableCatbirdIntelligenceService),
        !(service is LoopbackShowcaseIntelligenceService)
      else { return .interrupted }
      if request.rendersNativePosts,
        let source = (service as? any CommunityNativeExampleSource)?.nativeExample
      {
        return await CommunityNativeExampleFixture.resolve(request, account: source.account, client: source.client)
      }
      async let profiles = request.people.isEmpty ? [:] : service.hydrateProfiles(dids: request.people)
      async let posts = request.posts.isEmpty ? [] : service.hydratePosts(uris: request.posts, attributionByURI: [:])
      async let feeds = request.feeds.isEmpty ? [] : service.hydrateFeeds(recommended: request.feeds)
      let packRefs = request.starterPacks
      async let packs = packRefs.isEmpty ? [] : service.hydrateStarterPacks(recommended: packRefs)
      let (people, samples, generators, starterPacks) = await (profiles, posts, feeds, packs)
      guard !Task.isCancelled else { return .interrupted }
      let byURI = indexed(samples, by: \.uri)
      let feedsByURI = indexed(generators, by: \.uri)
      let packsByURI = indexed(starterPacks, by: \.uri)
      return Resolved(
        posts: request.posts.compactMap { uri in
          guard let sample = byURI[uri.uriString()], sample.authorDID == uri.authority,
            validHandle(sample.authorHandle), people[sample.authorDID]?.isBlockedOrMuted != true
          else { return nil }
          return sample
        },
        people: request.people.compactMap { visibleProfile(people[$0.didString()], for: $0.didString()) },
        feeds: request.feeds.compactMap { feedsByURI[$0.uri.uriString()] },
        starterPacks: request.starterPacks.compactMap { packsByURI[$0.uri.uriString()] })
    #else
      return .interrupted
    #endif
  }

  static func visibleProfile(
    _ profile: HydratedRecommendedProfile?, for did: String
  ) -> HydratedRecommendedProfile? {
    guard let profile, !profile.isBlockedOrMuted, profile.did == did,
      validHandle(profile.handle), !profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return profile
  }

  static func diverseExamples(_ posts: [HydratedSamplePost]) -> [HydratedSamplePost] {
    var authors = Set<String>()
    var seen = Set<String>()
    var first: [HydratedSamplePost] = []
    var remaining: [HydratedSamplePost] = []
    for post in posts where seen.insert(post.uri).inserted {
      if authors.insert(post.authorDID).inserted {
        first.append(post)
      } else {
        remaining.append(post)
      }
    }
    return first + remaining
  }

  static func unique<Value: Hashable>(_ input: [Value]) -> [Value] {
    var seen = Set<Value>()
    return input.filter { seen.insert($0).inserted }
  }

  /// Ambiguous duplicate records are not reliable evidence of the current state.
  static func indexed<Value, Key: Hashable>(_ values: [Value], by key: (Value) -> Key) -> [Key: Value] {
    var seen = Set<Key>()
    var result: [Key: Value] = [:]
    for value in values {
      let id = key(value)
      result[id] = seen.insert(id).inserted ? value : nil
    }
    return result
  }
}

/// One open page only. Each section finishes independently, but a post and
/// the stricter checks for a suggested author always share the same lookup.
@MainActor @Observable
final class CommunityReadingState {
  struct Key: Hashable {
    let revision: CommunityVisibility.Revision
    let epoch: UInt64
  }

  struct Checked: Identifiable {
    let id: Key
    var content: CommunityVisibility.Resolved
    let checkedAt: Date
    var feedsPending: Bool

    var canReview: Bool {
      !feedsPending && (!content.feeds.isEmpty || !content.people.isEmpty)
    }
  }

  enum Section: Hashable {
    case examples, feeds, starterPacks

    func references(in all: CommunityVisibility.Request) -> CommunityVisibility.Request? {
      switch self {
      case .examples:
        .init(posts: all.posts, people: all.people, rendersNativePosts: all.rendersNativePosts)
      case .feeds:
        all.feeds.isEmpty ? nil : .init(feeds: all.feeds)
      case .starterPacks:
        all.starterPacks.isEmpty ? nil : .init(starterPacks: all.starterPacks)
      }
    }
  }

  struct Attempt: Hashable {
    let key: Key
    let section: Section
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let retry: UInt64
  }

  private var current: Key?
  private var results: [Section: Checked] = [:]
  private var retries: [Section: UInt64] = [:]
  @ObservationIgnored private var active: [Section: UUID] = [:]
  @ObservationIgnored private var deletedDuringLookup = Set<String>()

  func attempt(_ section: Section, for key: Key) -> Attempt {
    Attempt(key: key, section: section, retry: retries[section, default: 0])
  }

  func checked(for key: Key) -> Checked? {
    guard current == key, var checked = results[.examples] else { return nil }
    let feeds = results[.feeds]?.content
    let packs = results[.starterPacks]?.content
    // The sheet freezes its choices. Wait for a declared feed lookup, even
    // before its task starts, but allow people after an empty or failed lookup.
    if feeds != nil { checked.feedsPending = false }
    checked.content.feeds = feeds?.feeds ?? []
    checked.content.feedsFailed = feeds?.feedsFailed ?? false
    checked.content.starterPacks = packs?.starterPacks ?? []
    checked.content.starterPacksFailed = packs?.starterPacksFailed ?? false
    return checked
  }

  func load(
    _ job: Attempt, references: CommunityVisibility.Request,
    isCurrent: () -> Bool,
    resolve: (CommunityVisibility.Request) async -> CommunityVisibility.Resolved
  ) async {
    let section = job.section
    guard !Task.isCancelled, job == attempt(section, for: job.key), isCurrent(),
      let request = section.references(in: references)
    else { return }
    if current != job.key {
      discard()
      current = job.key
    }
    guard results[section] == nil, active[section] == nil else { return }
    let id = UUID()
    active[section] = id
    var result = await resolve(request)
    guard active[section] == id else { return }
    active[section] = nil
    if section == .examples {
      result.removeDeletedExamples(deletedDuringLookup)
      deletedDuringLookup.removeAll()
    }
    guard !Task.isCancelled, current == job.key, isCurrent() else { return }
    results[section] = Checked(
      id: job.key, content: result, checkedAt: .now,
      feedsPending: section == .examples && !references.feeds.isEmpty)
  }

  func removeDeletedPost(_ value: String, for key: Key) {
    guard current == key, !key.revision.suspended, !key.revision.account.isEmpty,
      let uri = try? ATProtocolURI(uriString: value),
      CommunityVisibility.record(uri, collection: "app.bsky.feed.post"), value == uri.uriString()
    else { return }
    if var checked = results[.examples] {
      guard checked.content.removeDeletedExamples([value]) else { return }
      results[.examples] = checked
    } else if active[.examples] != nil {
      // Quote IDs are unknown until lookup completes. Keep only this in-flight
      // window, bounded by one post and one possible quote per sample.
      deletedDuringLookup.insert(value)
      if deletedDuringLookup.count > 2 * CommunityVisibility.Request.maximumExamples {
        active[.examples] = nil
        deletedDuringLookup.removeAll()
        retry(.examples)
      }
    }
  }

  func retrySuggestions(for key: Key) {
    guard let checked = checked(for: key) else { return }
    if checked.content.feedsFailed { retry(.feeds) }
    if checked.content.starterPacksFailed { retry(.starterPacks) }
  }

  private func retry(_ section: Section) {
    results[section] = nil
    retries[section, default: 0] &+= 1
  }

  func discard() {
    current = nil
    active.removeAll()
    deletedDuringLookup.removeAll()
    results.removeAll()
  }
}
