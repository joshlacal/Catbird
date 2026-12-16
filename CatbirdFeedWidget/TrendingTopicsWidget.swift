#if os(iOS)
  import CatbirdShared
  import SwiftUI
  import WidgetKit

  private struct TrendingEntry: TimelineEntry {
    let date: Date
    let snapshot: TrendingWidgetSnapshot?
    let signedIn: Bool

    static func load(now: Date) -> Self {
      let active = WidgetDataReader.activeAccountDID()
      let signedIn = active?.isEmpty == false
      guard signedIn, let data = AppGroupConstants.sharedDefaults?.data(forKey: TrendingWidgetSnapshot.key),
        let snapshot = SharedIPCSerialization.decode(
          TrendingWidgetSnapshot.self, from: data, context: "TrendingTopicsWidget"),
        snapshot.isCurrent(for: active, now: now)
      else { return Self(date: now, snapshot: nil, signedIn: signedIn) }
      return Self(date: now, snapshot: snapshot, signedIn: true)
    }

    static func sample(now: Date) -> Self {
      let sample = TrendingWidgetSnapshot(
        accountDID: "preview", fetchedAt: now,
        topics: [
          .init(title: "Night sky", summary: "The best time to spot the meteor shower", feedURI: "sky"),
          .init(title: "Autumn colors", summary: "Photos from mountain trails", feedURI: "autumn"),
          .init(title: "Birdwatching", summary: "The first arrivals of the season", feedURI: "birds"),
          .init(title: "Indie games", summary: "This week's new releases", feedURI: "games"),
          .init(title: "Book club", summary: "Readers share their favorite short stories", feedURI: "books")
        ])
      return Self(date: now, snapshot: sample, signedIn: true)
    }
  }

  private struct TrendingProvider: TimelineProvider {
    func placeholder(in context: Context) -> TrendingEntry {
      .sample(now: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (TrendingEntry) -> Void) {
      completion(context.isPreview ? .sample(now: .now) : .load(now: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TrendingEntry>) -> Void) {
      let entry = TrendingEntry.load(now: .now)
      var entries = [entry]
      if let deadline = entry.snapshot?.expiresAt {
        // Even if the OS postpones the next timeline request, stop showing old topics.
        entries.append(TrendingEntry(date: deadline, snapshot: nil, signedIn: true))
      }
      completion(Timeline(entries: entries, policy: .after(entry.date.addingTimeInterval(15 * 60))))
    }
  }

  private struct TrendingWidgetView: View {
    let entry: TrendingEntry
    @Environment(\.widgetFamily) private var family

    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }

    var body: some View {
      VStack(alignment: .leading, spacing: WidgetSpacing.xs) {
        HStack(spacing: WidgetSpacing.xs) {
          Image(systemName: WidgetSymbol.trending)
            .foregroundStyle(Color.accentColor)
            .widgetAccentable()
            .accessibilityHidden(true)
          if small { Text("Trending") } else { Text("Trending on Bluesky") }
          Spacer(minLength: .zero)
          if !small, let updated = entry.snapshot?.fetchedAt {
            Text(updated, style: .relative)
              .widgetFont(.meta)
              .foregroundStyle(.secondary)
          }
        }
        .widgetFont(large ? .title : .bodyCompact, weight: .semibold)
        .lineLimit(1)
        .minimumScaleFactor(0.8)

        if let topics = entry.snapshot?.topics, !topics.isEmpty {
          VStack(spacing: .zero) {
            ForEach(Array(topics.prefix(large ? 5 : 3).enumerated()), id: \.element.feedURI) { index, topic in
              if index > 0 { Divider() }
              if !small, let destination = topic.destination {
                Link(destination: destination) { row(topic, rank: index + 1) }
              } else {
                row(topic, rank: index + 1)
              }
            }
          }
          .privacySensitive()
        } else {
          Spacer(minLength: .zero)
          Group {
            if !entry.signedIn {
              Text("Sign in to Catbird to see trending topics.")
            } else if entry.snapshot == nil {
              Text("Open Catbird to refresh trending topics.")
            } else {
              Text("No trending topics are available right now.")
            }
          }
          .widgetFont(.bodyCompact)
          .foregroundStyle(.secondary)
          Spacer(minLength: .zero)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .containerBackground(.clear, for: .widget)
      .widgetURL(TrendingWidgetSnapshot.searchURL)
    }

    private func row(_ topic: TrendingWidgetSnapshot.Topic, rank: Int) -> some View {
      HStack(spacing: small ? WidgetSpacing.xs : WidgetSpacing.sm) {
        Text("\(rank)")
          .widgetFont(large ? .title : .bodyCompact, weight: .bold, design: .rounded)
          .monospacedDigit()
          .foregroundStyle(Color.accentColor)
          .widgetAccentable()
        VStack(alignment: .leading, spacing: .zero) {
          Text(verbatim: topic.title)
            .widgetFont(large ? .body : .bodyCompact, weight: .semibold)
            .foregroundStyle(.primary)
            .lineLimit(small ? 2 : 1)
            .minimumScaleFactor(0.85)
            .layoutPriority(1)
          if !small, let summary = topic.summary {
            Text(verbatim: summary)
              .widgetFont(large ? .caption : .meta)
              .foregroundStyle(.secondary)
              .lineLimit(large ? 2 : 1)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
    }
  }

  struct TrendingTopicsWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: TrendingWidgetSnapshot.kind, provider: TrendingProvider()) { entry in
        TrendingWidgetView(entry: entry)
      }
      .configurationDisplayName("Trending Topics")
      .description("See what’s trending on Bluesky and open a topic in Catbird.")
      .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
  }
#endif
