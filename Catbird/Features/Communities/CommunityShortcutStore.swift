import Foundation
import PetrelCatbird

/// A catalog number is meaningful only for the service and generation that issued it.
/// This account-bound destination is local and never part of a public link.
public struct CommunityIdentity: Hashable, Codable, Identifiable, Sendable {
  public let viewerDID: String
  public let serviceDID: String
  public let catalogVersion: String
  public let communityID: Int
  public var id: Self { self }

  public init(viewerDID: String, catalogVersion: String, communityID: Int) {
    self.viewerDID = viewerDID
    self.serviceDID = CatbirdGatewayConfiguration.current.intelServiceDID
    self.catalogVersion = catalogVersion
    self.communityID = communityID
  }

  var isValid: Bool {
    !viewerDID.isEmpty && !catalogVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && communityID >= 0 && serviceDID == CatbirdGatewayConfiguration.current.intelServiceDID
  }
}

/// Deliberately excludes sample posts, people, recommendations and follow signals.
struct CommunityDirectoryRow: Identifiable, Hashable, Codable, Sendable {
  let id: CommunityIdentity
  let title: String
  let description: String
  let macroCategory: String
  let sceneTitle: String
  let symbolName: String

  init(_ summary: BlueCatbirdIntelDefs.CommunitySummary, viewerDID: String, catalogVersion: String) {
    id = CommunityIdentity(
      viewerDID: viewerDID, catalogVersion: catalogVersion, communityID: summary.communityId)
    title = summary.title
    description = summary.description
    macroCategory = summary.macroCategory
    sceneTitle = summary.sceneTitle
    symbolName = summary.symbolName
  }
}

struct CommunityShortcut: Identifiable, Hashable, Codable, Sendable {
  let row: CommunityDirectoryRow
  let savedAt: Date
  let lastVerifiedAt: Date

  var id: CommunityIdentity { row.id }
  var title: String { row.title }
  var description: String { row.description }
  var macroCategory: String { row.macroCategory }
  var sceneTitle: String { row.sceneTitle }
  var symbolName: String { row.symbolName }
}

/// Read the latest list on every mutation so a detail page never replaces saves
/// made elsewhere. A damaged or newer data format must not be overwritten.
struct CommunityShortcutStore {
  private let defaults: UserDefaults
  private static let lock = NSLock()

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  private static func key(_ viewerDID: String) -> String {
    "catbird.communities.shortcuts.v1.\(viewerDID)"
  }

  static func erase(viewerDID: String, in defaults: UserDefaults = .standard) {
    guard !viewerDID.isEmpty else { return }
    lock.withLock { defaults.removeObject(forKey: key(viewerDID)) }
  }

  func list(viewerDID: String) throws -> [CommunityShortcut] {
    try Self.lock.withLock {
      try read(viewerDID).filter { $0.id.isValid }
    }
  }

  /// A background recheck may refresh a saved title, but cannot recreate a removed shortcut.
  func save(_ row: CommunityDirectoryRow, verifiedAt: Date, onlyIfSaved: Bool = false) throws {
    try update(row.id) { shortcuts in
      if let index = shortcuts.firstIndex(where: { $0.id == row.id }) {
        shortcuts[index] = CommunityShortcut(
          row: row, savedAt: shortcuts[index].savedAt, lastVerifiedAt: verifiedAt)
      } else if !onlyIfSaved {
        shortcuts.insert(CommunityShortcut(row: row, savedAt: Date(), lastVerifiedAt: verifiedAt), at: 0)
      }
    }
  }

  func remove(_ id: CommunityIdentity) throws {
    try update(id) { $0.removeAll { $0.id == id } }
  }

  private func read(_ viewerDID: String) throws -> [CommunityShortcut] {
    let key = Self.key(viewerDID)
    guard !viewerDID.isEmpty, let object = defaults.object(forKey: key) else { return [] }
    guard let data = object as? Data else { throw CocoaError(.coderReadCorrupt) }
    let shortcuts = try PropertyListDecoder().decode([CommunityShortcut].self, from: data)
    guard shortcuts.allSatisfy({ $0.id.viewerDID == viewerDID }) else {
      throw CocoaError(.coderReadCorrupt)
    }
    return shortcuts
  }

  private func update(_ id: CommunityIdentity, change: (inout [CommunityShortcut]) -> Void) throws {
    guard id.isValid else { throw CocoaError(.coderInvalidValue) }
    try Self.lock.withLock {
      var shortcuts = try read(id.viewerDID)
      change(&shortcuts)
      let key = Self.key(id.viewerDID)
      if shortcuts.isEmpty {
        defaults.removeObject(forKey: key)
      } else {
        defaults.set(try PropertyListEncoder().encode(shortcuts), forKey: key)
      }
    }
  }
}
