import CryptoKit
import Foundation

/// Local presentation only. Do not route these choices through the synced post
/// hiding preference or through a feed generator's interaction endpoint.
struct CommunityExampleHideStore {
  static let limit = 256
  static let changed = Notification.Name("CommunityExampleHideStore.changed")
  private static let lock = NSLock()

  struct Snapshot: Equatable {
    static let empty = Snapshot(scope: "", items: [])
    fileprivate let scope: String
    fileprivate let items: [Data]?

    var isUnreadable: Bool { items == nil }
    var isEmpty: Bool { !isUnreadable && count == 0 }
    var count: Int { items?.count ?? 0 }

    /// Hold back examples on damaged preferences until an explicit reset.
    func contains(_ uri: String) -> Bool {
      items?.contains(token(uri)) ?? true
    }

    func revealsAnything(from previous: Self) -> Bool {
      guard let items else { return false }
      guard let older = previous.items else { return true }
      return !Set(older).isSubset(of: items)
    }

    fileprivate func token(_ uri: String) -> Data {
      CommunityExampleHideStore.digest(scope + "\u{0}" + uri)
    }
  }

  private let defaults: UserDefaults
  private let key: String
  private let validScope: Bool

  init(viewerDID: String, serviceDID: String, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    key = Self.prefix(viewerDID) + Self.digest(serviceDID).base64EncodedString()
    validScope = !viewerDID.isEmpty && !serviceDID.isEmpty
  }

  private static func digest(_ text: String) -> Data {
    Data(SHA256.hash(data: Data(text.utf8)))
  }

  private static func prefix(_ viewerDID: String) -> String {
    "catbird.communities.exampleHides.v1.\(digest(viewerDID).base64EncodedString())."
  }

  func read() -> Snapshot {
    Self.lock.withLock { snapshot() }
  }

  private func snapshot() -> Snapshot {
    guard validScope else { return Snapshot(scope: key, items: nil) }
    guard let raw = defaults.object(forKey: key) else { return Snapshot(scope: key, items: []) }
    guard let items = raw as? [Data], items.count <= Self.limit,
      items.allSatisfy({ $0.count == SHA256.Digest.byteCount }), Set(items).count == items.count
    else { return Snapshot(scope: key, items: nil) }
    return Snapshot(scope: key, items: items)
  }

  /// Merge with other windows. A delayed Undo or reset cannot clear later
  /// choices that weren't included in the confirmation.
  enum Change {
    case hide(String)
    case undo(String, Snapshot)
    case clear(Snapshot)
  }

  @discardableResult
  func apply(_ change: Change) -> Bool {
    guard validScope else { return false }
    let changed = Self.lock.withLock {
      let current = snapshot()
      var items = current.items ?? []
      switch change {
      case .hide(let uri):
        guard !uri.isEmpty, !current.contains(uri) else { return false }
        items.append(current.token(uri))
        if items.count > Self.limit { items.removeFirst() }
      case .undo(let uri, let expected):
        guard current == expected, items.last == current.token(uri) else { return false }
        items.removeLast()
      case .clear(let expected):
        guard current == expected, !current.isEmpty else { return false }
        items.removeAll()
      }
      if items.isEmpty {
        defaults.removeObject(forKey: key)
      } else {
        defaults.set(items, forKey: key)
      }
      return true
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
    return changed
  }

  /// A full account wipe must also cover services no longer configured.
  static func erase(viewerDID: String, in defaults: UserDefaults = .standard) {
    guard !viewerDID.isEmpty else { return }
    let prefix = prefix(viewerDID)
    let changed = lock.withLock {
      let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
      for key in keys { defaults.removeObject(forKey: key) }
      return !keys.isEmpty
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
  }
}
