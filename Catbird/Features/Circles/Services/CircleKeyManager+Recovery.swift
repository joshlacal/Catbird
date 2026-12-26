import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird

/// Getting a key version this device should hold but does not, from the
/// owner's own server. The key listing may lag behind that server, so it is
/// not used here. Call these only through `serialized`.
extension CircleKeyManager {
  /// Whether the server holds the record this device wrote as `version`; if so
  /// its key is kept here and then the version is recorded, in that order: a
  /// recorded version whose key is missing would leave the previous key as the
  /// newest one held. False when the write never arrived.
  func recordIfWritten(circle: CircleSummary, version: UInt64) async throws -> Bool {
    guard let stored = try await transport.getKeyRecord(space: circle.uri, rkey: Self.rkey(for: version)) else {
      return false
    }
    let circleID = circle.circleId.description
    let space = circle.uri.uriString()
    var hasKey = try await store.key(spaceURI: space, keyVersion: version) != nil
    if !hasKey {
      hasKey = try await adoptKey(circle: circle, version: version, from: stored)
      if hasKey {
        // Whom that wrap left out was not kept, so the version is wrapped
        // again at the next chance.
        try await store.setLastRewrapAt(spaceURI: space, date: .distantPast)
      }
    }
    do {
      try await crypto.recordCircleKeyVersion(circleID: circleID, recordJSON: stored.recordJSON)
    } catch CircleCryptoError.malformed {
      // Another device's record sits at this version.
      logger.error("Circles: the key record at an unrecorded version is not this device's")
      throw CircleError.keyVersionConflict
    }
    if !hasKey {
      // Nobody can post under a key the owner cannot open: replace it.
      logger.error("Circles: this device's own key record cannot be opened; the version is replaced")
      try await crypto.replaceCircleKey(circleID: circleID, serverHighestKeyVersion: version)
    }
    return true
  }

  /// Makes sure this device holds the key of `version`, reading the owner's own
  /// record when it does not. Throws `encryptionUnavailable` when it cannot.
  func requireKey(circle: CircleSummary, version: UInt64) async throws {
    guard version > 0, try await store.key(spaceURI: circle.uri.uriString(), keyVersion: version) == nil else {
      return
    }
    guard let stored = try await transport.getKeyRecord(space: circle.uri, rkey: Self.rkey(for: version)),
      try await adoptKey(circle: circle, version: version, from: stored)
    else { throw CircleError.encryptionUnavailable }
  }

  /// Opens this account's own wrap in `stored` and keeps the key. False when
  /// the record cannot be opened, or is not the one for `version`; a failure
  /// that may pass is thrown.
  private func adoptKey(
    circle: CircleSummary, version: UInt64, from stored: CircleStoredKeyRecord
  ) async throws -> Bool {
    let space = circle.uri.uriString()
    let opened: OpenedCircleKey?
    do {
      opened = try await crypto.openCircleKey(
        recordJSON: stored.recordJSON, spaceURI: space, ownerDID: ownerDID.didString())
    } catch {
      guard CircleOpenFailure(error) == .rejected else { throw error }
      opened = nil
    }
    // The version and Circle are the authenticated ones, as in `syncRemote`.
    guard let opened, opened.keyVersion == version, opened.circleID == circle.circleId.description,
      let record = try? JSONDecoder().decode(BlueCatbirdCircleKey.self, from: Data(stored.recordJSON.utf8))
    else { return false }
    let head = Self.senderEpochHead(fromRecordJSON: stored.recordJSON)
    try await store.update(spaceURI: space) { batch in
      batch.store(
        keyVersion: version, circleKey: opened.circleKey, createdAt: record.createdAt.date, reason: record.reason)
      if let cid = stored.cid { batch.setRecordCID(keyVersion: version, cid: cid) }
      if let head { batch.setSenderEpochHead(keyVersion: version, head: head) }
    }
    return true
  }
}
