import Foundation
import Testing

@testable import Catbird

@Suite("Classic timeline preferences")
struct FeedExperiencePreferencesTests {
  typealias Prefs = FeedExperiencePreferences
  private let first = "did:plc:timeline-a"
  private let second = "did:plc:timeline-b"

  @Test("Both timelines default to the new layout and survive relaunch independently per account")
  func relaunch() throws {
    let suite = "TimelineSettings.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(!Prefs.useClassicFollowing(for: first, in: defaults))
    #expect(!Prefs.useClassicNotifications(for: first, in: defaults))
    Prefs.setClassicFollowing(true, for: first, in: defaults)
    Prefs.setClassicNotifications(true, for: second, in: defaults)
    let reopened = try #require(UserDefaults(suiteName: suite))
    #expect(Prefs.useClassicFollowing(for: first, in: reopened))
    #expect(!Prefs.useClassicNotifications(for: first, in: reopened))
    #expect(!Prefs.useClassicFollowing(for: second, in: reopened))
    #expect(Prefs.useClassicNotifications(for: second, in: reopened))
    Prefs.setClassicNotifications(true, for: first, in: reopened)
    Prefs.setClassicFollowing(false, for: first, in: reopened)
    #expect(!Prefs.useClassicFollowing(for: first, in: defaults))
    #expect(Prefs.useClassicNotifications(for: first, in: defaults))
    #expect(Prefs.useClassicNotifications(for: second, in: defaults))
    Prefs.setClassicNotifications(true, for: "", in: reopened)
    #expect(!Prefs.useClassicNotifications(for: "", in: reopened))
  }

  #if os(iOS)
    @Test("Settings search opens the right timeline switch")
    @MainActor
    func search() {
      let following = SettingsTarget(screen: .feedsDiscovery, control: .init(rawValue: "feed.classicFollowing"))
      let notifications = SettingsTarget(
        screen: .notifications, control: .init(rawValue: "notifications.classicTimeline"))
      #expect(SettingsCatalog.search("old following").contains { $0.target == following })
      #expect(SettingsCatalog.search("old notifications").contains { $0.target == notifications })
    }
  #endif
}
