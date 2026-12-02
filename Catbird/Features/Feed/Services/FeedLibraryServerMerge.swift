import Petrel

/// A pure URI patch over V2 records; unrelated IDs, types and relative order survive.
enum FeedLibraryServerMerge {
  /// Reorder the pinned subsequence, leaving unpinned and unknown records in their slots.
  static func applyPinnedOrder(_ order: FeedLibraryPendingStore.PinnedOrder?,
                               to original: [AppBskyActorDefs.SavedFeed]) -> [AppBskyActorDefs.SavedFeed] {
    guard let order else { return original }
    let pinned = original.filter(\.pinned)
    let values = FeedLibraryPendingStore.applyingPinnedOrder(order.uris, to: pinned.map(\.value))
    var remaining = pinned
    var ordered: [AppBskyActorDefs.SavedFeed] = []
    for value in values {
      if let index = remaining.firstIndex(where: { $0.value == value }) { ordered.append(remaining.remove(at: index)) }
    }
    ordered.append(contentsOf: remaining)
    var index = 0
    return original.map { item in
      guard item.pinned, index < ordered.count else { return item }
      defer { index += 1 }
      return ordered[index]
    }
  }

  /// Reorder the unpinned saved subsequence, leaving pinned and unknown records in their slots.
  static func applySavedOrder(_ order: FeedLibraryPendingStore.SavedOrder?,
                              to original: [AppBskyActorDefs.SavedFeed]) -> [AppBskyActorDefs.SavedFeed] {
    guard let order else { return original }
    let unpinned = original.filter { !$0.pinned }
    var ordered = FeedLibraryPendingStore.applyingSavedOrder(order.uris, to: unpinned, value: \.value)
      .makeIterator()
    return original.map { item in
      guard !item.pinned else { return item }
      return ordered.next() ?? item
    }
  }

  /// Local pinned values after a sync. Catbird keeps the timeline pinned locally even when the
  /// server has it unpinned; it stays after the pinned feed it followed locally instead of moving
  /// to the front, so a default chosen with Make Default or a drag survives the sync.
  static func localPinnedValues(server: [String], local: [String]) -> [String] {
    guard !server.contains(where: SystemFeedTypes.isTimelineFeed),
          let index = local.firstIndex(where: SystemFeedTypes.isTimelineFeed) else { return server }
    let anchor = local[..<index].last { server.contains($0) }.flatMap { server.firstIndex(of: $0) }
    var pinned = server
    pinned.insert(local[index], at: anchor.map { $0 + 1 } ?? 0)
    return pinned
  }

  static func migrateV1(pinned: [String], saved: [String], timelineIndex: Int?,
                        newIDs: [String: String]) -> [AppBskyActorDefs.SavedFeed] {
    var values = pinned
    if let timelineIndex, !values.contains("following") {
      values.insert("following", at: max(0, min(timelineIndex, values.count)))
    }
    let pinnedValues = Set(values)
    for uri in saved where !values.contains(uri) { values.append(uri) }
    return values.compactMap { uri in
      guard let id = newIDs[uri] else { return nil }
      return .init(id: id, type: SystemFeedTypes.savedFeedType(for: uri), value: uri,
                   pinned: pinnedValues.contains(uri))
    }
  }

  /// Repairs a V2 list before merging: an at:// value typed "timeline" (written by the old
  /// substring classifier) is retyped as the feed or list it is, only the first timeline item
  /// is kept, and a value saved more than once keeps its first entry.
  static func normalize(_ original: [AppBskyActorDefs.SavedFeed]) -> [AppBskyActorDefs.SavedFeed] {
    var seen = Set<String>()
    var hasTimeline = false
    var feeds: [AppBskyActorDefs.SavedFeed] = []
    for feed in original {
      var item = feed
      if item.type == "timeline" && item.value.hasPrefix("at://") {
        item = .init(id: item.id, type: SystemFeedTypes.savedFeedType(for: item.value),
                     value: item.value, pinned: item.pinned)
      }
      let isTimeline = item.type == "timeline" || SystemFeedTypes.isTimelineFeed(item.value)
      if isTimeline {
        if hasTimeline { continue }
        hasTimeline = true
      }
      guard seen.insert(item.value).inserted else { continue }
      feeds.append(item)
    }
    return feeds
  }

  /// `ensureTimeline` is for a library with no V2 record yet. An existing V2 list without a
  /// timeline item is the user's choice and is left as it is, so adding a feed never adds one.
  static func apply(_ intents: [FeedLibraryPendingStore.Entry],
                    to original: [AppBskyActorDefs.SavedFeed],
                    newIDs: [String: String],
                    ensureTimeline: Bool = true) -> [AppBskyActorDefs.SavedFeed] {
    var feeds = original
    // Append rather than prepend: an existing pinned default retains its position.
    if ensureTimeline,
       !feeds.contains(where: { $0.type == "timeline" || SystemFeedTypes.isTimelineFeed($0.value) }),
       let id = newIDs["following"] {
      feeds.append(.init(id: id, type: "timeline", value: "following", pinned: true))
    }
    for entry in intents {
      switch entry.intent {
      case .removed: feeds.removeAll { $0.value == entry.uri }
      case .saved:
        if !feeds.contains(where: { $0.value == entry.uri }), let id = newIDs[entry.uri] {
          feeds.append(.init(id: id, type: SystemFeedTypes.savedFeedType(for: entry.uri),
                             value: entry.uri, pinned: false))
        }
      case .pinned, .unpinned:
        let pin = entry.intent == .pinned
        if let existing = feeds.first(where: { $0.value == entry.uri }) {
          if existing.pinned != pin {
            feeds.removeAll { $0.value == entry.uri }
            feeds.append(.init(id: existing.id, type: existing.type, value: existing.value, pinned: pin))
          }
        } else if let id = newIDs[entry.uri] {
          feeds.append(.init(id: id, type: SystemFeedTypes.savedFeedType(for: entry.uri),
                             value: entry.uri, pinned: pin))
        }
      }
    }
    return feeds
  }
}
