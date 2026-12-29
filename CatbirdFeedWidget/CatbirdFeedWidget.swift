//
//  CatbirdFeedWidget.swift
//  CatbirdFeedWidget
//
//  Created by Josh LaCalamito on 6/7/25.
//

#if os(iOS)
import CatbirdShared
import WidgetKit
import SwiftUI
import os

let widgetLogger = Logger(subsystem: "blue.catbird", category: "feedWidget")

struct FeedWidgetProvider: AppIntentTimelineProvider {
    let appLockReader: SharedAppLockReader

    init(appLockReader: SharedAppLockReader = .shared) {
      self.appLockReader = appLockReader
    }

  func placeholder(in context: Context) -> FeedWidgetEntry {
    FeedWidgetEntry(
      date: Date(),
      posts: createPlaceholderPosts(),
      configuration: ConfigurationAppIntent(),
      isPlaceholder: true
    )
  }

  func snapshot(for configuration: ConfigurationAppIntent, in context: Context) async -> FeedWidgetEntry {
      if appLockReader.isEnabled() {
        return .locked(configuration: configuration)
      }
      let currentDate = Date()
    let feed = loadFeedData(for: configuration)
    // Sample posts are only for the widget gallery preview; a real widget never shows them.
    if feed == nil && context.isPreview {
      return FeedWidgetEntry(
          date: currentDate,
        posts: createPlaceholderPosts(),
        configuration: configuration,
        isPlaceholder: true
      )
    }
      let handoff = resolveHandoff(for: configuration, now: currentDate)
    return FeedWidgetEntry(
        date: currentDate,
      posts: feed.map { Array($0.posts.prefix(configuration.effectivePostCount)) } ?? [],
      configuration: configuration,
      lastUpdated: feed?.lastUpdated,
        isSignedIn: !configuration.resolvedAccountDID.isEmpty,
        handoffURL: handoff.url
    )
  }

  func timeline(for configuration: ConfigurationAppIntent, in context: Context) async -> Timeline<FeedWidgetEntry> {
    let currentDate = Date()
      let entry: FeedWidgetEntry
      if appLockReader.isEnabled() {
        entry = .locked(date: currentDate, configuration: configuration)
      } else {
        let feed = loadFeedData(for: configuration)
        let handoff = resolveHandoff(for: configuration, now: currentDate)
        entry = FeedWidgetEntry(
          date: currentDate,
          posts: feed.map { Array($0.posts.prefix(configuration.effectivePostCount)) } ?? [],
          configuration: configuration,
          lastUpdated: feed?.lastUpdated,
          isSignedIn: !configuration.resolvedAccountDID.isEmpty,
          handoffURL: handoff.url
        )
      }

    let refreshInterval: TimeInterval = {
      switch configuration.effectiveFeedType {
      case .timeline:
        return 10 * 60
      case .pinnedFeed, .savedFeed:
        return 15 * 60
      }
    }()

    let nextUpdate = Calendar.current.date(
      byAdding: .second,
      value: Int(refreshInterval),
      to: currentDate
    )!

    return Timeline(entries: [entry], policy: .after(nextUpdate))
  }

  // MARK: - Private Methods

  private func loadFeedData(for configuration: ConfigurationAppIntent) -> WidgetFeedSnapshot? {
      guard !appLockReader.isEnabled(),
        let configKey = createConfigurationKey(for: configuration)
      else { return nil }
      return WidgetDataReader.feedData(
        accountDID: configuration.resolvedAccountDID,
        configKey: configKey,
        appLockReader: appLockReader
      )
  }

  /// The storage key for this configuration (same rule as the app's FeedWidgetDataProvider).
  /// Nil when a pinned or saved feed hasn't been chosen yet.
  private func createConfigurationKey(for configuration: ConfigurationAppIntent) -> String? {
    switch configuration.effectiveFeedType {
    case .timeline:
      return FeedWidgetConstants.timelineConfigKey
    case .pinnedFeed, .savedFeed:
      return configuration.selectedFeedURI.map(FeedWidgetConstants.configKey(forFeedURI:))
    }
  }

