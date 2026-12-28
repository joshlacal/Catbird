import Foundation
import Petrel
import PetrelCatbird

extension CommunityVisibility {
  /// Only explicit request failures offer Retry. Successful lookups may omit
  /// unavailable records without disclosing which item was removed or hidden.
  struct Batch<Value: Sendable>: Sendable {
    var records: [Value] = []
    var failed = false
    var rateLimited = false
  }

  struct Lookup: Sendable {
    var posts = Batch<AppBskyFeedDefs.PostView>()
    var quotes = Batch<AppBskyFeedDefs.PostView>()
    var people = Batch<AppBskyActorDefs.ProfileViewDetailed>()
    var feeds = Batch<AppBskyFeedDefs.GeneratorView>()
    var starterPacks = Batch<AppBskyGraphDefs.StarterPackView>()

    func resolve(_ request: Request, viewer: Viewer) -> Resolved {
      let actors = indexed(people.records, by: \.did)
      let examples = indexed(posts.records, by: \.uri)
      let embedded = indexed(quotes.records, by: \.uri)
      let generators = indexed(feeds.records, by: \.uri)
      let packs = indexed(starterPacks.records, by: \.uri)
      var result = Resolved(
        postsFailed: posts.failed || quotes.failed, peopleFailed: people.failed,
        feedsFailed: feeds.failed, starterPacksFailed: starterPacks.failed,
        rateLimited: posts.rateLimited || quotes.rateLimited || people.rateLimited || feeds.rateLimited
          || starterPacks.rateLimited)
      let members = Set(request.people)
      for did in unique(request.people) {
        if let actor = actors[did], let profile = viewer.profile(actor) {
          result.people.append(profile)
        }
      }
      for uri in unique(request.posts) {
        guard let view = examples[uri],
          let post = viewer.post(view, quotes: embedded, rendersNativePosts: request.rendersNativePosts)
        else { continue }
        // If this author was also a suggested person, prefer the stricter
        // outcome when a deletion or new block raced the two reads.
        if members.contains(view.author.did), !result.people.contains(where: { $0.did == post.authorDID }) {
          // The viewer is excluded from follow suggestions even if their own
          // example is eligible. Require both records to pass independently.
          guard request.rendersNativePosts, post.authorDID == viewer.account, let actor = actors[view.author.did],
            viewer.allows(actor, handle: actor.handle.value, viewer: actor.viewer, nativeExampleAuthor: true)
          else { continue }
        }
        result.postViews.append(view)
        result.posts.append(post)
      }
      for ref in request.feeds {
        if let feed = generators[ref.uri], let option = viewer.feed(feed, title: ref.communityTitle) {
          result.feeds.append(option)
        }
      }
      for ref in request.starterPacks {
        if let pack = packs[ref.uri], let option = viewer.starterPack(pack, title: ref.communityTitle) {
          result.starterPacks.append(option)
        }
      }
      return result
    }
  }

  /// A bounded lane per resource type. No response enters a reusable content
  /// cache, and each new batch rechecks the original authenticated client.
  static func fetch(
    _ request: Request, client: ATProtoClient, isCurrent: @escaping @Sendable () async -> Bool
  ) async -> Lookup {
    async let examples = fetchPosts(request.posts, client: client, isCurrent: isCurrent)
    async let people: Batch<AppBskyActorDefs.ProfileViewDetailed> = batches(
      unique(request.people), isCurrent: isCurrent
    ) { dids in
      let actors = try dids.map { try ATIdentifier(string: $0.didString()) }
      let (code, response) = try await client.app.bsky.actor.getProfiles(input: .init(actors: actors))
      return code == 200 ? response?.profiles : nil
    }
    async let feeds: Batch<AppBskyFeedDefs.GeneratorView> = batches(
      unique(request.feeds.map(\.uri)).filter { record($0, collection: "app.bsky.feed.generator") },
      size: 1, isCurrent: isCurrent
    ) { batch in
      let (code, response) = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: batch[0]))
      guard code == 200, let response, response.view.uri == batch[0] else { return nil }
      return response.isOnline && response.isValid ? [response.view] : []
    }
    async let packs: Batch<AppBskyGraphDefs.StarterPackView> = batches(
      unique(request.starterPacks.map(\.uri)).filter { record($0, collection: "app.bsky.graph.starterpack") },
      size: 1, isCurrent: isCurrent
    ) { batch in
      // getStarterPacks returns basic views without the backing list's opt-out state.
      let (code, response) = try await client.app.bsky.graph.getStarterPack(input: .init(starterPack: batch[0]))
      guard code == 200, let pack = response?.starterPack, pack.uri == batch[0] else { return nil }
      return [pack]
    }
    let posts = await examples
    let requested = Set(request.posts)
    let quoted = posts.records.compactMap { view in
      requested.contains(view.uri) ? PostModerationPresentation.quotedRecord(in: view)?.uri : nil
    }
    let quotes: Batch<AppBskyFeedDefs.PostView> =
      posts.rateLimited ? Batch(failed: true) : await fetchPosts(quoted, client: client, isCurrent: isCurrent)
    return await Lookup(posts: posts, quotes: quotes, people: people, feeds: feeds, starterPacks: packs)
  }

  private static func fetchPosts(
    _ uris: [ATProtocolURI], client: ATProtoClient, isCurrent: @Sendable () async -> Bool
  ) async -> Batch<AppBskyFeedDefs.PostView> {
    await batches(
      unique(uris).filter { record($0, collection: "app.bsky.feed.post") }, isCurrent: isCurrent
    ) { batch in
      let (code, response) = try await client.app.bsky.feed.getPosts(input: .init(uris: batch))
      return code == 200 ? response?.posts : nil
    }
  }

  static func batches<Input: Sendable, Value: Sendable>(
    _ keys: [Input], size: Int = LiveCatbirdIntelligenceService.maxBatchSize,
    isCurrent: @Sendable () async -> Bool,
    fetch: @Sendable ([Input]) async throws -> [Value]?
  ) async -> Batch<Value> {
    var batch = Batch<Value>()
    for start in stride(from: 0, to: keys.count, by: size) {
      guard !Task.isCancelled, await isCurrent() else { return Batch(failed: true) }
      let slice = Array(keys[start..<min(start + size, keys.count)])
      do {
        if let values = try await fetch(slice) {
          batch.records.append(contentsOf: values)
        } else {
          batch.failed = true
        }
      } catch {
        batch.failed = true
        if UserFacingError.kind(of: error) == .rateLimited {
          batch.rateLimited = true
          break
        }
      }
    }
    return batch
  }
}
