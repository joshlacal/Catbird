#if os(iOS)
import Foundation
import Nuke
import Petrel
import UIKit

// MARK: - Native Feed Row Preparation

/// The work `NativeFeedRowPreparer` moves off the main actor for rows that are about to scroll
  /// in: each post's decision (its header strings, attributed text and counts), its
/// layout at the width cells have, and its relative time strings.
///
/// Every function here is a pure function of its inputs, the same functions the main-actor path
/// calls, so a prepared row is exactly the row the main actor would build. Results are keyed as
/// the main actor keys its own: decisions by the post's content signature under one set of row
/// settings, layouts by `FeedRowLayoutStore.Key`, and time strings by the time text they were
/// computed with.
enum NativeFeedRowPreparation {
  /// The most posts one batch prepares; smaller chunks keep `FeedRowPrepareBatch` latency and
  /// main-actor `finish` bursts short while `NativeFeedRowPreparationWindow.ahead` keeps the
  /// lookahead window 24 rows deep.
  static let batchSize = 12

  /// One post to prepare, captured on the main actor.
  enum Entry: Sendable {
      /// A post with no decision yet for its content, with what the decision is made from.
    case classify(postID: String, signature: FeedPostContentSignature, source: NativeFeedRowSupport.Entry)
    /// A post the main actor already decided for this content: only its layout and time strings
    /// are prepared.
    case decided(postID: String, signature: FeedPostContentSignature, decision: NativeFeedRowCoordinator.Decision)

    var postID: String {
      switch self {
      case .classify(let postID, _, _), .decided(let postID, _, _): postID
      }
    }

    var signature: FeedPostContentSignature {
      switch self {
      case .classify(_, let signature, _), .decided(_, let signature, _): signature
      }
    }
  }

  /// Posts to prepare under one set of row settings, at one layout width.
  struct Batch: Sendable {
    /// Tells the preparer's batches apart.
    let id: Int
    /// The preparer's generation when the batch was taken; a batch from an earlier generation
    /// (other settings, typography or width) is discarded.
    let generation: Int
    let width: CGFloat
    let settings: NativeFeedRowCoordinator.Settings
    let entries: [Entry]
    /// Whether this batch should build layout-sized Nuke prefetch requests off the main actor.
    let prefetchImages: Bool

    init(
      id: Int,
      generation: Int,
      width: CGFloat,
      settings: NativeFeedRowCoordinator.Settings,
      entries: [Entry],
      prefetchImages: Bool = false
    ) {
      self.id = id
      self.generation = generation
      self.width = width
      self.settings = settings
      self.entries = entries
      self.prefetchImages = prefetchImages
    }
  }

  /// What the main actor stores for one prepared post.
  struct Prepared: Sendable {
    let postID: String
    let signature: FeedPostContentSignature
    let decision: NativeFeedRowCoordinator.Decision
      /// The row's layout, with the key it is stored under; `nil` for an entry that cannot be read and for a
      /// row with a SwiftUI view, whose height only the main actor can measure.
    let layout: FeedRowLayoutStore.Prepared?
    /// The native row's time strings, from the same instant as the layout's time text.
    let time: RowTime?
    /// The quoted post's time strings, if the row carries a native quote embed.
    let quoteTime: RowTime?
    /// The parent post's time strings, if the row carries a native 2-post reply parent.
    let parentTime: RowTime?
    /// The parent post's quoted-post time strings, if the parent carries a native quote embed.
    let parentQuoteTime: RowTime?
    /// Layout-sized Nuke image requests computed off the main actor for memory-cache warming.
    let prefetchRequests: [ImageRequest]

    init(
      postID: String,
      signature: FeedPostContentSignature,
      decision: NativeFeedRowCoordinator.Decision,
      layout: FeedRowLayoutStore.Prepared?,
      time: RowTime?,
      quoteTime: RowTime?,
      parentTime: RowTime?,
      parentQuoteTime: RowTime?,
      prefetchRequests: [ImageRequest] = []
    ) {
      self.postID = postID
      self.signature = signature
      self.decision = decision
      self.layout = layout
      self.time = time
      self.quoteTime = quoteTime
      self.parentTime = parentTime
      self.parentQuoteTime = parentQuoteTime
      self.prefetchRequests = prefetchRequests
    }
  }

