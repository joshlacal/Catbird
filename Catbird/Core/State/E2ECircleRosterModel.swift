#if DEBUG
  import CatbirdMLSCore
  import Foundation

  /// The member-list rules of `CircleOwnerCrypto` for one Circle, in memory: for
  /// the e2e fixture and unit tests, which run without the native library.
  struct CircleRosterModel: Sendable {
    struct Entry: Sendable {
      var approved: Bool
      var historyFrom: UInt64
      var seq: UInt64
      var settled: Bool
      var decidedAt: String
    }

    static let decidedAt = "2026-12-12T09:00:00.000Z"

    let circleID: String
    var entries: [String: Entry] = [:]
    var confirmation: CircleConfirmationReason? = .noList
    var newMembersSeeHistory = true
    var currentKeyVersion: UInt64 = 0
    var requiredKeyVersion: UInt64 = 0
    /// Wrapped as a new version, not recorded yet.
    var createdKeyVersion: UInt64?
    /// Whether the wait for another device to record its version is over.
    var asksToReplaceUnrecordedKey = false
    private var lastSeq: UInt64 = 0

    init(circleID: String) { self.circleID = circleID }

    /// A confirmed list whose decisions all reached the server.
    init(circleID: String, members: [String], currentKeyVersion: UInt64) {
      self.init(circleID: circleID)
      confirmation = nil
      self.currentKeyVersion = currentKeyVersion
      requiredKeyVersion = currentKeyVersion
      for did in members { decide(did, approved: true, historyFrom: 1, settled: true) }
    }

    var needsNewKeyVersion: Bool { requiredKeyVersion > currentKeyVersion }

    var members: [CircleRosterMember] {
      entries.sorted { $0.key < $1.key }.map { did, entry in
        CircleRosterMember(
          did: did, approved: entry.approved, historyFrom: entry.historyFrom, seq: entry.seq,
          settled: entry.settled, decidedAt: entry.decidedAt)
      }
    }

    mutating func decide(_ did: String, approved: Bool, historyFrom: UInt64, settled: Bool) {
      lastSeq += 1
      entries[did] = Entry(
        approved: approved, historyFrom: historyFrom, seq: lastSeq, settled: settled, decidedAt: Self.decidedAt)
    }

    func roster(serverMembers: [String], serverHighest: UInt64) -> CircleRoster {
      let listed = Set(serverMembers)
      let approved = Set(entries.filter(\.value.approved).map(\.key))
      let unrecorded = confirmation == nil && serverHighest > currentKeyVersion ? serverHighest : nil
      return CircleRoster(
        circleId: circleID, needsConfirmation: confirmation, members: members,
        newMembersSeeHistory: newMembersSeeHistory, currentKeyVersion: currentKeyVersion,
        needsNewKeyVersion: needsNewKeyVersion, uncommittedKeyVersion: createdKeyVersion,
        unrecordedKeyVersion: unrecorded, askOwnerToReplaceKey: unrecorded != nil && asksToReplaceUnrecordedKey,
        confirmedAt: confirmation == nil ? Self.decidedAt : nil,
        unapproved: listed.subtracting(approved).sorted().map {
          CircleUnapprovedAccount(did: $0, previouslyRemoved: entries[$0] != nil, removedAt: entries[$0]?.decidedAt)
        },
        missing: approved.subtracting(listed).filter { entries[$0]?.settled == true }.sorted())
    }

    struct WrapPlan {
      let version: UInt64
      let creates: Bool
      let recipients: [String]
    }

    /// The version to wrap and its recipients.
    mutating func wrap(
      version: UInt64?, serverMembers: [String], serverHighest: UInt64
    ) throws -> WrapPlan {
      try requireConfirmed()
      if serverHighest > currentKeyVersion {
        throw CircleCryptoError.unrecordedKeyVersion(version: serverHighest, askOwner: asksToReplaceUnrecordedKey)
      }
      let target = version ?? currentKeyVersion + 1
      if let version, version == 0 || version > currentKeyVersion {
        throw CircleCryptoError.malformed("no such key version")
      }
      if version == nil { createdKeyVersion = target }
      let listed = Set(serverMembers)
      let recipients = entries.filter { did, entry in
        guard entry.approved, entry.historyFrom <= target else { return false }
        return listed.contains(did) || (!entry.settled && target >= currentKeyVersion)
      }
      return WrapPlan(version: target, creates: version == nil, recipients: recipients.keys.sorted())
    }

    mutating func confirm(_ request: CircleRosterConfirmRequest) {
      let version = max(currentKeyVersion, requiredKeyVersion, request.serverHighestKeyVersion) + 1
      let turnedAway = Set(entries.keys).union(request.rejectedDids).subtracting(request.approvedDids)
      currentKeyVersion = version - 1
      requiredKeyVersion = version
      newMembersSeeHistory = request.newMembersSeeHistory
      confirmation = nil
      for did in turnedAway.sorted() {
        decide(did, approved: false, historyFrom: version, settled: !request.serverMemberDids.contains(did))
      }
      for did in request.approvedDids {
        decide(did, approved: true, historyFrom: version, settled: request.serverMemberDids.contains(did))
      }
    }

    mutating func approve(_ did: String, includeMissedPosts: Bool) throws -> CircleApproval {
      try requireConfirmed()
      let prior = entries[did]
      if prior?.approved != true {
        let from: UInt64
        if prior != nil, !includeMissedPosts {
          from = oweNewVersion()
        } else if newMembersSeeHistory {
          from = 1
        } else {
          from = prior?.historyFrom ?? oweNewVersion()
        }
        decide(did, approved: true, historyFrom: from, settled: false)
      }
      return CircleApproval(
        historyFrom: entries[did]?.historyFrom ?? 1, needsNewKeyVersion: needsNewKeyVersion,
        keyVersion: max(currentKeyVersion, requiredKeyVersion), seq: entries[did]?.seq ?? 0,
        previouslyRemoved: prior.map { !$0.approved } ?? false)
    }

    mutating func remove(_ did: String) throws {
      try requireConfirmed()
      if let prior = entries[did], !prior.approved, !prior.settled { return }
      let historyFrom = entries[did]?.historyFrom ?? currentKeyVersion + 1
      if entries[did]?.approved == true { _ = oweNewVersion() }
      decide(did, approved: false, historyFrom: historyFrom, settled: false)
    }

    mutating func settle(_ did: String, seq: UInt64) {
      if entries[did]?.seq == seq { entries[did]?.settled = true }
    }

    mutating func replaceKey(serverHighest: UInt64) throws {
      try requireConfirmed()
      if serverHighest > currentKeyVersion {
        guard asksToReplaceUnrecordedKey else {
          throw CircleCryptoError.unrecordedKeyVersion(version: serverHighest, askOwner: false)
        }
        currentKeyVersion = serverHighest
        asksToReplaceUnrecordedKey = false
      }
      _ = oweNewVersion()
    }

    mutating func record(recordJSON: String) throws {
      let object = try JSONSerialization.jsonObject(with: Data(recordJSON.utf8)) as? [String: Any]
      guard let version = (object?["keyVersion"] as? Int).map(UInt64.init), version > 0 else {
        throw CircleCryptoError.malformed("no key version")
      }
      if version <= currentKeyVersion { return }
      guard version == createdKeyVersion else { throw CircleCryptoError.malformed("not created by this device") }
      currentKeyVersion = version
      createdKeyVersion = nil
    }

    private func requireConfirmed() throws {
      if let confirmation { throw CircleCryptoError.needsConfirmation(confirmation) }
    }

    @discardableResult
    private mutating func oweNewVersion() -> UInt64 {
      requiredKeyVersion = max(requiredKeyVersion, currentKeyVersion + 1)
      return requiredKeyVersion
    }
  }
#endif
