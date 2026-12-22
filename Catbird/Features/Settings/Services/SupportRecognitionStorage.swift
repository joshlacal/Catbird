import Foundation

/// Persisted supporter recognition history stored locally on this device (not tied to a Bluesky DID).
struct SupporterRecognitionRecord: Codable, Equatable, Sendable {
  var tipCount: Int
  var supporterSince: Date?
  var latestContributionDate: Date?
  var recordedTipTransactionIDs: Set<UInt64>

  init(
    tipCount: Int = 0,
    supporterSince: Date? = nil,
    latestContributionDate: Date? = nil,
    recordedTipTransactionIDs: Set<UInt64> = []
  ) {
    self.tipCount = max(0, tipCount)
    self.supporterSince = supporterSince
    self.latestContributionDate = latestContributionDate
    self.recordedTipTransactionIDs = recordedTipTransactionIDs
  }

  func merged(with other: SupporterRecognitionRecord) -> SupporterRecognitionRecord {
    let mergedIDs = recordedTipTransactionIDs.union(other.recordedTipTransactionIDs)
    let mergedTipCount = mergedIDs.count
    let mergedSince: Date?
    switch (supporterSince, other.supporterSince) {
    case (let lhs?, let rhs?): mergedSince = min(lhs, rhs)
    case (let lhs?, nil): mergedSince = lhs
    case (nil, let rhs?): mergedSince = rhs
    case (nil, nil): mergedSince = nil
    }
    let mergedLatest: Date?
    switch (latestContributionDate, other.latestContributionDate) {
    case (let lhs?, let rhs?): mergedLatest = max(lhs, rhs)
    case (let lhs?, nil): mergedLatest = lhs
    case (nil, let rhs?): mergedLatest = rhs
    case (nil, nil): mergedLatest = nil
    }
    return SupporterRecognitionRecord(
      tipCount: mergedTipCount,
      supporterSince: mergedSince,
      latestContributionDate: mergedLatest,
      recordedTipTransactionIDs: mergedIDs
    )
  }
}

/// Persists supporter recognition locally on this device.
@MainActor
protocol SupportRecognitionStorage {
  func load() -> SupporterRecognitionRecord
  func save(_ record: SupporterRecognitionRecord)
}

@MainActor
final class DefaultSupportRecognitionStorage: SupportRecognitionStorage {
  static let storageKey = "blue.catbird.support.recognition.v1"

  private let userDefaults: UserDefaults
  private let key: String
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  init(
    userDefaults: UserDefaults = .standard,
    key: String = DefaultSupportRecognitionStorage.storageKey
  ) {
    self.userDefaults = userDefaults
    self.key = key
  }

  func load() -> SupporterRecognitionRecord {
    guard let data = userDefaults.data(forKey: key),
      let decoded = try? decoder.decode(SupporterRecognitionRecord.self, from: data)
    else {
      return SupporterRecognitionRecord()
    }
    return decoded
  }

  func save(_ record: SupporterRecognitionRecord) {
    guard let data = try? encoder.encode(record) else { return }
    userDefaults.set(data, forKey: key)
  }
}

@MainActor
final class InMemorySupportRecognitionStorage: SupportRecognitionStorage {
  private(set) var record: SupporterRecognitionRecord

  init(record: SupporterRecognitionRecord = SupporterRecognitionRecord()) {
    self.record = record
  }

  func load() -> SupporterRecognitionRecord { record }

  func save(_ record: SupporterRecognitionRecord) {
    self.record = record
  }
}