  // MARK: - Running

  /// Prepares `batch` on a background thread. Cancelling the calling task stops the work between
  /// posts; what was prepared by then is returned, and the caller decides whether it still applies.
  static func run(_ batch: Batch) async -> [Prepared] {
    let work = Task.detached(priority: .userInitiated) { prepare(batch) }
    return await withTaskCancellationHandler {
      await work.value
    } onCancel: {
      work.cancel()
    }
  }

  /// Prepares `batch` on the calling thread.
  static func prepare(_ batch: Batch) -> [Prepared] {
    let interval = PerformanceSignposts.beginInterval("FeedRowPrepareBatch")
    defer { PerformanceSignposts.endInterval("FeedRowPrepareBatch", interval) }
    var prepared: [Prepared] = []
    prepared.reserveCapacity(batch.entries.count)
    for entry in batch.entries {
      if Task.isCancelled { break }
      let decision: NativeFeedRowCoordinator.Decision
      switch entry {
      case .classify(let postID, let signature, let source):
        decision = NativeFeedRowCoordinator.decide(
          postID: postID, entry: source, signature: signature, settings: batch.settings)
      case .decided(_, _, let existing):
        decision = existing
      }
      guard case .native(let row) = decision else {
        prepared.append(Prepared(
          postID: entry.postID, signature: entry.signature, decision: decision,
          layout: nil, time: nil, quoteTime: nil, parentTime: nil, parentQuoteTime: nil))
        continue
      }
        let time = RowTime(createdAt: row.createdAt, edited: row.postBox.post.editedAt != nil)
      let quoteTime = row.embed?.quoteIndexedAt.map { RowTime(createdAt: $0) }
      let parentTime = row.parentPost.map { RowTime(createdAt: $0.createdAt) }
      let parentQuoteTime = row.parentPost?.embed?.quoteIndexedAt.map { RowTime(createdAt: $0) }
        guard !row.needsMeasuring else {
          prepared.append(
            Prepared(
              postID: entry.postID, signature: entry.signature, decision: decision, layout: nil, time: time,
              quoteTime: quoteTime, parentTime: parentTime, parentQuoteTime: parentQuoteTime))
          continue
        }
      let input = NativeFeedRowCoordinator.layoutInput(
        for: row, width: batch.width, timeText: time.text, quoteTimeText: quoteTime?.text,
        parentTimeText: parentTime?.text, parentQuoteTimeText: parentQuoteTime?.text,
        settings: batch.settings)
      let preparedLayout = FeedRowLayoutStore.Prepared(input)
      let prefetchRequests = batch.prefetchImages
        ? NativeFeedRowCoordinator.imagePrefetchRequests(
          for: row, layout: preparedLayout.layout, scale: batch.settings.displayScale)
        : []
      prepared.append(Prepared(
        postID: entry.postID, signature: entry.signature, decision: decision,
        layout: preparedLayout, time: time, quoteTime: quoteTime,
        parentTime: parentTime, parentQuoteTime: parentQuoteTime,
        prefetchRequests: prefetchRequests))
    }
    return prepared
  }

  // MARK: - Time

  /// A post's relative time as the header shows it ("9m") and as VoiceOver reads it ("9 minutes
  /// ago"), computed at the same instant.
  struct RowTime: Equatable, Sendable {
    let createdAt: Date
    let text: String
    let accessibilityLabel: String
    private let validRange: Range<Date>?

      let edited: Bool

