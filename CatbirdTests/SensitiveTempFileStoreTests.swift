import Foundation
import Testing
@testable import Catbird

@Suite("SensitiveTempFileStore")
struct SensitiveTempFileStoreTests {
  private func makeIsolatedStore() throws -> (store: SensitiveTempFileStore, root: URL) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SensitiveTempFileStoreTests-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = SensitiveTempFileStore(baseDirectory: root)
    return (store, root)
  }

  @Test("ensureDirectory creates protected owner-only backup-excluded directory")
  func ensureDirectoryAppliesProtectionAndPermissions() throws {
    let (store, root) = try makeIsolatedStore()
    defer { try? FileManager.default.removeItem(at: root) }

    let dir = try store.ensureDirectory()
    #expect(dir.standardizedFileURL == store.directoryURL.standardizedFileURL)
    #expect(FileManager.default.fileExists(atPath: dir.path))

    let attributes = try FileManager.default.attributesOfItem(atPath: dir.path)
    let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
    #expect(permissions.intValue == 0o700)

    let values = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)

    #if os(iOS)
    let protection = attributes[.protectionKey] as? FileProtectionType
    #expect(protection == .complete)
    #endif
  }

  @Test("writeProtected creates unique protected file with 0o600 permissions and backup exclusion")
  func writeProtectedCreatesProtectedFiles() throws {
    let (store, root) = try makeIsolatedStore()
    defer { try? FileManager.default.removeItem(at: root) }

    let payload = Data("{\"text\":\"private message\"}\n".utf8)
    let firstURL = try store.writeProtected(
      payload,
      prefix: "bluesky-chat-export-2026-12-11",
      fileExtension: "jsonl"
    )
    let secondURL = try store.writeProtected(
      payload,
      prefix: "bluesky-chat-export-2026-12-11",
      fileExtension: "jsonl"
    )

    #expect(firstURL != secondURL)
    #expect(firstURL.deletingLastPathComponent().standardizedFileURL == store.directoryURL.standardizedFileURL)
    #expect(firstURL.lastPathComponent.hasPrefix("bluesky-chat-export-2026-12-11-"))
    #expect(firstURL.pathExtension == "jsonl")
    #expect(try Data(contentsOf: firstURL) == payload)

    let attributes = try FileManager.default.attributesOfItem(atPath: firstURL.path)
    let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
    #expect(permissions.intValue == 0o600)

    let values = try firstURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)

    #if os(iOS)
    let protection = attributes[.protectionKey] as? FileProtectionType
    #expect(protection == .complete)
    #endif
  }

  @Test("removeFile deletes existing files and treats missing files as no-ops")
  func removeFileDeletesAndIgnoresMissing() throws {
    let (store, root) = try makeIsolatedStore()
    defer { try? FileManager.default.removeItem(at: root) }

    let fileURL = try store.writeProtected(Data([1, 2, 3]), prefix: "voice", fileExtension: "pcm")
    #expect(FileManager.default.fileExists(atPath: fileURL.path))

    store.removeFile(at: fileURL)
    #expect(!FileManager.default.fileExists(atPath: fileURL.path))

    // Removing again or removing nil must not crash or throw.
    store.removeFile(at: fileURL)
    store.removeFile(at: nil)
  }

  @Test("purgeAll removes ephemeral directory and legacy voice trash and chat exports while keeping unrelated files")
  func purgeAllRemovesEphemeralAndLegacyFilesOnly() throws {
    let (store, root) = try makeIsolatedStore()
    defer { try? FileManager.default.removeItem(at: root) }

    let activeVoice = try store.writeProtected(Data([0xAA]), prefix: "catbird-mls-voice", fileExtension: "wav")
    let activeExport = try store.writeProtected(Data([0xBB]), prefix: "bluesky-chat-export-2026-12-11", fileExtension: "jsonl")

    let legacyTrashDir = root.appendingPathComponent(
      SensitiveTempFileStore.legacyVoiceTrashDirectoryName,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: legacyTrashDir, withIntermediateDirectories: true)
    let legacyTrashFile = legacyTrashDir.appendingPathComponent("old-voice.wav")
    try Data([0xCC]).write(to: legacyTrashFile)

    let legacyExport1 = root.appendingPathComponent("bluesky-chat-export-2026-01-01.jsonl")
    let legacyExport2 = root.appendingPathComponent("bluesky-chat-export-2026-02-02-abc.jsonl")
    try Data([0xDD]).write(to: legacyExport1)
    try Data([0xEE]).write(to: legacyExport2)

    let unrelatedFile = root.appendingPathComponent("unrelated-temp-file.txt")
    try Data("keep".utf8).write(to: unrelatedFile)

    store.purgeAll()

    #expect(!FileManager.default.fileExists(atPath: activeVoice.path))
    #expect(!FileManager.default.fileExists(atPath: activeExport.path))
    #expect(!FileManager.default.fileExists(atPath: store.directoryURL.path))
    #expect(!FileManager.default.fileExists(atPath: legacyTrashDir.path))
    #expect(!FileManager.default.fileExists(atPath: legacyExport1.path))
    #expect(!FileManager.default.fileExists(atPath: legacyExport2.path))
    #expect(FileManager.default.fileExists(atPath: unrelatedFile.path))
  }

  @Test("Lifecycle hooks invoke SensitiveTempFileStore purge on logout, account removal, deletion, and app startup")
  func lifecycleHooksInvokeSensitiveTempFileStorePurge() throws {
    let manager = try sourceFile("Catbird/Core/State/AppStateManager.swift")
    for signature in [
      "func logout(isManual: Bool = true) async",
      "func removeAccount(_ userDID: String) async throws",
    ] {
      let body = try #require(functionBody(signature, in: manager), "Missing \(signature)")
      #expect(body.contains("SensitiveTempFileStore.purgeAll()"), "\(signature) must purge SensitiveTempFileStore")
    }

    let deletion = try sourceFile("Catbird/Features/Settings/Models/AccountDeletionFlow.swift")
    let purge = try #require(
      functionBody("private static func purgeFilesystemData(forDID did: String) async", in: deletion)
    )
    #expect(purge.contains("SensitiveTempFileStore.purgeAll()"))

    let app = try sourceFile("Catbird/App/CatbirdApp.swift")
    let appInit = try #require(functionBody("init() {", in: app))
    #expect(appInit.contains("SensitiveTempFileStore.purgeAllInBackground()"))
  }

  private func sourceFile(_ relativePath: String) throws -> String {
    let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
  }

  private func functionBody(_ signature: String, in source: String) -> String? {
    guard let signatureRange = source.range(of: signature),
          let bodyStart = source[signatureRange.lowerBound...].firstIndex(of: "{")
    else { return nil }
    var depth = 0
    var index = bodyStart
    while index < source.endIndex {
      switch source[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(source[bodyStart...index]) }
      default: break
      }
      index = source.index(after: index)
    }
    return nil
  }
}
