#if os(iOS)
  import Foundation
  import Testing
  @testable import Catbird

  @MainActor
  @Suite("Following timeline experience")
  struct FollowingExperienceTests {
    @Test("New Following is anchored by default and switching to Classic is account specific")
    func preferences() throws {
      let name = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      let first = FeedReadingPosition(account: "a", window: nil, defaults: defaults)
      let second = FeedReadingPosition(account: "b", window: nil, defaults: defaults)
      let list = FeedReadingPosition(account: "b", window: nil, feed: "list:friends", defaults: defaults)
      #expect(first.usesFollowingV2 && first.isEnabled)
      #expect(!list.usesFollowingV2 && !list.isEnabled)
      FeedExperiencePreferences.setClassicFollowing(true, for: "a", in: defaults)
      #expect(!first.usesFollowingV2 && !first.isEnabled)
      #expect(second.usesFollowingV2 && second.isEnabled)
      defaults.set(true, forKey: FeedReadingPosition.preferenceKey)
      for position in [first, second, list] {
        #expect(position.isEnabled)
        position.save(.init(postID: "anchor", offsetFromTop: 32, timestamp: Date()))
      }
      defaults.set(false, forKey: FeedReadingPosition.preferenceKey)
      FeedReadingPosition.clearDisabledPositions(in: defaults)
      defaults.set(true, forKey: FeedReadingPosition.preferenceKey)
      #expect(first.load() == nil)
      #expect(list.load() == nil)
      #expect(second.load()?.postID == "anchor")
      FeedExperiencePreferences.setClassicFollowing(false, for: "a", in: defaults)
      #expect(first.usesFollowingV2)
    }

    @Test("Focus, return and polling gate on the more recent successful check or page")
    func checkClock() {
      let now = Date()
      func due(_ trigger: FollowingRefreshPolicy.Trigger, age: TimeInterval, checked: TimeInterval? = nil) -> Bool {
        FollowingRefreshPolicy.due(
          trigger, now: now, fetchedAt: now.addingTimeInterval(-age),
          lastCheck: checked.map { now.addingTimeInterval(-$0) }, interval: 90)
      }
      #expect(!due(.focus, age: 59))
      #expect(due(.focus, age: 60))
      #expect(!due(.returned, age: 119))
      #expect(due(.returned, age: 120))
      #expect(!due(.returned, age: 300, checked: 80))
      #expect(!due(.interval, age: 75, checked: 180))
      #expect(due(.interval, age: 180, checked: 90))
    }
  }
#endif