      init(createdAt: Date, edited: Bool = false, now: Date = Date()) {
      self.createdAt = createdAt
        self.edited = edited
        let short = shortTimeAgoString(from: createdAt, relativeTo: now)
        let spoken = formatTimeAgo(from: createdAt, forAccessibility: true, relativeTo: now)

        text = edited ? String(localized: "\(short) · Edited") : short
        accessibilityLabel = edited ? String(localized: "\(spoken), edited") : spoken
      let age = now.timeIntervalSince(createdAt)
      // Recently published rows change at elapsed-minute boundaries. Older dates change either at
      // local midnight (for RelativeDateTimeFormatter's named day boundaries) or at an elapsed
      // hour/day boundary (with a 1-hour DST safety margin for multi-day dates).
      if age >= 60, age < 23 * 3600 {
        let nextMinute = floor(age / 60) + 1
        validRange = now..<createdAt.addingTimeInterval(nextMinute * 60)
      } else if age >= 23 * 3600 {
        let calendar = Calendar.current
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
          ?? now.addingTimeInterval(3600)
        let nextElapsed: Date
        if age < 25 * 3600 {
          let nextHour = floor(age / 3600) + 1
          nextElapsed = createdAt.addingTimeInterval(nextHour * 3600)
        } else {
          let nextDay = floor(age / 86_400) + 1
          let safeDayBoundary = createdAt.addingTimeInterval(nextDay * 86_400 - 3600)
          if safeDayBoundary > now {
            nextElapsed = safeDayBoundary
          } else {
            let nextMinute = floor(age / 60) + 1
            nextElapsed = createdAt.addingTimeInterval(nextMinute * 60)
          }
        }
        let upper = min(nextMidnight, nextElapsed)
        validRange = upper > now ? (now..<upper) : nil
      } else {
        validRange = nil
      }
    }

    func isStillValid(for createdAt: Date, at now: Date = Date()) -> Bool {
      self.createdAt == createdAt && validRange?.contains(now) == true
    }

    static func == (lhs: RowTime, rhs: RowTime) -> Bool {
      lhs.createdAt == rhs.createdAt
        && lhs.text == rhs.text
        && lhs.accessibilityLabel == rhs.accessibilityLabel
    }
  }
}

// MARK: - Preparation Window

/// Follows the post the feed shows as it scrolls and says which posts to prepare next: a window
/// ahead in the direction of travel and a few posts behind, so the first rows of a reversal are
/// prepared too and the reversal itself asks for a window the other way.
///
/// Indexes are positions in the snapshot's posts; the window starts over (`reset`) whenever a
/// snapshot is applied, since the positions may have moved.
struct NativeFeedRowPreparationWindow: Equatable {
  enum Direction: Equatable {
    case forward, backward
  }

  /// Posts prepared ahead of the shown post in the direction of travel.
  static let ahead = 24
  /// Posts prepared behind the shown post when the window starts over.
  static let behind = 8
  /// A new window is asked for once at most this many posts ahead of the shown one are covered.
  static let threshold = 12

  /// The posts already asked for.
  private(set) var covered: Range<Int>?
  private(set) var direction: Direction = .forward
  private var lastIndex: Int?

  /// Starts over at `index` of `count` posts and returns the posts to prepare around it.
  mutating func reset(at index: Int, count: Int) -> Range<Int> {
    guard count > 0 else {
      covered = nil
      lastIndex = nil
      return 0..<0
    }
    let index = min(max(0, index), count - 1)
    lastIndex = index
    let range = window(around: index, count: count)
    covered = range
    return range
  }

  /// The posts to prepare now that the post at `index` of `count` is shown, or `nil` while the
  /// posts ahead of it are already covered.
  mutating func advance(to index: Int, count: Int) -> Range<Int>? {
    guard count > 0, index >= 0, index < count else { return nil }
    if let lastIndex, index != lastIndex { direction = index > lastIndex ? .forward : .backward }
    lastIndex = index
    guard let covered, covered.contains(index), covered.upperBound <= count else {
      // A jump past what was asked for, or a feed that got shorter: start over here.
      let range = window(around: index, count: count)
      self.covered = range
      return range
    }
    switch direction {
    case .forward:
      guard covered.upperBound < count, covered.upperBound - (index + 1) < Self.threshold else { return nil }
      let range = covered.upperBound..<min(count, index + 1 + Self.ahead)
      self.covered = covered.lowerBound..<range.upperBound
      return range
    case .backward:
      guard covered.lowerBound > 0, index - covered.lowerBound < Self.threshold else { return nil }
      let range = max(0, index - Self.ahead)..<covered.lowerBound
      self.covered = range.lowerBound..<covered.upperBound
      return range
    }
  }

  private func window(around index: Int, count: Int) -> Range<Int> {
    switch direction {
    case .forward: max(0, index - Self.behind)..<min(count, index + 1 + Self.ahead)
    case .backward: max(0, index - Self.ahead)..<min(count, index + 1 + Self.behind)
    }
  }
}
#endif
