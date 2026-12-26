import CatbirdMLSCore
import Foundation
import OSLog
import Petrel

// MARK: - Viewer-Aware Smart Split (`Spec §7.1`, `2a`)

/// Deterministic 4-bucket classification for contacts selected for an encrypted group.
enum MLSGroupInviteBucket: String, Equatable, Hashable, Sendable, CaseIterable {
  /// Capable, not blocked, and `allowIncoming == .all` or (`allowIncoming == .following` && target follows viewer).
  case directNativeInvite
  /// Neither blocked nor opted out, and unable to receive a direct native invitation.
  case scopedInviteLink
  /// Explicitly opted out via `allowIncoming == .none` (`2a`).
  case excludedAllowIncomingNone
  /// Blocked in either direction (direct block or list block).
  case excludedBlocked
}

/// Viewer-to-target social relationship edge distilled from `app.bsky.graph.getRelationships`.
struct MLSContactRelationshipSnapshot: Equatable, Hashable, Sendable {
  let targetFollowsViewer: Bool
  let isBlocked: Bool

  static let neutral = MLSContactRelationshipSnapshot(targetFollowsViewer: false, isBlocked: false)

  init(targetFollowsViewer: Bool, isBlocked: Bool) {
    self.targetFollowsViewer = targetFollowsViewer
    self.isBlocked = isBlocked
  }

  init(relationship: AppBskyGraphDefs.Relationship) {
    self.targetFollowsViewer = relationship.followedBy != nil
    self.isBlocked = relationship.blocking != nil
      || relationship.blockedBy != nil
      || relationship.blockingByList != nil
      || relationship.blockedByList != nil
  }
}

/// Complete viewer-aware Smart Split result preserving caller selection order.
struct MLSGroupSmartSplitResult: Equatable, Sendable {
  let directNativeInvite: [String]
  let scopedInviteLink: [String]
  let excludedAllowIncomingNone: [String]
  let excludedBlocked: [String]
  let bucketByDID: [String: MLSGroupInviteBucket]

  static let empty = MLSGroupSmartSplitResult(
    directNativeInvite: [],
    scopedInviteLink: [],
    excludedAllowIncomingNone: [],
    excludedBlocked: [],
    bucketByDID: [:]
  )

  var hasScopedLinks: Bool { !scopedInviteLink.isEmpty }
  var hasExcluded: Bool { !excludedAllowIncomingNone.isEmpty || !excludedBlocked.isEmpty }
  var totalEligibleCount: Int { directNativeInvite.count + scopedInviteLink.count }
}

/// Pure, deterministic classifier implementing Spec §7.1 (`2a`).
enum MLSGroupSmartSplit {
  static let maxGroupParticipants = 99
  static let relationshipBatchLimit = 30

  static func bucket(
    capabilityInfo: MLSChatCapabilityInfo?,
    relationship: MLSContactRelationshipSnapshot?
  ) -> MLSGroupInviteBucket {
    let rel = relationship ?? .neutral
    if rel.isBlocked {
      return .excludedBlocked
    }

    let policy = capabilityInfo?.allowIncoming ?? .all
    let isCapable = capabilityInfo?.isCapable == true
    switch (policy, isCapable) {
    case (.none, _):
      return .excludedAllowIncomingNone
    case (.all, true):
      return .directNativeInvite
    case (.following, true) where rel.targetFollowsViewer:
      return .directNativeInvite
    default:
      return .scopedInviteLink
    }
  }

  static func classify(
    orderedDIDs: [String],
    viewerDID: String? = nil,
    capabilities: [String: MLSChatCapabilityInfo],
    relationships: [String: MLSContactRelationshipSnapshot]
  ) -> MLSGroupSmartSplitResult {
    let normalizedViewer = viewerDID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var seen = Set<String>()
    var direct: [String] = []
    var scoped: [String] = []
    var allowNone: [String] = []
    var blocked: [String] = []
    var byDID: [String: MLSGroupInviteBucket] = [:]

    for raw in orderedDIDs {
      let did = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let key = did.lowercased()
      guard !did.isEmpty, key != normalizedViewer, seen.insert(key).inserted else {
        continue
      }
      let cap = capabilities[did] ?? capabilities[key]
      let rel = relationships[did] ?? relationships[key]
      let assigned = bucket(capabilityInfo: cap, relationship: rel)
      byDID[did] = assigned
      switch assigned {
      case .directNativeInvite:
        direct.append(did)
      case .scopedInviteLink:
        scoped.append(did)
      case .excludedAllowIncomingNone:
        allowNone.append(did)
      case .excludedBlocked:
        blocked.append(did)
      }
    }

    return MLSGroupSmartSplitResult(
      directNativeInvite: direct,
      scopedInviteLink: scoped,
      excludedAllowIncomingNone: allowNone,
      excludedBlocked: blocked,
      bucketByDID: byDID
    )
  }
}

