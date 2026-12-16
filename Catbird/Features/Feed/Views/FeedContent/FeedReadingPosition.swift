import Foundation

/// A server cursor bounds a fetch, but only the client knows the visible row.
@MainActor
struct FeedReadingPosition {
  static let preferenceKey = "feed.keepReadingPosition"
  private static let positionsKey = "feed.readingPositions.v1"
  static let lifetime: TimeInterval = 24 * 60 * 60

  private struct Entry: Codable {
    let account: String
    let feed: String
    let window: UUID?
    let anchor: FeedViewportState.ScrollAnchor
  }

  let account: String
  let window: UUID?
  var feed: String = FetchType.timeline.identifier
  var defaults: UserDefaults = .standard

  var usesFollowingV2: Bool {
    #if os(iOS)
      !account.isEmpty && feed == FetchType.timeline.identifier
        && !FeedExperiencePreferences.useClassicFollowing(for: account, in: defaults)
    #else
      false
    #endif
  }

  var isEnabled: Bool {
    !account.isEmpty && (usesFollowingV2 || defaults.bool(forKey: Self.preferenceKey))
  }

  /// Disabling the optional Classic/list setting must preserve all accounts' V2 positions.
  static func clearDisabledPositions(in defaults: UserDefaults = .standard) {
    let store = FeedReadingPosition(account: "", window: nil, defaults: defaults)
    let kept = store.entries(now: Date()).filter { entry in
      FeedReadingPosition(
        account: entry.account, window: entry.window, feed: entry.feed, defaults: defaults
      ).usesFollowingV2
    }
    guard !kept.isEmpty, let data = try? JSONEncoder().encode(kept) else {
      clearAll(in: defaults)
      return
    }
    defaults.set(data, forKey: positionsKey)
  }

  static func clearAll(in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: positionsKey)
  }

  private func entries(now: Date) -> [Entry] {
    guard let data = defaults.data(forKey: Self.positionsKey),
      let entries = try? JSONDecoder().decode([Entry].self, from: data)
    else { return [] }
    return entries.filter { (0...Self.lifetime).contains(now.timeIntervalSince($0.anchor.timestamp)) }
  }

  func load(now: Date = Date()) -> FeedViewportState.ScrollAnchor? {
    guard isEnabled else { return nil }
    return entries(now: now).first { $0.account == account && $0.window == window && $0.feed == feed }?.anchor
  }

  func save(_ anchor: FeedViewportState.ScrollAnchor?, now: Date = Date()) {
    guard isEnabled else { return }
    var current = entries(now: now).filter { $0.account != account || $0.window != window || $0.feed != feed }
    if let anchor {
      current.insert(Entry(account: account, feed: feed, window: window, anchor: anchor), at: 0)
    }
    if let data = try? JSONEncoder().encode(Array(current.prefix(32))) {
      defaults.set(data, forKey: Self.positionsKey)
    }
  }
}