  /// Gets the display name for a feed URI from the account's shared feed preferences
  func getFeedDisplayName(for feedURI: String?, accountDID: String) -> String? {
      guard !appLockReader.isEnabled(),
        let feedURI = feedURI,
        !accountDID.isEmpty,
        let sharedDefaults = UserDefaults(suiteName: FeedWidgetConstants.sharedSuiteName),
        let data = sharedDefaults.data(forKey: "feedGenerators.\(accountDID)")
      else {
      return nil
    }

    do {
      let decoder = SharedIPCSerialization.makeDecoder()
      let feedGenerators = try decoder.decode([String: String].self, from: data)
      return feedGenerators[feedURI]
    } catch {
      widgetLogger.error("Failed to decode feed generators: \(error.localizedDescription)")
      return nil
    }
  }

  func createPlaceholderPosts() -> [WidgetPost] {
    [
      WidgetPost(
        id: "1",
        authorName: "Jane Doe",
        authorHandle: "@jane.bsky.social",
        authorAvatarURL: nil,
        text: String(
          localized: "Just shipped a major update to my app! Really excited about the new features we've added.",
          comment: "Sample post text shown in the iOS Widget Gallery preview."
        ),
        timestamp: Date(),
        likeCount: 42,
        repostCount: 5,
        replyCount: 3,
        imageURLs: [],
        isRepost: false,
        repostAuthorName: nil
      ),
      WidgetPost(
        id: "2",
        authorName: String(
          localized: "Tech News",
          comment: "Sample author name shown in the iOS Widget Gallery preview."
        ),
        authorHandle: "@technews.bsky.social",
        authorAvatarURL: nil,
        text: String(
          localized: "Breaking: New framework announced at developer conference. This changes everything for mobile development!",
          comment: "Sample post text shown in the iOS Widget Gallery preview."
        ),
        timestamp: Date().addingTimeInterval(-3600),
        likeCount: 128,
        repostCount: 34,
        replyCount: 12,
        imageURLs: [],
        isRepost: false,
        repostAuthorName: nil
      ),
      WidgetPost(
        id: "3",
        authorName: String(
          localized: "Developer",
          comment: "Sample author name shown in the iOS Widget Gallery preview."
        ),
        authorHandle: "@dev.bsky.social",
        authorAvatarURL: nil,
        text: String(
          localized: "Pro tip: Always test your widgets on different device sizes. You'd be surprised how different they can look!",
          comment: "Sample post text shown in the iOS Widget Gallery preview."
        ),
        timestamp: Date().addingTimeInterval(-7200),
        likeCount: 89,
        repostCount: 23,
        replyCount: 8,
        imageURLs: [],
        isRepost: true,
        repostAuthorName: String(
          localized: "Code Mentor",
          comment: "Sample reposter name shown in the iOS Widget Gallery preview."
        )
      ),
      WidgetPost(
        id: "4",
        authorName: String(
          localized: "Designer",
          comment: "Sample author name shown in the iOS Widget Gallery preview."
        ),
        authorHandle: "@design.bsky.social",
        authorAvatarURL: nil,
        text: String(
          localized: "New design system components are looking great. Consistency is key to a polished user experience.",
          comment: "Sample post text shown in the iOS Widget Gallery preview."
        ),
        timestamp: Date().addingTimeInterval(-10800),
        likeCount: 67,
        repostCount: 12,
        replyCount: 5,
        imageURLs: [],
        isRepost: false,
        repostAuthorName: nil
      ),
      WidgetPost(
        id: "5",
        authorName: String(
          localized: "Open Source",
          comment: "Sample author name shown in the iOS Widget Gallery preview."
        ),
        authorHandle: "@oss.bsky.social",
        authorAvatarURL: nil,
        text: String(
          localized: "Just released v2.0 of our popular library. Major performance improvements and new API surface.",
          comment: "Sample post text shown in the iOS Widget Gallery preview."
        ),
        timestamp: Date().addingTimeInterval(-14400),
        likeCount: 205,
        repostCount: 56,
        replyCount: 19,
        imageURLs: [],
        isRepost: false,
        repostAuthorName: nil
      ),
    ]
  }
}

