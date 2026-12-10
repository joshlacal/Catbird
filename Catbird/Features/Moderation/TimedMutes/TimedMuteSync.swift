import CryptoKit
import Foundation
import Petrel

// MARK: - Record Codec

/// Stores timed mutes in the account's private `app.bsky.actor.defs#bskyAppStatePref` NUX list,
/// the one preference slot a PDS keeps for app-defined data, so every Catbird device sees them.
///
/// A record's `data` names the muted subject. `completed == false` means the mute is live and
/// ends at `expiresAt`. `completed == true` is a removal marker: another device lifted or
/// replaced the mute, and the marker itself is dropped once its `expiresAt` passes.
enum TimedMuteRecordCodec {
  static let idPrefix = "catbird.timedMute."
  /// The lexicon caps NUX `data` at 300 graphemes and 3,000 bytes.
  static let maximumDataLength = 300
  /// The lexicon caps the NUX list at 100 records.
  static let maximumRecordCount = 100
  /// How long a removal marker stays, so a device that was offline still sees it.
  static let removalMarkerLifetime: TimeInterval = 30 * 86_400

  struct Record: Equatable, Sendable {
    let kind: TimedMute.Kind
    let subject: String
    /// The mute's end date, or for a removal marker the date the marker is dropped.
    let expiresAt: Date
    let isRemovalMarker: Bool
    /// For a removal marker, when the mute was removed.
    let removedAt: Date?
  }

  private struct Payload: Codable {
    let v: Int
    let k: TimedMute.Kind
    let s: String
    let r: Double?
  }

