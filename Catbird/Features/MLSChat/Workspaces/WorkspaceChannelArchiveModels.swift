import CatbirdMLSCore
import Foundation

// MARK: - Wave 3 Channel History Visibility Presentation (`Spec §5.2`, `§7.1`)

enum WorkspaceHistoryVisibilityKind: String, CaseIterable, Identifiable, Sendable {
  case shared
  case rollingDays
  case fromJoin

  var id: String { rawValue }

  var title: String {
    switch self {
    case .shared:
      return String(localized: "Shared History", comment: "History visibility mode sharing full channel archive.")
    case .rollingDays:
      return String(localized: "Rolling Window", comment: "History visibility mode sharing recent N days of archive.")
    case .fromJoin:
      return String(localized: "From Join Only", comment: "History visibility mode with zero pre-join history.")
    }
  }

  var shortTitle: String {
    switch self {
    case .shared:
      return String(localized: "Shared", comment: "Short label for shared channel history.")
    case .rollingDays:
      return String(localized: "Rolling", comment: "Short label for rolling window channel history.")
    case .fromJoin:
      return String(localized: "From Join", comment: "Short label for from-join-only channel history.")
    }
  }

  var systemImage: String {
    switch self {
    case .shared: return "clock.arrow.circlepath"
    case .rollingDays: return "calendar.badge.clock"
    case .fromJoin: return "eye.slash"
    }
  }
}

enum WorkspaceHistoryVisibilityPresentation {
  static let defaultRollingDays: UInt32 = 30
  static let minRollingDays: UInt32 = 1
  static let maxRollingDays: UInt32 = 365
  static let rollingDayPresets: [UInt32] = [7, 30, 90]

  static func kind(for visibility: ChannelHistoryVisibilityDto) -> WorkspaceHistoryVisibilityKind {
    switch visibility {
    case .shared: return .shared
    case .rollingDays: return .rollingDays
    case .fromJoin: return .fromJoin
    }
  }

  static func visibility(
    for kind: WorkspaceHistoryVisibilityKind,
    rollingDays: UInt32 = defaultRollingDays
  ) -> ChannelHistoryVisibilityDto {
    switch kind {
    case .shared:
      return .shared
    case .rollingDays:
      return .rollingDays(rollingDays: clampedRollingDays(rollingDays))
    case .fromJoin:
      return .fromJoin
    }
  }

  static func clampedRollingDays(_ days: UInt32) -> UInt32 {
    min(max(days, minRollingDays), maxRollingDays)
  }

  static func label(for visibility: ChannelHistoryVisibilityDto) -> String {
    switch visibility {
    case .shared:
      return String(localized: "Shared History", comment: "Badge label for unlimited shared channel history.")
    case .rollingDays(let days):
      let clamped = clampedRollingDays(days)
      return String(
        localized: "Last \(clamped) \(clamped == 1 ? "Day" : "Days")",
        comment: "Badge label for rolling-days channel history window."
      )
    case .fromJoin:
      return String(localized: "From Join Only", comment: "Badge label for from-join-only channel history.")
    }
  }

  static func detail(for visibility: ChannelHistoryVisibilityDto) -> String {
    switch visibility {
    case .shared:
      return String(
        localized: "New members receive encrypted archive access to prior channel eras.",
        comment: "Description for shared channel history visibility."
      )
    case .rollingDays(let days):
      let clamped = clampedRollingDays(days)
      let unit = clamped == 1 ? "day" : "days"
      return String(
        localized: "New members receive encrypted archive access covering the last \(clamped) \(unit) only.",
        comment: "Description for rolling-days channel history visibility."
      )
    case .fromJoin:
      return String(
        localized: "New members see messages sent after they join, with per-epoch keys and zero prior history.",
        comment: "Description for from-join-only channel history visibility."
      )
    }
  }

  static func systemImage(for visibility: ChannelHistoryVisibilityDto) -> String {
    kind(for: visibility).systemImage
  }
}

// MARK: - Wave 3 Scrollback Source Presentation & State (`Spec §7.2`, `Task W3-3`)

struct WorkspaceScrollbackQuery: Sendable {
  let conversationId: String
  var beforeSeq: UInt64?
  var afterSeq: UInt64?
  var eraId: UInt64?
  var limit: UInt32?
}

struct WorkspaceScrollbackSourcePresentation: Equatable, Sendable {
  let badgeText: String
  let systemImage: String
  let tone: CatbirdTone
  let detailMessage: String
  let didFallbackToShards: Bool

  /// Only a recovery worth knowing about interrupts the conversation. A routine, verified load
  /// of older messages stays out of the way; Workspace Settings still shows where it came from.
  var needsAttention: Bool {
    if case .warning = tone { return true }
    return false
  }