// MARK: - Entry View

struct CatbirdFeedWidgetEntryView: View {
  @Environment(\.widgetFamily) private var family
  var entry: FeedWidgetProvider.Entry

  var body: some View {
    Group {
      switch family {
      case .systemSmall:
        SmallFeedWidget(entry: entry)
      case .systemMedium:
        MediumFeedWidget(entry: entry)
      case .systemLarge:
        LargeFeedWidget(entry: entry)
      case .systemExtraLarge:
        ExtraLargeFeedWidget(entry: entry)
      default:
        MediumFeedWidget(entry: entry)
      }
    }
    .containerBackground(.clear, for: .widget)
      // Handoff URL is precomputed in FeedWidgetProvider so View.body stays side-effect free.
      .widgetURL(
        AppLockFeedWidgetPrivacy.resolvedWidgetURL(
          unlockedURL: entry.handoffURL,
          isLocked: entry.isLocked
        )
      )
  }
}

// MARK: - Feed Display Name Helper

  private func feedDisplayName(
    for configuration: ConfigurationAppIntent,
    isLocked: Bool = false
  ) -> LocalizedStringResource {
    if isLocked {
      return lockedFeedHeaderTitle
    }
  let accountDID = configuration.resolvedAccountDID
  switch configuration.effectiveFeedType {
  case .timeline:
    return LocalizedStringResource(
      "Timeline",
      comment: "Header title for the Following timeline in the Catbird Feed widget."
    )
  case .pinnedFeed:
    if let customName = FeedWidgetProvider().getFeedDisplayName(for: configuration.selectedFeedURI, accountDID: accountDID) {
      return "\(customName)"
    }
    return LocalizedStringResource(
      "Pinned Feed",
      comment: "Fallback header title for a pinned feed in the Catbird Feed widget."
    )
  case .savedFeed:
    if let customName = FeedWidgetProvider().getFeedDisplayName(for: configuration.selectedFeedURI, accountDID: accountDID) {
      return "\(customName)"
    }
    return LocalizedStringResource(
      "Saved Feed",
      comment: "Fallback header title for a saved feed in the Catbird Feed widget."
    )
  }
}

// MARK: - Account Name Helper

/// The configured (or active) account's display name, used for the header avatar initial.
private func accountName(for configuration: ConfigurationAppIntent) -> String? {
  if let account = configuration.account {
    return account.displayName
  }
  let accounts = WidgetDataReader.allAccounts()
  let activeDID = WidgetDataReader.activeAccountDID()
  if let activeDID,
     let active = accounts.first(where: { $0.did == activeDID }) {
    return active.displayName
  }
  return nil
}

// MARK: - Empty State Copy

/// Explains why a widget has no posts and what to do about it.
private func emptyStateMessage(for entry: FeedWidgetEntry) -> (title: LocalizedStringResource, detail: LocalizedStringResource) {
    if entry.isLocked { return lockedFeedEmptyStateMessage }
  if !entry.isSignedIn {
    return (
      LocalizedStringResource(
        "Not Signed In",
        comment: "Empty-state title in the Catbird Feed widget when no Bluesky account is signed in."
      ),
      LocalizedStringResource(
        "Open Catbird to sign in.",
        comment: "Empty-state prompt in the Catbird Feed widget when no Bluesky account is signed in."
      )
    )
  }
  switch entry.configuration.effectiveFeedType {
  case .timeline:
    return (
      LocalizedStringResource(
        "No Posts Yet",
        comment: "Empty-state title in the Catbird Feed widget when no cached posts are available yet."
      ),
      LocalizedStringResource(
        "Open Catbird to load your Following feed.",
        comment: "Empty-state instructions in the Catbird Feed widget when the Following feed has not been loaded yet."
      )
    )
  case .pinnedFeed, .savedFeed:
    if entry.configuration.selectedFeedURI == nil {
      return (
        LocalizedStringResource(
          "No Feed Chosen",
          comment: "Empty-state title in the Catbird Feed widget when a pinned or saved feed has not been selected."
        ),
        LocalizedStringResource(
          "Touch and hold this widget, then choose Edit Widget to pick a feed.",
          comment: "Empty-state instructions in the Catbird Feed widget explaining how to configure a feed."
        )
      )
    }
    return (
      LocalizedStringResource(
        "No Posts Yet",
        comment: "Empty-state title in the Catbird Feed widget when no cached posts are available yet."
      ),
      LocalizedStringResource(
        "Open this feed in Catbird to show it here.",
        comment: "Empty-state instructions in the Catbird Feed widget when a custom feed has not been loaded in the app yet."
      )
    )
  }
}