  static func recordID(kind: TimedMute.Kind, subject: String) -> String {
    let digest = SHA256.hash(data: Data("\(kind.rawValue)|\(subject)".utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return idPrefix + hex.prefix(32)
  }

  static func isTimedMuteRecordID(_ id: String) -> Bool {
    id.hasPrefix(idPrefix)
  }

  /// Whether `subject` is something Catbird would mute for `kind`.
  static func isValidSubject(_ subject: String, kind: TimedMute.Kind) -> Bool {
    switch kind {
    case .account:
      return DID.isValidDID(subject)
    case .thread:
      guard let uri = try? ATProtocolURI(uriString: subject) else { return false }
      return uri.uriString() == subject && subject.contains("/app.bsky.feed.post/")
    }
  }

  static func encodeLive(_ mute: TimedMute) -> AppBskyActorDefs.Nux? {
    guard let data = payload(kind: mute.kind, subject: mute.subject, removedAt: nil) else { return nil }
    return AppBskyActorDefs.Nux(
      id: mute.id,
      completed: false,
      data: data,
      expiresAt: ATProtocolDate(date: mute.expiresAt)
    )
  }

  static func encodeRemovalMarker(
    kind: TimedMute.Kind, subject: String, removedAt: Date
  ) -> AppBskyActorDefs.Nux? {
    guard let data = payload(kind: kind, subject: subject, removedAt: removedAt) else { return nil }
    return AppBskyActorDefs.Nux(
      id: recordID(kind: kind, subject: subject),
      completed: true,
      data: data,
      expiresAt: ATProtocolDate(date: removedAt.addingTimeInterval(removalMarkerLifetime))
    )
  }

  /// Reads a timed-mute record; `nil` for another app's NUX or a malformed record.
  static func decode(_ nux: AppBskyActorDefs.Nux) -> Record? {
    guard isTimedMuteRecordID(nux.id),
          let raw = nux.data,
          let payload = try? JSONDecoder().decode(Payload.self, from: Data(raw.utf8)),
          payload.v == 1,
          isValidSubject(payload.s, kind: payload.k),
          recordID(kind: payload.k, subject: payload.s) == nux.id,
          let expiresAt = nux.expiresAt?.date else { return nil }
    if nux.completed {
      guard let removed = payload.r, removed.isFinite else { return nil }
      return Record(
        kind: payload.k, subject: payload.s, expiresAt: expiresAt,
        isRemovalMarker: true, removedAt: Date(timeIntervalSince1970: removed)
      )
    }
    return Record(
      kind: payload.k, subject: payload.s, expiresAt: expiresAt,
      isRemovalMarker: false, removedAt: nil
    )
  }

  private static func payload(kind: TimedMute.Kind, subject: String, removedAt: Date?) -> String? {
    let payload = Payload(v: 1, k: kind, s: subject, r: removedAt.map { $0.timeIntervalSince1970.rounded() })
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(payload),
          let text = String(data: data, encoding: .utf8),
          text.count <= maximumDataLength else { return nil }
    return text
  }
}

// MARK: - Local State

/// What this device knows about one account's timed mutes.
struct TimedMuteState: Codable, Equatable, Sendable {
  var entries: [String: TimedMute] = [:]
  /// Mutes lifted or replaced on this device that other devices still have to hear about,
  /// keyed by record ID.
  var pendingRemovals: [String: PendingRemoval] = [:]

  struct PendingRemoval: Codable, Equatable, Sendable {
    let kind: TimedMute.Kind
    let subject: String
    let removedAt: Date
  }
}

// MARK: - Merge

/// Reconciles this device's timed mutes with the copy in the account's preferences.
///
/// The preferences copy wins for mutes this device already synced; this device's own
/// unsynced changes win over it, unless another device removed the mute after the change.
struct TimedMuteMergePlan: Equatable, Sendable {
  /// The full NUX list to write, or `nil` when the stored list needs no change.
  var outgoing: [AppBskyActorDefs.Nux]?
  /// Local mutes now matching the stored copy, by record ID with their end date.
  var confirmedEntries: [String: Date] = [:]
  /// Mutes found only in the stored copy.
  var adoptedEntries: [TimedMute] = []
  /// Synced local mutes another device removed.
  var droppedEntryIDs: Set<String> = []
  /// Removals the stored copy now records.
  var settledRemovals: [String: Date] = [:]

  static func make(
    local: TimedMuteState,
    remote: [AppBskyActorDefs.Nux],
    now: Date
  ) -> TimedMuteMergePlan {
    var plan = TimedMuteMergePlan()
    var foreign: [AppBskyActorDefs.Nux] = []
    var stored: [String: (nux: AppBskyActorDefs.Nux, record: TimedMuteRecordCodec.Record)] = [:]
    var changed = false

    for nux in remote {
      guard TimedMuteRecordCodec.isTimedMuteRecordID(nux.id) else {
        foreign.append(nux)
        continue
      }
      guard let record = TimedMuteRecordCodec.decode(nux) else {
        changed = true  // A malformed record of ours is dropped.
        continue
      }
      if record.isRemovalMarker, record.expiresAt <= now {
        changed = true  // An old removal marker is dropped.
        continue
      }
      stored[nux.id] = (nux, record)
    }

    var ours: [String: AppBskyActorDefs.Nux] = stored.mapValues { $0.nux }
    var newLiveIDs: [String] = []

    for (id, entry) in local.entries {
      let current = stored[id]
      switch current {
      case .some(let found) where !found.record.isRemovalMarker:
        if entry.isSynced {
          plan.confirmedEntries[id] = found.record.expiresAt
        } else if let nux = TimedMuteRecordCodec.encodeLive(entry) {
          if found.record.expiresAt != entry.expiresAt { changed = true }
          ours[id] = nux
          plan.confirmedEntries[id] = entry.expiresAt
        }
      case .some(let found):
        let removedAt = found.record.removedAt ?? .distantPast
        if entry.isSynced || entry.updatedAt <= removedAt {
          plan.droppedEntryIDs.insert(id)
        } else if let nux = TimedMuteRecordCodec.encodeLive(entry) {
          changed = true
          ours[id] = nux
          newLiveIDs.append(id)
          plan.confirmedEntries[id] = entry.expiresAt
        }
      case .none:
        // Missing from the stored copy: either never written, or removed by an app that does
        // not know these records. Writing it back keeps the mute from lasting forever.
        if let nux = TimedMuteRecordCodec.encodeLive(entry) {
          changed = true
          ours[id] = nux
          newLiveIDs.append(id)
          plan.confirmedEntries[id] = entry.expiresAt
        }
      }
    }

    for (id, removal) in local.pendingRemovals where local.entries[id] == nil {
      guard let found = stored[id] else {
        // Nothing stored to remove, so no marker is needed.
        plan.settledRemovals[id] = removal.removedAt
        continue
      }
      if found.record.isRemovalMarker,
         (found.record.removedAt ?? .distantPast) >= removal.removedAt {
        plan.settledRemovals[id] = removal.removedAt
        continue
      }
      if let marker = TimedMuteRecordCodec.encodeRemovalMarker(
        kind: removal.kind, subject: removal.subject, removedAt: removal.removedAt
      ) {
        changed = true
        ours[id] = marker
        plan.settledRemovals[id] = removal.removedAt
      } else {
        plan.settledRemovals[id] = removal.removedAt
      }
    }

    for (id, found) in stored where !found.record.isRemovalMarker {
      guard local.entries[id] == nil, local.pendingRemovals[id] == nil else { continue }
      plan.adoptedEntries.append(TimedMute(
        kind: found.record.kind,
        subject: found.record.subject,
        expiresAt: found.record.expiresAt,
        updatedAt: now,
        isSynced: true
      ))
    }

    // Keep within the lexicon's 100-record cap: drop the oldest removal markers first, then
    // leave the newest local mutes unsynced (they still end on this device).
    var overflow = foreign.count + ours.count - TimedMuteRecordCodec.maximumRecordCount
    if overflow > 0 {
      let markers = ours.compactMap { id, nux -> (String, Date)? in
        guard nux.completed else { return nil }
        return (id, nux.expiresAt?.date ?? .distantPast)
      }.sorted { $0.1 < $1.1 }
      for (id, _) in markers where overflow > 0 {
        ours.removeValue(forKey: id)
        overflow -= 1
        changed = true
      }
      let newestFirst = newLiveIDs.sorted {
        (local.entries[$0]?.updatedAt ?? .distantPast) > (local.entries[$1]?.updatedAt ?? .distantPast)
      }
      for id in newestFirst where overflow > 0 {
        ours.removeValue(forKey: id)
        plan.confirmedEntries.removeValue(forKey: id)
        overflow -= 1
      }
    }

    if changed {
      let ordered = ours.keys.sorted().compactMap { ours[$0] }
      plan.outgoing = foreign + ordered
    }
    plan.adoptedEntries.sort { $0.id < $1.id }
    return plan
  }
}
