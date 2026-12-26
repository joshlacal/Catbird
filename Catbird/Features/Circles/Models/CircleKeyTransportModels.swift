import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird

/// One of the owner's key records, read back from their own server.
struct CircleStoredKeyRecord: Equatable, Sendable {
  let recordJSON: String
  let cid: String?
}

/// A `blue.catbird.circle.getKeys` response: typed entries for Swift's own use,
/// and each entry's `record` as the exact JSON the AppView served, which is
/// what `CircleCrypto.openCircleKey` receives (never a Petrel re-encoding).
struct CircleKeysResponse: Sendable {
  struct Entry: Sendable {
    let typed: BlueCatbirdCircleGetKeys.KeyEntry
    let recordJSON: String

    var keyVersion: Int { typed.keyVersion }
    var cid: CIDString { typed.cid }
    var record: BlueCatbirdCircleKey { typed.record }
  }

  let entries: [Entry]
  let latestKeyVersion: Int
  /// Rows the AppView left out of this page (malformed or over its size cap):
  /// the page is incomplete and the missing versions are retried later.
  let skipped: Int

  init(entries: [Entry], latestKeyVersion: Int, skipped: Int = 0) {
    self.entries = entries
    self.latestKeyVersion = latestKeyVersion
    self.skipped = skipped
  }

  /// Decodes a getKeys response body. Throws `invalidResponse` when the body
  /// does not decode or its raw `keys[i].record` slices do not line up with
  /// the typed entries.
  init(responseBody data: Data) throws {
    guard
      let output = try? JSONDecoder().decode(BlueCatbirdCircleGetKeys.Output.self, from: data),
      let keys = RawJSON.member("keys", in: data),
      let rawEntries = RawJSON.elements(in: keys),
      rawEntries.count == output.keys.count
    else { throw CircleError.invalidResponse }
    var entries: [Entry] = []
    for (typed, raw) in zip(output.keys, rawEntries) {
      guard let record = RawJSON.memberString("record", in: raw) else { throw CircleError.invalidResponse }
      entries.append(Entry(typed: typed, recordJSON: record))
    }
    self.init(entries: entries, latestKeyVersion: output.latestKeyVersion, skipped: output.skipped ?? 0)
  }
}
