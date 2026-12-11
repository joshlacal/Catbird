import Foundation
import OSLog

/// Persistent supporter recognition state scoped to the user's Apple Account (not a Bluesky DID).
struct SupporterRecognitionRecord: Codable, Equatable, Sendable {
  var totalTipCount: Int = 0
  var supporterSince: Date?
  var latestContributionDate: Date?
  /// Persisted tip transaction IDs so re-delivered transactions across launches never double-count.
  var recordedTipTransactionIDs: Set<UInt64> = []
  /// Cached active subscription metadata for instant display on cold start before StoreKit reconciles.
  var cachedSubscriptionProductID: String?
  var cachedSubscriptionExpirationDate: Date?

  var hasTips: Bool { totalTipCount > 0 }

  /// Monotonically merges two recognition records (e.g. local defaults and iCloud KV store)
  /// without losing tip history or earliest/latest contribution timestamps.
  func merged(with other: SupporterRecognitionRecord) -> SupporterRecognitionRecord {
    let mergedIDs = recordedTipTransactionIDs.union(other.recordedTipTransactionIDs)
    let mergedTipCount = max(totalTipCount, other.totalTipCount, mergedIDs.count)

    let earliestStart: Date? = switch (supporterSince, other.supporterSince) {
    case let (lhs?, rhs?): min(lhs, rhs)
    case let (lhs?, nil): lhs
    case let (nil, rhs?): rhs
    case (nil, nil): nil
    }

    let latestContribution: Date? = switch (latestContributionDate, other.latestContributionDate) {
    case let (lhs?, rhs?): max(lhs, rhs)
    case let (lhs?, nil): lhs
    case let (nil, rhs?): rhs
    case (nil, nil): nil
    }

    // Prefer the cached subscription with the later expiration date (or whichever is present).
    let (mergedSubID, mergedSubExp): (String?, Date?) = switch (
      cachedSubscriptionProductID, other.cachedSubscriptionProductID
    ) {
    case let (lhsID?, rhsID?):
      switch (cachedSubscriptionExpirationDate, other.cachedSubscriptionExpirationDate) {
      case let (lhsExp?, rhsExp?):
        rhsExp > lhsExp ? (rhsID, rhsExp) : (lhsID, lhsExp)
      case (nil, let rhsExp?):
        (rhsID, rhsExp)
      case (let lhsExp?, nil):
        (lhsID, lhsExp)
      case (nil, nil):
        (lhsID, nil)
      }
    case let (lhsID?, nil):
      (lhsID, cachedSubscriptionExpirationDate)
    case let (nil, rhsID?):
      (rhsID, other.cachedSubscriptionExpirationDate)
    case (nil, nil):
      (nil, nil)
    }

    return SupporterRecognitionRecord(
      totalTipCount: mergedTipCount,
      supporterSince: earliestStart,
      latestContributionDate: latestContribution,
      recordedTipTransactionIDs: mergedIDs,
      cachedSubscriptionProductID: mergedSubID,
      cachedSubscriptionExpirationDate: mergedSubExp
    )
  }
}

/// Persistence abstraction for Apple-Account-scoped supporter recognition (local + iCloud KV store).
@MainActor
protocol SupportRecognitionPersistence {
  func load() -> SupporterRecognitionRecord
  func save(_ record: SupporterRecognitionRecord)
  func synchronize() -> SupporterRecognitionRecord
  func externalChanges() -> AsyncStream<SupporterRecognitionRecord>
}

/// Persists supporter recognition locally in `UserDefaults` and syncs across devices via
/// `NSUbiquitousKeyValueStore`. Never keyed by Bluesky DID.
@MainActor
final class LocalAndCloudSupportPersistence: SupportRecognitionPersistence {
  static let storageKey = "blue.catbird.support.recognition.v1"

  private let defaults: UserDefaults
  private let ubiquitousStore: NSUbiquitousKeyValueStore?
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()
  private static let logger = Logger(subsystem: "blue.catbird", category: "SupportRecognitionPersistence")

  init(
    defaults: UserDefaults = .standard,
    ubiquitousStore: NSUbiquitousKeyValueStore? = .default
  ) {
    self.defaults = defaults
    self.ubiquitousStore = ubiquitousStore
  }

  func load() -> SupporterRecognitionRecord {
    let local = decode(from: defaults.data(forKey: Self.storageKey))
    let cloud = decode(from: ubiquitousStore?.data(forKey: Self.storageKey))
    switch (local, cloud) {
    case let (localRecord?, cloudRecord?):
      let merged = localRecord.merged(with: cloudRecord)
      if merged != localRecord || merged != cloudRecord {
        write(merged)
      }
      return merged
    case let (localRecord?, nil):
      return localRecord
    case let (nil, cloudRecord?):
      write(cloudRecord)
      return cloudRecord
    case (nil, nil):
      return SupporterRecognitionRecord()
    }
  }

  func save(_ record: SupporterRecognitionRecord) {
    write(record)
  }

  func synchronize() -> SupporterRecognitionRecord {
    ubiquitousStore?.synchronize()
    return load()
  }

  func externalChanges() -> AsyncStream<SupporterRecognitionRecord> {
    guard ubiquitousStore != nil else {
      return AsyncStream { $0.finish() }
    }
    return AsyncStream { continuation in
      let task = Task { @MainActor [weak self] in
        for await _ in NotificationCenter.default.notifications(
          named: NSUbiquitousKeyValueStore.didChangeExternallyNotification
        ) {
          guard !Task.isCancelled, let self else { break }
          continuation.yield(self.load())
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func write(_ record: SupporterRecognitionRecord) {
    do {
      let data = try encoder.encode(record)
      defaults.set(data, forKey: Self.storageKey)
      ubiquitousStore?.set(data, forKey: Self.storageKey)
      ubiquitousStore?.synchronize()
    } catch {
      Self.logger.error(
        "Failed to encode supporter recognition: \(String(describing: error), privacy: .public)"
      )
    }
  }

  private func decode(from data: Data?) -> SupporterRecognitionRecord? {
    guard let data else { return nil }
    do {
      return try decoder.decode(SupporterRecognitionRecord.self, from: data)
    } catch {
      Self.logger.error(
        "Failed to decode supporter recognition: \(String(describing: error), privacy: .public)"
      )
      return nil
    }
  }
}

/// Deterministic in-memory persistence for unit tests and offline fixtures.
@MainActor
final class InMemorySupportPersistence: SupportRecognitionPersistence {
  private(set) var record: SupporterRecognitionRecord
  private(set) var saveCount = 0
  private(set) var synchronizeCount = 0
  private let externalStream = AsyncStream<SupporterRecognitionRecord>.makeStream()

  init(initialRecord: SupporterRecognitionRecord = SupporterRecognitionRecord()) {
    self.record = initialRecord
  }

  func load() -> SupporterRecognitionRecord {
    record
  }

  func save(_ record: SupporterRecognitionRecord) {
    saveCount += 1
    self.record = record
  }

  func synchronize() -> SupporterRecognitionRecord {
    synchronizeCount += 1
    return record
  }

  func externalChanges() -> AsyncStream<SupporterRecognitionRecord> {
    externalStream.stream
  }

  func simulateExternalChange(_ incoming: SupporterRecognitionRecord) {
    record = record.merged(with: incoming)
    externalStream.continuation.yield(record)
  }
}