// MARK: - Small Feed Widget

struct SmallFeedWidget: View {
  let entry: FeedWidgetProvider.Entry

  var body: some View {
    if let firstPost = entry.posts.first {
      VStack(alignment: .leading, spacing: WidgetSpacing.xs) {
        // Header: avatar + feed label
        HStack(spacing: WidgetSpacing.xs) {
          WidgetAvatar(
            name: accountName(for: entry.configuration),
            size: WidgetAvatarSize.sm
          )

            Text(feedDisplayName(for: entry.configuration, isLocked: entry.isLocked))
            .widgetFont(.meta, weight: .semibold)
            .foregroundStyle(.secondary)
            .lineLimit(1)

          Spacer()
        }

        // Single post inline
        VStack(alignment: .leading, spacing: WidgetSpacing.hairline) {
          HStack(spacing: WidgetSpacing.hairline) {
            Text(firstPost.authorName)
              .widgetFont(.bodyCompact, weight: .semibold)
              .lineLimit(1)

            if entry.configuration.showTimestamps {
              Text(verbatim: "·")
                .widgetFont(.meta)
                .foregroundStyle(.secondary)
              Text(firstPost.timestamp, style: .relative)
                .widgetFont(.meta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }

          Text(firstPost.text)
            .widgetFont(.bodyCompact)
            .foregroundStyle(.secondary)
            .lineLimit(4)
        }

        Spacer(minLength: 0)

        // Engagement at bottom
        if entry.configuration.showEngagementStats {
          EngagementRow(
            likes: firstPost.likeCount,
            reposts: firstPost.repostCount,
            replies: firstPost.replyCount,
            textRole: .micro
          )
        }
      }
      .padding(WidgetSpacing.md)
    } else {
      emptyState
    }
  }

  @ViewBuilder
  private var emptyState: some View {
    let message = emptyStateMessage(for: entry)
    VStack(spacing: WidgetSpacing.sm) {
        Image(systemName: entry.isLocked ? "lock.fill" : "text.bubble")
        .widgetFont(.emptyIcon)
        .foregroundStyle(.tertiary)

      Text(message.title)
        .widgetFont(.body, weight: .medium)
        .multilineTextAlignment(.center)

      Text(message.detail)
        .widgetFont(.caption)
        .foregroundStyle(.tertiary)
        .multilineTextAlignment(.center)
    }
    .padding(WidgetSpacing.lg)
  }
}

// MARK: - Medium Feed Widget

struct MediumFeedWidget: View {
  let entry: FeedWidgetProvider.Entry

  var body: some View {
    if !entry.posts.isEmpty {
      VStack(spacing: 0) {
        WidgetHeader(
          avatarName: accountName(for: entry.configuration),
            title: feedDisplayName(for: entry.configuration, isLocked: entry.isLocked),
          lastUpdated: entry.lastUpdated
        )
        .padding(.bottom, WidgetSpacing.sm)

        let postsToShow = Array(entry.posts.prefix(2))
        VStack(spacing: 0) {
          ForEach(Array(postsToShow.enumerated()), id: \.element.id) { index, post in
            PostRow(
              post: post,
              avatarSize: entry.configuration.showAvatars ? WidgetAvatarSize.md : 0,
              textLineLimit: 2,
              showEngagement: entry.configuration.showEngagementStats
            )

            if index < postsToShow.count - 1 {
              Divider()
                .padding(.vertical, WidgetSpacing.xs)
            }
          }
        }

        Spacer(minLength: 0)
      }
      .padding(WidgetSpacing.md)
    } else {
      emptyStateWithHeader
    }
  }

  @ViewBuilder
  private var emptyStateWithHeader: some View {
    VStack(spacing: WidgetSpacing.sm) {
      WidgetHeader(
          avatarName: entry.isLocked ? nil : accountName(for: entry.configuration),
          title: feedDisplayName(for: entry.configuration, isLocked: entry.isLocked),
        lastUpdated: entry.lastUpdated
      )

      Spacer()

      let message = emptyStateMessage(for: entry)
      VStack(spacing: WidgetSpacing.xs) {
          Image(systemName: entry.isLocked ? "lock.fill" : "text.bubble")
          .widgetFont(.emptyIcon)
          .foregroundStyle(.tertiary)

        Text(message.title)
          .widgetFont(.titleCompact, weight: .medium)

        Text(message.detail)
          .widgetFont(.caption)
          .foregroundStyle(.tertiary)
          .multilineTextAlignment(.center)
      }

      Spacer()
    }
    .padding(WidgetSpacing.md)
  }
}

// MARK: - Large Feed Widget

struct LargeFeedWidget: View {
  let entry: FeedWidgetProvider.Entry

  private var postCount: Int {
    switch entry.configuration.layoutStyle {
    case .compact: return 4
    case .comfortable, .spacious: return 3
    }
  }

  var body: some View {
    if !entry.posts.isEmpty {
      VStack(spacing: 0) {
        WidgetHeader(
          avatarName: accountName(for: entry.configuration),
            title: feedDisplayName(for: entry.configuration, isLocked: entry.isLocked),
          subtitle: accountHandle(for: entry.configuration).map { Text(verbatim: $0) },
          lastUpdated: entry.lastUpdated
        )
        .padding(.bottom, WidgetSpacing.sm)

        let postsToShow = Array(entry.posts.prefix(postCount))
        VStack(spacing: 0) {
          ForEach(Array(postsToShow.enumerated()), id: \.element.id) { index, post in
            PostRow(
              post: post,
              avatarSize: entry.configuration.showAvatars ? WidgetAvatarSize.lg : 0,
              textLineLimit: 2,
              showEngagement: entry.configuration.showEngagementStats
            )

            if index < postsToShow.count - 1 {
              Divider()
                .padding(.vertical, WidgetSpacing.xs)
            }
          }
        }

        Spacer(minLength: 0)
      }
      .padding(WidgetSpacing.md)
    } else {
      largeEmptyState
    }
  }

  @ViewBuilder
  private var largeEmptyState: some View {
    VStack(spacing: WidgetSpacing.lg) {
      WidgetHeader(
          avatarName: entry.isLocked ? nil : accountName(for: entry.configuration),
          title: feedDisplayName(for: entry.configuration, isLocked: entry.isLocked),
          subtitle: entry.isLocked ? nil : accountHandle(for: entry.configuration).map { Text(verbatim: $0) },
        lastUpdated: entry.lastUpdated
      )

      Spacer()

      let message = emptyStateMessage(for: entry)
      VStack(spacing: WidgetSpacing.sm) {
          Image(systemName: entry.isLocked ? "lock.fill" : "text.bubble.fill")
          .widgetFont(.emptyIconLarge)
          .foregroundStyle(.tertiary)

        VStack(spacing: WidgetSpacing.xs) {
          Text(message.title)
            .widgetFont(.title, weight: .medium)

          Text(message.detail)
            .widgetFont(.bodyCompact)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(3)
        }
      }

      Spacer()
    }
    .padding(WidgetSpacing.md)
  }

  private func accountHandle(for configuration: ConfigurationAppIntent) -> String? {
    if let account = configuration.account {
      return "@\(account.handle)"
    }
    let accounts = WidgetDataReader.allAccounts()
    let activeDID = WidgetDataReader.activeAccountDID()
    if let activeDID,
       let active = accounts.first(where: { $0.did == activeDID }) {
      return "@\(active.handle)"
    }
    return nil
  }
}

// MARK: - Extra Large Feed Widget

struct ExtraLargeFeedWidget: View {
  let entry: FeedWidgetProvider.Entry

  private var postCount: Int {
    switch entry.configuration.layoutStyle {
    case .compact: return 8
    case .comfortable: return 6
    case .spacious: return 5
    }
  }

  var body: some View {
    if !entry.posts.isEmpty {
      VStack(spacing: 0) {
        WidgetHeader(
          avatarName: accountName(for: entry.configuration),
            title: feedDisplayName(for: entry.configuration, isLocked: entry.isLocked),
          subtitle: Text(
            "\(entry.posts.count) posts",
            comment: "Post count subtitle in the extra-large Catbird Feed widget header."
          ),
          lastUpdated: entry.lastUpdated
        )
        .padding(.bottom, WidgetSpacing.lg)

        let postsToShow = Array(entry.posts.prefix(postCount))
        VStack(spacing: 0) {
          ForEach(Array(postsToShow.enumerated()), id: \.element.id) { index, post in
            PostRow(
              post: post,
              avatarSize: entry.configuration.showAvatars ? WidgetAvatarSize.lg : 0,
              textLineLimit: 3,
              showEngagement: entry.configuration.showEngagementStats
            )

            if index < postsToShow.count - 1 {
              Divider()
                .padding(.vertical, WidgetSpacing.xs)
            }
          }
        }

        Spacer(minLength: 0)
      }
      .padding(WidgetSpacing.lg)
    } else {
      extraLargeEmptyState
    }
  }

  @ViewBuilder
  private var extraLargeEmptyState: some View {
    VStack(spacing: WidgetSpacing.lg) {
      WidgetHeader(
          avatarName: entry.isLocked ? nil : accountName(for: entry.configuration),
          title: feedDisplayName(for: entry.configuration, isLocked: entry.isLocked),
        lastUpdated: entry.lastUpdated
      )

      Spacer()

      let message = emptyStateMessage(for: entry)
      VStack(spacing: WidgetSpacing.lg) {
          Image(systemName: entry.isLocked ? "lock.fill" : "text.bubble.fill")
          .widgetFont(.emptyIconHero)
          .foregroundStyle(.tertiary)

        VStack(spacing: WidgetSpacing.sm) {
          Text(message.title)
            .widgetFont(.titleLarge, weight: .medium)

          Text(message.detail)
            .widgetFont(.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(4)
        }
      }
      .padding(.horizontal, WidgetSpacing.lg)

      Spacer()
    }
    .padding(WidgetSpacing.lg)
  }
}

// MARK: - Widget Configuration

struct CatbirdFeedWidget: Widget {
  let kind: String = "CatbirdFeedWidget"

  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: kind,
      intent: ConfigurationAppIntent.self,
      provider: FeedWidgetProvider()
    ) { entry in
      CatbirdFeedWidgetEntryView(entry: entry)
    }
    .configurationDisplayName(
      LocalizedStringResource(
        "Catbird Feed",
        comment: "Widget gallery display name for the Catbird Feed widget."
      )
    )
    .description(
      LocalizedStringResource(
        "See recent posts from your Following feed or a pinned or saved feed.",
        comment: "Widget gallery description for the Catbird Feed widget."
      )
    )
    .supportedFamilies([
      .systemSmall,
      .systemMedium,
      .systemLarge,
      .systemExtraLarge
    ])
  }
}

// MARK: - Previews

#Preview("Small Widget", as: .systemSmall) {
  CatbirdFeedWidget()
} timeline: {
  let provider = FeedWidgetProvider()
  FeedWidgetEntry(
    date: .now,
    posts: provider.createPlaceholderPosts(),
    configuration: ConfigurationAppIntent()
  )
}

#Preview("Medium Widget", as: .systemMedium) {
  CatbirdFeedWidget()
} timeline: {
  let provider = FeedWidgetProvider()
  FeedWidgetEntry(
    date: .now,
    posts: provider.createPlaceholderPosts(),
    configuration: ConfigurationAppIntent()
  )
}

#Preview("Large Widget", as: .systemLarge) {
  CatbirdFeedWidget()
} timeline: {
  let provider = FeedWidgetProvider()
  FeedWidgetEntry(
    date: .now,
    posts: provider.createPlaceholderPosts(),
    configuration: ConfigurationAppIntent()
  )
}
#endif