  init(
    source: ChannelScrollbackSource,
    fallbackReason: String? = nil,
    recoveredEraLinks: UInt32 = 0,
    witnessRecoveredCount: UInt32 = 0,
    rejectedItemCount: UInt32 = 0
  ) {
    switch source {
    case .archiveIndexer:
      self.badgeText = String(
        localized: "Archive Indexer",
        comment: "Scrollback source badge when older channel messages came from the 1-request Archive Indexer."
      )
      self.systemImage = "bolt.horizontal.circle.fill"
      self.tone = .info
      self.didFallbackToShards = false
      self.detailMessage = Self.indexerDetailMessage(recoveredEraLinks: recoveredEraLinks)
    case .indexerWithShardFallback:
      self.badgeText = String(
        localized: "Archive + Shards",
        comment: "Scrollback source badge when gaps or tampering fell back transparently to per-era owner shards."
      )
      self.systemImage = "arrow.triangle.2.circlepath.circle.fill"
      self.tone = .warning
      self.didFallbackToShards = true
      self.detailMessage = Self.fallbackDetailMessage(
        fallbackReason: fallbackReason,
        witnessRecoveredCount: witnessRecoveredCount,
        rejectedItemCount: rejectedItemCount
      )
    case .perEraOwnerShards:
      self.badgeText = String(
        localized: "Owner Shards",
        comment: "Scrollback source badge when older channel messages were fetched directly from per-era owner shards."
      )
      self.systemImage = "externaldrive.badge.checkmark"
      self.tone = .neutral
      self.didFallbackToShards = true
      self.detailMessage = Self.ownerShardsDetailMessage(witnessRecoveredCount: witnessRecoveredCount)
    }
  }

  private static func indexerDetailMessage(recoveredEraLinks: UInt32) -> String {
    if recoveredEraLinks > 0 {
      return String(
        localized: "Verified older channel history loaded in 1 request across \(recoveredEraLinks) linked era(s).",
        comment: "Scrollback detail when archive indexer loaded history across linked eras."
      )
    }
    return String(
      localized: "Verified older channel history loaded in 1 request and checked locally.",
      comment: "Scrollback detail when archive indexer loaded verified history."
    )
  }

  private static func fallbackDetailMessage(
    fallbackReason: String?,
    witnessRecoveredCount: UInt32,
    rejectedItemCount: UInt32
  ) -> String {
    var extras: [String] = []
    if witnessRecoveredCount > 0 {
      extras.append("\(witnessRecoveredCount) witness-recovered")
    }
    if rejectedItemCount > 0 {
      extras.append("\(rejectedItemCount) unverified skipped")
    }
    if !extras.isEmpty {
      let joined = extras.joined(separator: ", ")
      return String(
        localized: "Recovered missing archive history directly from per-era owner shards (\(joined)).",
        comment: "Scrollback detail after transparent shard fallback with recovery stats."
      )
    }
    let trimmed = fallbackReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !trimmed.isEmpty {
      return String(
        localized: "Verified missing archive history directly from per-era owner shards.",
        comment: "Scrollback detail after transparent shard fallback."
      )
    }
    return String(
      localized: "Verified older channel history using Archive Indexer with transparent per-era shard recovery.",
      comment: "Scrollback detail after transparent shard fallback."
    )
  }

  private static func ownerShardsDetailMessage(witnessRecoveredCount: UInt32) -> String {
    if witnessRecoveredCount > 0 {
      return String(
        localized:
          "Loaded verified channel history directly from per-era owner shards (\(witnessRecoveredCount) via witnesses).",
        comment: "Scrollback detail when owner shards served history with witness recovery."
      )
    }
    return String(
      localized: "Loaded verified channel history directly from per-era owner Space shards.",
      comment: "Scrollback detail when owner shards served history directly."
    )
  }
}

struct WorkspaceChannelScrollbackState: Equatable, Sendable {
  var lastSource: ChannelScrollbackSource?
  var hasMoreArchivePages = true
  var nextBeforeSeq: UInt64?
  var fallbackReason: String?
  var rejectedItemCount: UInt32 = 0
  var recoveredEraLinks: UInt32 = 0
  var witnessRecoveredCount: UInt32 = 0
  var loadedArchiveMessageCount = 0
  var isLoading = false

  var presentation: WorkspaceScrollbackSourcePresentation? {
    guard let lastSource else { return nil }
    return WorkspaceScrollbackSourcePresentation(
      source: lastSource,
      fallbackReason: fallbackReason,
      recoveredEraLinks: recoveredEraLinks,
      witnessRecoveredCount: witnessRecoveredCount,
      rejectedItemCount: rejectedItemCount
    )
  }

  mutating func apply(_ page: ChannelScrollbackPage) {
    lastSource = page.source
    hasMoreArchivePages = page.hasMore
    nextBeforeSeq = page.nextBeforeSeq
    fallbackReason = page.fallbackReason
    rejectedItemCount += page.rejectedItemCount
    recoveredEraLinks += page.recoveredEraLinks
    witnessRecoveredCount += page.witnessRecoveredCount
    loadedArchiveMessageCount += page.messages.count
    isLoading = false
  }
}
