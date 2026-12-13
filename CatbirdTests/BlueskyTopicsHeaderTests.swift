import Foundation
import Petrel
import SwiftData
import Testing
@testable import Catbird

@Suite("x-atproto-bsky-topics header", .serialized)
struct BlueskyTopicsHeaderTests {
  init() { BlueskyTopicsHeader.resetForTesting() }

  @Test("builds Bluesky's comma-separated tag list from saved interests")
  func valueFormat() {
    #expect(BlueskyTopicsHeader.value(for: ["art", "dev", "music"]) == "art,dev,music")
    // Legacy title-case labels map to Bluesky ids; unknown tags and duplicates are dropped.
    #expect(BlueskyTopicsHeader.value(for: ["Technology", "tech", "not-a-topic", "Video Games"]) == "tech,gaming")
    #expect(BlueskyTopicsHeader.value(for: []) == nil)
    #expect(BlueskyTopicsHeader.value(for: ["not-a-topic"]) == nil)
  }

  @Test("keeps one value per account and clears it when interests are emptied")
  func perAccountStore() {
    BlueskyTopicsHeader.update(accountDID: "did:plc:alice", interests: ["music"])
    BlueskyTopicsHeader.update(accountDID: "did:plc:bob", interests: ["sports", "news"])
    #expect(BlueskyTopicsHeader.headerValue(accountDID: "did:plc:alice") == "music")
    #expect(BlueskyTopicsHeader.headerValue(accountDID: "did:plc:bob") == "sports,news")
    #expect(BlueskyTopicsHeader.headerValue(accountDID: nil) == nil)
    BlueskyTopicsHeader.update(accountDID: "did:plc:alice", interests: [])
    #expect(BlueskyTopicsHeader.headerValue(accountDID: "did:plc:alice") == nil)
  }

  @Test("goes only to feeds published by Bluesky or catbird.blue")
  func feedScope() {
    #expect(BlueskyTopicsHeader.appliesToFeed(
      "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot"))
    #expect(BlueskyTopicsHeader.appliesToFeed(
      "at://did:plc:xg4h4n7w5mh3m4uoi27me4hh/app.bsky.feed.generator/discover"))
    #expect(!BlueskyTopicsHeader.appliesToFeed(
      "at://did:plc:someoneelse0000000000000/app.bsky.feed.generator/cats"))
    #expect(!BlueskyTopicsHeader.appliesToFeed("not a uri"))
  }

  @Test("is set on launch from complete saved preferences, before any save")
  @MainActor
  func launchFromSavedPreferences() async throws {
    let container = try ModelContainer(
      for: Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    let context = ModelContext(container)
    let did = "did:plc:topics-launch-fixture"
    let local = Preferences(accountDID: did)
    let feed = "at://did:plc:xg4h4n7w5mh3m4uoi27me4hh/app.bsky.feed.generator/discover"
    local.updateFeeds(pinned: [feed], saved: [feed])
    local.interests = ["music", "art"]
    context.insert(local)
    try context.save()
    // The server is never asked: a complete local row is used as is.
    let transport = PreferencesManager.SpecificPreferencesTransport(
      getPreferences: { throw URLError(.notConnectedToInternet) },
      putPreferences: { _ in 500 })
    let manager = PreferencesManager(modelContext: context, specificPreferencesTransport: transport)
    manager.configure(accountDID: did)
    #expect(BlueskyTopicsHeader.headerValue(accountDID: did) == nil)

    try await manager.fetchPreferences(forceRefresh: false)

    #expect(BlueskyTopicsHeader.headerValue(accountDID: did) == "music,art")
  }
}
