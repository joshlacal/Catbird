import Foundation
import Petrel
import Synchronization

// MARK: - Timeline Pace

/// How many posts a day a slowed-down account can show in Following, feeds and lists.
enum TimelinePace: Int, CaseIterable, Identifiable, Sendable {
  case one = 1
  case three = 3
  case five = 5

  static let `default`: TimelinePace = .three

  var id: Int { rawValue }

  var title: String {
    switch self {
    case .one:
      String(
        localized: "1 post a day", comment: "Slow-down option: show one post a day from this account in timelines.")
    case .three:
      String(
        localized: "3 posts a day", comment: "Slow-down option: show three posts a day from this account in timelines.")
    case .five:
      String(
        localized: "5 posts a day", comment: "Slow-down option: show five posts a day from this account in timelines.")
    }
  }

  /// Snaps a stored limit to the nearest offered option.
  init(storedLimit: Int) {
    self = Self.allCases.min { abs($0.rawValue - storedLimit) < abs($1.rawValue - storedLimit) } ?? .default
  }
}

// MARK: - Feed Item Owner

/// Who a feed item belongs to for the per-account timeline options.
///
/// A repost belongs to the account that reposted it; anything else belongs to the post's author.
struct TimelineItemOwner: Equatable, Sendable {
  let did: String
  /// Stable across reloads: a repost and the original post count as different items.
  let itemKey: String
  let date: Date

  init(_ item: AppBskyFeedDefs.FeedViewPost) {
    self.init(post: item.post, reason: item.reason)
  }

  /// The owner of a tuned slice: its repost, or the post it is shown for.
  init?(slice: FeedSlice) {
    guard let post = slice.mainPost else { return nil }
    self.init(post: post, reason: slice.reason)
  }

  private init(post: AppBskyFeedDefs.PostView, reason: AppBskyFeedDefs.FeedViewPostReasonUnion?) {
    if case .appBskyFeedDefsReasonRepost(let repost) = reason {
      did = repost.by.did.didString()
      itemKey = "repost:\(did):\(post.uri.uriString())"
      date = repost.indexedAt.date
    } else {
      did = post.author.did.didString()
      itemKey = post.uri.uriString()
      date = post.indexedAt.date
    }
  }
}

// MARK: - Pacing Ledger

/// Remembers which items from each slowed-down account were shown on each day, so the same few
/// stay visible across refreshes and paging and later ones stay hidden until the next day.
///
/// The ledger is kept on this device only, scoped to one signed-in account. It is read from the
/// feed tuner off the main actor, so its state lives behind a mutex.
final class TimelinePacingLedger: Sendable {
  private struct State: Codable {
    /// Author DID → day key (`yyyy-MM-dd`, device calendar) → shown item keys, in the order admitted.
    var shown: [String: [String: [String]]] = [:]
  }

  private static let retainedDays = 3

  private let state: Mutex<State>
  private let limits: Mutex<[String: Int]>
  private let storageKey: String?
  private let defaults: UserDefaults?
  private let calendar: Calendar

  /// - Parameters:
  ///   - storageKey: Where admissions persist; `nil` keeps the ledger in memory only.
  ///   - calendar: Defines what "a day" means; the device's current calendar by default.
  init(storageKey: String?, defaults: UserDefaults?, calendar: Calendar = .autoupdatingCurrent) {
    self.storageKey = storageKey
    self.defaults = defaults
    self.calendar = calendar
    var loaded = State()
    if let storageKey, let data = defaults?.data(forKey: storageKey),
      let decoded = try? JSONDecoder().decode(State.self, from: data)
    {
      loaded = decoded
    }
    state = Mutex(loaded)
    limits = Mutex([:])
  }

  /// Replaces the per-account daily limits. Accounts not listed are not paced.
  func setLimits(_ newLimits: [String: Int]) {
    limits.withLock { $0 = newLimits }
  }

  var isEmpty: Bool { limits.withLock { $0.isEmpty } }

  /// Whether an item from `owner` may be shown. Admits it, and remembers that, while the
  /// account is under its limit for the item's day. Items already admitted always pass.
  func admits(_ owner: TimelineItemOwner) -> Bool {
    guard let limit = limits.withLock({ $0[owner.did] }) else { return true }
    let day = dayKey(for: owner.date)
    let (admitted, changed) = state.withLock { state -> (Bool, Bool) in
      var shownToday = state.shown[owner.did]?[day] ?? []
      if shownToday.contains(owner.itemKey) { return (true, false) }
      guard shownToday.count < max(limit, 0) else { return (false, false) }
      shownToday.append(owner.itemKey)
      state.shown[owner.did, default: [:]][day] = shownToday
      return (true, true)
    }
    if changed { persist() }
    return admitted
  }

  /// Keeps the slices that fit each slowed-down account's daily limit, in order.
  ///
  /// Run this after every other filter, so only slices that would otherwise show count toward
  /// the limit. The viewer's own posts and reposts always stay.
  func pace(_ slices: [FeedSlice], viewerDID: String?) -> [FeedSlice] {
    guard !isEmpty else { return slices }
    return slices.filter { slice in
      guard let owner = TimelineItemOwner(slice: slice), owner.did != viewerDID else { return true }
      return admits(owner)
    }
  }

  /// Forgets what was shown for one account, for example after it stops being slowed down.
  func forget(did: String) {
    let removed = state.withLock { $0.shown.removeValue(forKey: did) != nil }
    if removed { persist() }
  }

  /// Drops days older than the retention window.
  func prune(now: Date = Date()) {
    guard let cutoff = calendar.date(byAdding: .day, value: -Self.retainedDays, to: now) else { return }
    let cutoffKey = dayKey(for: cutoff)
    let changed = state.withLock { state -> Bool in
      var changed = false
      for (did, days) in state.shown {
        let kept = days.filter { $0.key >= cutoffKey }
        if kept.count != days.count {
          changed = true
          state.shown[did] = kept.isEmpty ? nil : kept
        }
      }
      return changed
    }
    if changed { persist() }
  }

  func dayKey(for date: Date) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  private func persist() {
    guard let storageKey, let defaults else { return }
    let snapshot = state.withLock { $0 }
    if let data = try? JSONEncoder().encode(snapshot) {
      defaults.set(data, forKey: storageKey)
    }
  }
}