// MARK: - Live Resolver (MLSChatCapabilityResolver + Batched getRelationships)

/// Resolves viewer-aware Smart Split eligibility by combining `MLSChatCapabilityResolver.capabilityInfos`
/// with batched `app.bsky.graph.getRelationships` (≤30 DIDs per batch).
enum MLSGroupInviteEligibilityResolver {
  private static let logger = Logger(subsystem: "blue.catbird", category: "MLSGroupSmartSplit")

  static func resolve(
    dids: [String],
    viewerDID: String,
    client: ATProtoClient?,
    capabilityResolver: MLSChatCapabilityResolver = .shared,
    forceRefresh: Bool = false
  ) async -> MLSGroupSmartSplitResult {
    let normalizedViewer = viewerDID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var seen = Set<String>()
    let uniqueDIDs = dids
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && $0.lowercased() != normalizedViewer && seen.insert($0.lowercased()).inserted }

    guard !uniqueDIDs.isEmpty else { return .empty }

    async let capabilitiesTask = capabilityResolver.capabilityInfos(for: uniqueDIDs, forceRefresh: forceRefresh)
    async let relationshipsTask = fetchRelationships(dids: uniqueDIDs, viewerDID: viewerDID, client: client)

    let (capabilities, relationships) = await (capabilitiesTask, relationshipsTask)
    return MLSGroupSmartSplit.classify(
      orderedDIDs: uniqueDIDs,
      viewerDID: viewerDID,
      capabilities: capabilities,
      relationships: relationships
    )
  }

  static func fetchRelationships(
    dids: [String],
    viewerDID: String,
    client: ATProtoClient?
  ) async -> [String: MLSContactRelationshipSnapshot] {
    guard let client, !dids.isEmpty else { return [:] }
    guard let actorDID = try? DID(didString: viewerDID) else { return [:] }

    var results: [String: MLSContactRelationshipSnapshot] = [:]
    let batchSize = MLSGroupSmartSplit.relationshipBatchLimit
    var index = 0
    while index < dids.count {
      let end = min(index + batchSize, dids.count)
      let chunk = Array(dids[index ..< end])
      index = end

      let otherIdentifiers: [ATIdentifier] = chunk.compactMap { raw in
        (try? DID(didString: raw)).map { .did($0) }
      }
      guard !otherIdentifiers.isEmpty else { continue }

      do {
        let params = AppBskyGraphGetRelationships.Parameters(
          actor: .did(actorDID),
          others: otherIdentifiers
        )
        let (code, output) = try await client.app.bsky.graph.getRelationships(input: params)
        guard (200 ... 299).contains(code), let output else { continue }
        for item in output.relationships {
          if case .appBskyGraphDefsRelationship(let rel) = item {
            results[rel.did.didString()] = MLSContactRelationshipSnapshot(relationship: rel)
          }
        }
      } catch {
        logger.warning("getRelationships batch failed: \(error.localizedDescription, privacy: .public)")
      }
    }
    return results
  }
}

// MARK: - Title, Expiry, Facet & Routing Planners

enum MLSGroupTitleHelper {
  /// Returns the trimmed custom title if non-empty; otherwise builds a human-readable
  /// fallback title from selected participants or `"New Group"` for solo groups (`Spec §7.1`).
  static func effectiveTitle(
    customTitle: String?,
    participants: [MLSParticipantViewModel]
  ) -> String {
    if let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
      return trimmed
    }
    let names = participants.map { participant -> String in
      if let display = participant.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
         !display.isEmpty {
        return display
      }
      return "@\(participant.handle)"
    }
    switch names.count {
    case 0:
      return String(localized: "New Group", comment: "Default title for a newly created solo encrypted group")
    case 1:
      return names[0]
    case 2:
      return String(
        localized: "\(names[0]) & \(names[1])",
        comment: "Auto-generated group title from two member names"
      )
    default:
      let remaining = names.count - 2
      return String(
        localized: "\(names[0]), \(names[1]) & \(remaining) \(remaining == 1 ? "other" : "others")",
        comment: "Auto-generated group title from three or more member names"
      )
    }
  }
}

