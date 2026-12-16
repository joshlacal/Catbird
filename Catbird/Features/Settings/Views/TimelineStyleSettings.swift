#if os(iOS)
  import SwiftUI

  struct FollowingStyleSettings: View {
    let account: String
    @AppStorage private var classic: Bool
    @AppStorage(FeedReadingPosition.preferenceKey) private var keepPlace = false

    init(account: String) {
      self.account = account
      _classic = AppStorage(wrappedValue: false, FeedExperiencePreferences.Timeline.following.key(for: account))
    }

    var body: some View {
      Section {
        Toggle(
          "Use Classic Following",
          isOn: Binding(
            get: { classic },
            set: { FeedExperiencePreferences.setClassicFollowing($0, for: account) }
          )
        )
        .settingsControl(.init(rawValue: "feed.classicFollowing"))
      } header: {
        FeedSettingsSourceHeader(title: "Following", source: .thisDevice)
      } footer: {
        Text(
          "Following keeps your place when new posts arrive. Choose Classic to use the previous timeline for this account."
        )
      }

      Section {
        Toggle("Keep My Place", isOn: $keepPlace)
          .settingsControl(.init(rawValue: "feed.keepPlace"))
          .onChange(of: keepPlace) { _, enabled in
            if !enabled { FeedReadingPosition.clearDisabledPositions() }
          }
      } header: {
        FeedSettingsSourceHeader(title: classic ? "Following and Lists" : "Lists", source: .thisDevice)
      } footer: {
        Text("Remember where you stopped reading in lists and Classic Following on this device.")
      }
    }
  }

  struct NotificationStyleSettings: View {
    let account: String
    @AppStorage private var classic: Bool

    init(account: String) {
      self.account = account
      _classic = AppStorage(wrappedValue: false, FeedExperiencePreferences.Timeline.notifications.key(for: account))
    }

    var body: some View {
      Section {
        Toggle(
          "Use Classic Notifications",
          isOn: Binding(
            get: { classic },
            set: { FeedExperiencePreferences.setClassicNotifications($0, for: account) }
          )
        )
        .settingsControl(.init(rawValue: "notifications.classicTimeline"))
      } header: {
        FeedSettingsSourceHeader(title: "Timeline", source: .thisDevice)
      } footer: {
        Text("Classic brings back All and Mentions for this account. Your push alerts stay the same.")
      }
    }
  }
#endif
