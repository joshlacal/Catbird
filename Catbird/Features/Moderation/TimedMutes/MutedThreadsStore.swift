import Foundation
import Observation

// MARK: - Muted Threads Store

/// Per-account local store for indefinite ("Until I Unmute") thread mutes recorded by Catbird.
///
/// Timed thread mutes live in `TimedMuteManager` (synced via Bluesky preferences). Indefinite
/// thread mutes stay in local per-account storage so they never consume the 100-record Bluesky
/// `bskyAppStatePref` NUX list cap.
@MainActor
@Observable
final class MutedThreadsStore {
  struct Entry: Codable, Hashable, Sendable, Identifiable {
    let rootURI: String
    let mutedAt: Date

    var id: String { rootURI }
  }

  let accountDID: String

  /// Indefinitely muted thread root URIs for `accountDID`, keyed by root URI string.
  private(set) var entries: [String: Entry] = [:]

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let storageKey: String

  init(accountDID: String, defaults: UserDefaults = .standard) {
    self.accountDID = accountDID
    self.defaults = defaults
    self.storageKey = "blue.catbird.mutedThreads.v1.\(accountDID)"
    self.entries = Self.loadEntries(from: defaults, key: storageKey)
  }

  /// Whether `rootURI` is currently recorded as an indefinite local thread mute.
  func contains(_ rootURI: String) -> Bool {
    entries[rootURI] != nil
  }

  /// All indefinitely muted threads for this account, newest first.
  var allEntries: [Entry] {
    entries.values.sorted { lhs, rhs in
      if lhs.mutedAt != rhs.mutedAt {
        return lhs.mutedAt > rhs.mutedAt
      }
      return lhs.rootURI < rhs.rootURI
    }
  }

  /// Records that `rootURI` was muted indefinitely ("Until I Unmute").
  func record(_ rootURI: String, mutedAt: Date = Date()) {
    guard TimedMuteRecordCodec.isValidSubject(rootURI, kind: .thread) else { return }
    entries[rootURI] = Entry(rootURI: rootURI, mutedAt: mutedAt)
    persist()
  }

  /// Removes `rootURI` from the local indefinite thread mute store.
  func remove(_ rootURI: String) {
    guard entries.removeValue(forKey: rootURI) != nil else { return }
    persist()
  }

  private func persist() {
    if entries.isEmpty {
      defaults.removeObject(forKey: storageKey)
      return
    }
    guard let data = try? JSONEncoder().encode(entries) else { return }
    defaults.set(data, forKey: storageKey)
  }

  private static func loadEntries(from defaults: UserDefaults, key: String) -> [String: Entry] {
    guard let data = defaults.data(forKey: key),
          let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
      return [:]
    }
    return decoded.filter { TimedMuteRecordCodec.isValidSubject($0.key, kind: .thread) && $0.value.rootURI == $0.key }
  }
}