struct MLSInviteRoutingLink: Equatable, Hashable, Identifiable, Sendable {
  var id: String { urlString }
  let urlString: String
  let mode: InviteLinkModeDto
  let restrictedByAllowlist: Bool
  let expiresAt: String?

  init?(_ link: InviteLinkInfo) {
    guard let urlString = link.inviteUrl else { return nil }
    self.urlString = urlString
    self.mode = link.mode
    self.restrictedByAllowlist = !(link.allowedDids ?? []).isEmpty
    self.expiresAt = link.expiresAt
  }
}

enum MLSInviteLinkDefaults {
  /// Default 14-day expiry for `allowedDids`-scoped invite links (`Spec §7.1`, `§7.2`).
  static let scopedLinkLifetimeSeconds: TimeInterval = 14 * 24 * 60 * 60

  static func iso8601Expiry(adding seconds: TimeInterval, from now: Date = Date()) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: now.addingTimeInterval(seconds))
  }

  static func defaultScopedLinkExpiry(from now: Date = Date()) -> String {
    iso8601Expiry(adding: scopedLinkLifetimeSeconds, from: now)
  }

  static func formattedExpiry(_ isoString: String) -> String? {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = parser.date(from: isoString) ?? ISO8601DateFormatter().date(from: isoString)
    return date?.formatted(date: .abbreviated, time: .shortened)
  }

  static var linkUnavailableAfterCreation: String {
    String(
      localized: "Group created. The invite link is unavailable. You can create a link in group settings.",
      comment: "Toast shown after successfully creating a group when its initial invite link could not be shared."
    )
  }

  static func defaultInviteMessage(groupTitle: String, inviteUrl: String) -> String {
    String(
      localized: "Join our encrypted group ‘\(groupTitle)’ on Catbird: \(inviteUrl)",
      comment: "Pre-filled explicit invite message posted into Bluesky Chat (%1$@ = group title, %2$@ = invite URL)"
    )
  }

  private static let inviteLinkRegex = try? NSRegularExpression(
    pattern: #"https://(?:catbird\.blue|catmos\.catbird\.blue)/join#[A-Za-z0-9_-]+"#,
    options: []
  )

  /// Builds explicit `app.bsky.richtext.facet#link` facets for every encrypted group invite URL
  /// present in `text`, preserving `#fragment` byte-for-byte (`Spec §7.2`, `§7.3`).
  static func linkFacets(in text: String) -> [AppBskyRichtextFacet] {
    guard text.contains("/join#"), let regex = Self.inviteLinkRegex else {
      return []
    }
    var facets: [AppBskyRichtextFacet] = []
    let nsText = text as NSString
    let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
    for match in matches {
      guard let swiftRange = Range(match.range, in: text) else { continue }
      let matchedURL = String(text[swiftRange])
      let byteStart = text[text.startIndex..<swiftRange.lowerBound].utf8.count
      let byteEnd = byteStart + text[swiftRange].utf8.count
      let slice = AppBskyRichtextFacet.ByteSlice(byteStart: byteStart, byteEnd: byteEnd)
      let link = AppBskyRichtextFacet.Link(uri: URI(uriString: matchedURL))
      let feature = AppBskyRichtextFacet.AppBskyRichtextFacetFeaturesUnion.appBskyRichtextFacetLink(link)
      facets.append(AppBskyRichtextFacet(index: slice, features: [feature]))
    }
    return facets
  }
}

/// Per-recipient Bluesky DM availability state used by `MLSInviteRoutingSheet`.
/// Distinguishes a confirmed refusal (`.closed`) from a transient check failure (`.unknown`)
/// so a network hiccup never falsely claims the recipient's Bluesky DMs are closed.
enum MLSInviteDMCheckStatus: Equatable, Hashable, Sendable {
  case checking
  case available
  case closed
  case unknown

  init(canMessageResult: Bool?) {
    switch canMessageResult {
    case true: self = .available
    case false: self = .closed
    case nil: self = .unknown
    }
  }

  /// Whether the UI should still offer an explicit "Send" action for this recipient.
  var allowsDirectSendAttempt: Bool {
    self == .available || self == .unknown
  }
}

