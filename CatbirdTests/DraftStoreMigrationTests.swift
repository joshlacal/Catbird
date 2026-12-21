import CoreData
import Foundation
import SwiftData
import Testing
@testable import Catbird

/// Writes a store with the previously shipped `DraftPost` entity, deliberately without
/// syncMetadata, so the test opens a real on-disk store that lacks the additive field.
///
/// The entity is described to Core Data directly. A second `@Model` class named `DraftPost`
/// would give one process two classes for the same entity name, next to the one the app uses.
private enum PreviousDraftStore {
  static func write(url: URL, id: UUID, payload: Data) throws {
    let entity = NSEntityDescription()
    entity.name = "DraftPost"
    entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
    let draftData = attribute("draftData", .binaryData)
    draftData.allowsExternalBinaryDataStorage = true
    entity.properties = [
      attribute("id", .uuid),
      attribute("accountDID", .string),
      attribute("createdDate", .date),
      attribute("modifiedDate", .date),
      draftData,
      attribute("previewText", .string),
      attribute("hasMedia", .boolean),
      attribute("isReply", .boolean),
      attribute("isQuote", .boolean),
      attribute("isThread", .boolean),
      attribute("remoteId", .string, isOptional: true),
      attribute("lastSyncedAt", .date, isOptional: true),
      attribute("remoteMediaDeviceName", .string, isOptional: true)
    ]
    let model = NSManagedObjectModel()
    model.entities = [entity]

    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    let store = try coordinator.addPersistentStore(type: .sqlite, at: url)
    let context = NSManagedObjectContext(.mainQueue)
    context.persistentStoreCoordinator = coordinator
    let row = NSManagedObject(entity: entity, insertInto: context)
    row.setValue(id, forKey: "id")
    row.setValue("did:plc:migration-owner", forKey: "accountDID")
    row.setValue(Date(timeIntervalSince1970: 123), forKey: "createdDate")
    row.setValue(Date(timeIntervalSince1970: 456), forKey: "modifiedDate")
    row.setValue(payload, forKey: "draftData")
    row.setValue("Preserve the legacy draft", forKey: "previewText")
    for flag in ["hasMedia", "isReply", "isQuote", "isThread"] {
      row.setValue(false, forKey: flag)
    }
    try context.save()
    try coordinator.remove(store)
  }

  private static func attribute(
    _ name: String, _ type: NSAttributeDescription.AttributeType, isOptional: Bool = false
  ) -> NSAttributeDescription {
    let attribute = NSAttributeDescription()
    attribute.name = name
    attribute.type = type
    attribute.isOptional = isOptional
    return attribute
  }
}

@Suite("Saved draft additive store migration", .serialized)
@MainActor
struct DraftStoreMigrationTests {
  @Test("Opening the previous store preserves draft bytes, identity and timestamps")
  func migratePreviousStore() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("Drafts.store")
    let id = UUID()
    let payload = Data(#"{"postText":"Preserve the legacy draft","mediaItems":[],"selectedLanguages":[],"selectedLabels":[],"outlineTags":[],"threadEntries":[],"isThreadMode":false,"currentThreadIndex":0}"#.utf8)
    try PreviousDraftStore.write(url: url, id: id, payload: payload)
    let schema = Schema([DraftPost.self])
    let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
    let container = try ModelContainer(for: schema, configurations: [configuration])
    let rows = try container.mainContext.fetch(FetchDescriptor<DraftPost>())
    let row = try #require(rows.first)
    #expect(rows.count == 1)
    #expect(row.id == id)
    #expect(row.draftData == payload)
    #expect(row.modifiedDate == Date(timeIntervalSince1970: 456))
    #expect(row.syncMetadata == nil)
    #expect(try row.decodeDraft().postText == "Preserve the legacy draft")
  }
}
