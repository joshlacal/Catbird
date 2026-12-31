import Foundation

enum CommunityReviewTarget: Codable, Hashable, Sendable {
  case follow(String)
  case pin(String)
}

enum CommunityReviewStatus: String, Codable, Sendable {
  case pending
  case checking
  case pendingSync
  case confirmed
  case alreadySatisfied
  case unavailable
  case failed

  var isUnfinished: Bool { self == .pending || self == .checking || self == .failed || self == .pendingSync }
}

/// Only explicitly authorized identifiers and their outcomes belong here.
/// Never retain profile, post, recommendation or moderation data in a receipt.
struct CommunityReviewReceipt: Codable {
  struct Entry: Codable, Equatable {
    let target: CommunityReviewTarget
    let sourceID: Int?
    let submitted: Bool
    let status: CommunityReviewStatus

    // Older receipts could mark a timed-out follow as failed. An explicit
    // rejection now clears submitted before a Retry can be offered.
    var uncertainFollow: Bool {
      if case .follow = target { return submitted && (status == .checking || status == .failed) }
      return false
    }
  }

  let id: UUID
  let createdAt: Date
  let catalogVersion: String
  let entries: [Entry]
  var revision: UUID?
}

@MainActor
final class CommunityReviewReceiptStore {
  private let defaults: UserDefaults?
  private let now: () -> Date
  private var ephemeral: [String: Data] = [:]
  private let lifetime: TimeInterval = 24 * 60 * 60

  var timestamp: Date { now() }

  init(defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init) {
    self.defaults = defaults
    self.now = now
  }

  nonisolated private static func key(_ accountDID: String) -> String {
    "communities.pendingReview.v1.\(accountDID)"
  }

  nonisolated static func clear(accountDID: String, in defaults: UserDefaults) {
    defaults.removeObject(forKey: key(accountDID))
  }

  /// A recovery candidate retains every uncertain follow until a fresh read
  /// confirms it. Normal callers cannot omit an unfinished target.
  func latest(
    accountDID: String, catalogVersion: String, offered: Set<CommunityReviewTarget>,
    recoverySources: Set<Int> = [], sourceID: (CommunityReviewTarget) -> Int?
  ) -> CommunityReviewReceipt? {
    for receipt in receipts(for: accountDID) where receipt.catalogVersion == catalogVersion {
      // Setup stops recommending newly followed people. A completed item may
      // disappear, but we must never rehydrate it or replace it with a new offer.
      let entries = receipt.entries
      guard Set(entries.map(\.target)).count == entries.count,
        entries.allSatisfy({ entry in
          if offered.contains(entry.target) { return sourceID(entry.target) == entry.sourceID }
          if entry.status == .confirmed || entry.status == .alreadySatisfied { return true }
          guard entry.uncertainFollow, let source = entry.sourceID, source >= 0, recoverySources.contains(source)
          else { return false }
          return sourceID(entry.target).map { $0 == source } ?? true
        })
      else { continue }
      guard entries.contains(where: { offered.contains($0.target) && $0.status.isUnfinished }) else { continue }
      let retained = entries.filter { offered.contains($0.target) || $0.uncertainFollow }
      return CommunityReviewReceipt(
        id: receipt.id, createdAt: receipt.createdAt, catalogVersion: catalogVersion,
        entries: retained, revision: receipt.revision)
    }
    return nil
  }

  func uncertainFollows(accountDID: String, excluding operationID: UUID) -> Set<CommunityReviewTarget> {
    let others = receipts(for: accountDID).filter { $0.id != operationID }
    return Set(others.flatMap(\.entries).filter(\.uncertainFollow).map(\.target))
  }

  func isCurrent(_ receipt: CommunityReviewReceipt, accountDID: String) -> Bool {
    receipts(for: accountDID).contains {
      $0.id == receipt.id && $0.revision == receipt.revision && $0.createdAt == receipt.createdAt
        && $0.catalogVersion == receipt.catalogVersion
    }
  }

  /// A different review can succeed after this person failed in a previous
  /// review. Discard that retry only, preserving the other choices and expiry.
  func retireFollow(
    _ target: CommunityReviewTarget, accountDID: String, excluding operationID: UUID
  ) -> Set<UUID> {
    guard case .follow = target else { return [] }
    var superseded = Set<UUID>()
    let remaining = receipts(for: accountDID).compactMap { receipt -> CommunityReviewReceipt? in
      guard receipt.id != operationID,
        receipt.entries.contains(where: { $0.target == target && $0.status.isUnfinished })
      else { return receipt }
      superseded.insert(receipt.id)
      let entries = receipt.entries.filter { $0.target != target }
      guard entries.contains(where: { $0.status.isUnfinished }) else { return nil }
      return CommunityReviewReceipt(
        id: receipt.id, createdAt: receipt.createdAt, catalogVersion: receipt.catalogVersion,
        entries: entries, revision: UUID())
    }
    if !superseded.isEmpty { persist(remaining, for: accountDID) }
    return superseded
  }

  /// A second window can finish, clear or supersede a review during any await.
  /// Never recreate a removed receipt. The compare and update are one main-actor turn.
  @discardableResult
  func update(
    _ receipt: CommunityReviewReceipt, accountDID: String,
    replacing expected: CommunityReviewReceipt? = nil
  ) -> Bool {
    guard (0..<lifetime).contains(now().timeIntervalSince(receipt.createdAt)) else { return false }
    var pending = receipts(for: accountDID)
    if let expected {
      guard receipt.id == expected.id, receipt.catalogVersion == expected.catalogVersion,
        receipt.createdAt == expected.createdAt, isCurrent(expected, accountDID: accountDID)
      else { return false }
      pending.removeAll { $0.id == receipt.id }
    } else if pending.contains(where: { $0.id == receipt.id }) {
      return false
    }
    if receipt.entries.contains(where: { $0.status.isUnfinished }) {
      if pending.count >= 8 {
        // Losing evidence of a possible follow could allow a duplicate write.
        guard let index = pending.lastIndex(where: { !$0.entries.contains(where: \.uncertainFollow) }) else {
          return false
        }
        pending.remove(at: index)
      }
      pending.insert(receipt, at: 0)
    }
    persist(pending, for: accountDID)
    return true
  }

  private func receipts(for accountDID: String) -> [CommunityReviewReceipt] {
    let key = Self.key(accountDID)
    guard let data = defaults?.data(forKey: key) ?? ephemeral[key] else { return [] }
    let stored = try? JSONDecoder().decode([CommunityReviewReceipt].self, from: data)
    let date = now()
    let active = (stored ?? []).filter { (0..<lifetime).contains(date.timeIntervalSince($0.createdAt)) }
    if active.count != stored?.count { persist(active, for: accountDID) }
    return active
  }

  private func persist(_ receipts: [CommunityReviewReceipt], for accountDID: String) {
    let key = Self.key(accountDID)
    let data = receipts.isEmpty ? nil : try? JSONEncoder().encode(receipts)
    if let defaults {
      defaults.set(data, forKey: key)
    } else {
      ephemeral[key] = data
    }
  }
}
