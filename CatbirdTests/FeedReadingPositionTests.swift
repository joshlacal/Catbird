#if os(iOS)
  import Foundation
  import Petrel
  import Testing
  @testable import Catbird

  @Suite("Remember Following and lists on this device")
  @MainActor
  struct FeedReadingPositionTests {
    @Test("Classic is off by default, survives a new viewport, isolates accounts and windows, and clears on opt-out")
    func savedPlace() throws {
      let name = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      FeedExperiencePreferences.setClassicFollowing(true, for: "one", in: defaults)
      let scene = UUID()
      let position = FeedReadingPosition(account: "one", window: scene, defaults: defaults)
      let viewport = FeedViewportState(readingPosition: position)
      let anchor = FeedViewportState.ScrollAnchor(
        postID: "reading", offsetFromTop: -40,
        timestamp: Date(timeIntervalSinceNow: -600), capturedTopInset: 64)
      viewport.setScrollAnchor(anchor)
      #expect(!viewport.keepsPlace)
      #expect(position.load() == nil)
      defaults.set(true, forKey: FeedReadingPosition.preferenceKey)
      viewport.setScrollAnchor(anchor)
      let restored = FeedViewportState(readingPosition: position)
      #expect(restored.restorationAnchor?.postID == "reading")
      #expect(restored.restorationAnchor?.viewportY == -24)
      #expect(FeedReadingPosition(account: "two", window: scene, defaults: defaults).load() == nil)
      #expect(FeedReadingPosition(account: "one", window: UUID(), defaults: defaults).load() == nil)
      #expect(
        FeedReadingPosition(account: "one", window: scene, feed: "list:friends", defaults: defaults).load() == nil)
      #expect(position.load(now: Date(timeIntervalSinceNow: FeedReadingPosition.lifetime)) == nil)
      FeedReadingPosition.clearAll(in: defaults)
      #expect(restored.restorationAnchor == nil)
    }

    @Test("The previous first post stays pinned without restoring pull overscroll")
    func firstPost() throws {
      let name = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      FeedExperiencePreferences.setClassicFollowing(true, for: "one", in: defaults)
      let viewport = FeedViewportState(readingPosition: .init(account: "one", window: nil, defaults: defaults))
      let anchor = FeedViewportState.ScrollAnchor(
        postID: "first", offsetFromTop: -160,
        timestamp: Date(), capturedTopInset: 64, isAtTop: true)
      viewport.setScrollAnchor(anchor)
      #expect(viewport.restorationAnchor?.isAtTop == true)
      defaults.set(true, forKey: FeedReadingPosition.preferenceKey)
      viewport.setScrollAnchor(anchor)
      let restored = try #require(viewport.restorationAnchor)
      #expect(restored.postID == "first")
      #expect(!restored.isAtTop)
      #expect(restored.viewportY == 0)
      viewport.clearScrollAnchor()
      #expect(viewport.restorationAnchor == nil)
    }

    @Test("Only Following and lists support a bounded refresh")
    func scope() throws {
      let list = try ATProtocolURI(uriString: "at://did:plc:reader/app.bsky.graph.list/friends")
      let feed = try ATProtocolURI(uriString: "at://did:plc:reader/app.bsky.feed.generator/ranked")
      #expect(FetchType.timeline.supportsReadingPosition)
      #expect(FetchType.list(list).supportsReadingPosition)
      #expect(!FetchType.feed(feed).supportsReadingPosition)
      #expect(!FetchType.author("one").supportsReadingPosition)
      #expect(!FetchType.likes("one").supportsReadingPosition)
    }
  }
#endif