/// Pure routing decision for `MLSInviteRoutingSheet` (`Spec §7.1`).
enum MLSInviteRoutingPlan: Equatable, Sendable {
  /// ≥2 scoped contacts accept Bluesky DMs: offer 1-tap Bluesky Group DM + per-contact send + share fallback.
  case blueskyGroupDM(messageableDIDs: [String], fallbackDIDs: [String])
  /// Exactly 1 scoped contact accepts Bluesky DMs: offer per-contact Send + share fallback.
  case perContactDM(messageableDIDs: [String], fallbackDIDs: [String])
  /// 0 scoped contacts accept Bluesky DMs: show Copy Link / System Share / QR Code fallback.
  case manualShareOnly(fallbackDIDs: [String])

  static func make(
    scopedDIDs: [String],
    canMessageByDID: [String: Bool]
  ) -> MLSInviteRoutingPlan {
    var messageable: [String] = []
    var fallback: [String] = []
    for did in scopedDIDs {
      if canMessageByDID[did] == true {
        messageable.append(did)
      } else {
        fallback.append(did)
      }
    }
    if messageable.count >= 2 {
      return .blueskyGroupDM(messageableDIDs: messageable, fallbackDIDs: fallback)
    } else if messageable.count == 1 {
      return .perContactDM(messageableDIDs: messageable, fallbackDIDs: fallback)
    } else {
      return .manualShareOnly(fallbackDIDs: fallback)
    }
  }

  static func make(
    scopedDIDs: [String],
    dmStatusByDID: [String: MLSInviteDMCheckStatus]
  ) -> MLSInviteRoutingPlan {
    let boolMap = dmStatusByDID.compactMapValues { status -> Bool? in
      switch status {
      case .available: return true
      case .closed: return false
      case .checking, .unknown: return nil
      }
    }
    return make(scopedDIDs: scopedDIDs, canMessageByDID: boolMap)
  }

  var supportsBlueskyGroupDM: Bool {
    if case .blueskyGroupDM = self { return true }
    return false
  }
}

// MARK: - Entry-Point Prefill & Solo Hero Banner Store

/// Pre-populated state for launching `NewConversationView` straight into Encrypted Group creation
/// from a 1:1 encrypted DM, Circle, or Bluesky List (`Spec §7.4`).
struct EncryptedGroupPrefill: Identifiable, Sendable {
  let id = UUID()
  let initialTitle: String
  let participants: [MLSParticipantViewModel]
  let truncatedCount: Int

  init(
    initialTitle: String = "",
    participants: [MLSParticipantViewModel],
    knownTotalCount: Int? = nil,
    maxParticipants: Int = MLSGroupSmartSplit.maxGroupParticipants
  ) {
    self.initialTitle = initialTitle
    let effectiveTotal = max(participants.count, knownTotalCount ?? participants.count)
    if participants.count > maxParticipants {
      self.participants = Array(participants.prefix(maxParticipants))
      self.truncatedCount = effectiveTotal - maxParticipants
    } else if effectiveTotal > maxParticipants {
      self.participants = participants
      self.truncatedCount = effectiveTotal - maxParticipants
    } else {
      self.participants = participants
      self.truncatedCount = 0
    }
  }
}

/// Retains freshly minted solo-group invite links in memory so `MLSConversationDetailView`
/// immediately presents the inline "Invite People" hero banner upon opening (`Spec §7.1`).
@MainActor
@Observable
final class MLSSoloGroupInviteBannerStore {
  static let shared = MLSSoloGroupInviteBannerStore()

  private var pendingLinksByConversationId: [String: InviteLinkInfo] = [:]
  private var dismissedConversationIDs: Set<String> = []

  func store(_ link: InviteLinkInfo, for conversationId: String) {
    dismissedConversationIDs.remove(conversationId)
    pendingLinksByConversationId[conversationId] = link
  }

  /// Restores an active invite link for an empty group unless the user explicitly dismissed the banner.
  func restoreIfNotDismissed(_ link: InviteLinkInfo, for conversationId: String) {
    guard !dismissedConversationIDs.contains(conversationId),
          pendingLinksByConversationId[conversationId] == nil else {
      return
    }
    pendingLinksByConversationId[conversationId] = link
  }

  func link(for conversationId: String) -> InviteLinkInfo? {
    pendingLinksByConversationId[conversationId]
  }

  func isDismissed(_ conversationId: String) -> Bool {
    dismissedConversationIDs.contains(conversationId)
  }

  func dismiss(for conversationId: String) {
    pendingLinksByConversationId.removeValue(forKey: conversationId)
    dismissedConversationIDs.insert(conversationId)
  }
}
