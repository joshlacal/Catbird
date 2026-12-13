import Foundation
import Testing
@testable import Catbird

@Suite("SensitiveTempFileStore protection and cleanup")
struct SensitiveTempFileStoreTests {
  private func makeIsolatedRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SensitiveTempFileStoreTests-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  @Test("ensureDirectory creates an owner-only, backup-excluded, protected directory")
  func ensureDirectoryAppliesProtection() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let dir = try store.ensureDirectory()

    #expect(dir == store.directoryURL)
    #expect(FileManager.default.fileExists(atPath: dir.path))

    let attributes = try FileManager.default.attributesOfItem(atPath: dir.path)
    let permissions = try #require(attributes[.posixPermissions] as? Int)
    #expect(permissions == 0o700)

    let resourceValues = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(resourceValues.isExcludedFromBackup == true)

    #if os(iOS) && !targetEnvironment(simulator)
    let protection = try #require(attributes[.protectionKey] as? FileProtectionType)
    #expect(protection == .complete)
    #endif
  }

  @Test("writeProtectedData creates unique protected files with owner-only permissions")
  func writeProtectedDataCreatesProtectedUniqueFiles() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let payload = Data("{\"text\":\"private dm\"}\n".utf8)

    let firstURL = try store.writeProtectedData(
      payload,
      prefix: "bluesky-chat-export-2026-01-01",
      fileExtension: "jsonl"
    )
    let secondURL = try store.writeProtectedData(
      payload,
      prefix: "bluesky-chat-export-2026-01-01",
      fileExtension: "jsonl"
    )

    #expect(firstURL != secondURL)
    #expect(firstURL.deletingLastPathComponent().standardizedFileURL == store.directoryURL.standardizedFileURL)
    #expect(firstURL.lastPathComponent.hasPrefix("bluesky-chat-export-2026-01-01-"))
    #expect(firstURL.pathExtension == "jsonl")
    #expect(try Data(contentsOf: firstURL) == payload)

    let attributes = try FileManager.default.attributesOfItem(atPath: firstURL.path)
    let permissions = try #require(attributes[.posixPermissions] as? Int)
    #expect(permissions == 0o600)

    let resourceValues = try firstURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(resourceValues.isExcludedFromBackup == true)

    #if os(iOS) && !targetEnvironment(simulator)
    let protection = try #require(attributes[.protectionKey] as? FileProtectionType)
    #expect(protection == .complete)
    #endif
  }

  @Test("protectExistingFile hardens externally created files in the store")
  func protectExistingFileHardensAttributes() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let wavURL = try store.makeFileURL(prefix: "catbird-mls-voice", fileExtension: "wav")
    try Data([0x52, 0x49, 0x46, 0x46]).write(to: wavURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wavURL.path)

    store.protectExistingFile(at: wavURL)

    let attributes = try FileManager.default.attributesOfItem(atPath: wavURL.path)
    let permissions = try #require(attributes[.posixPermissions] as? Int)
    #expect(permissions == 0o600)

    let resourceValues = try wavURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(resourceValues.isExcludedFromBackup == true)

    #if os(iOS) && !targetEnvironment(simulator)
    let protection = try #require(attributes[.protectionKey] as? FileProtectionType)
    #expect(protection == .complete)
    #endif
  }

  @Test("removeFile deletes existing files and treats missing or nil URLs as success")
  func removeFileIsDeterministicAndIdempotent() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let fileURL = try store.writeProtectedData(
      Data("ephemeral".utf8),
      prefix: "catbird-mls-voice",
      fileExtension: "pcm"
    )
    #expect(FileManager.default.fileExists(atPath: fileURL.path))

    store.removeFile(at: fileURL)
    #expect(!FileManager.default.fileExists(atPath: fileURL.path))

    // Deleting an already-missing file or nil must not throw or crash.
    store.removeFile(at: fileURL)
    store.removeFile(at: nil)
  }

  @Test("purgeAll removes the ephemeral directory and legacy artifacts while preserving unrelated files")
  func purgeAllSweepsEphemeralAndLegacyArtifactsOnly() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let activeExport = try store.writeProtectedData(
      Data("export".utf8),
      prefix: "bluesky-chat-export-2026-01-01",
      fileExtension: "jsonl"
    )
    let activeVoice = try store.writeProtectedData(
      Data("audio".utf8),
      prefix: "catbird-mls-voice",
      fileExtension: "wav"
    )

    // Seed legacy artifacts in the top-level temporary directory.
    let legacyTrashDir = root.appendingPathComponent("catbird-voice-trash", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyTrashDir, withIntermediateDirectories: true)
    let legacyTrashFile = legacyTrashDir.appendingPathComponent("old-voice.wav")
    try Data("trash".utf8).write(to: legacyTrashFile)

    let legacyExport = root.appendingPathComponent("bluesky-chat-export-2025-12-31.jsonl")
    try Data("legacy-dm".utf8).write(to: legacyExport)

    let legacyVoiceWav = root.appendingPathComponent("catbird-mls-voice-legacy.wav")
    try Data("legacy-wav".utf8).write(to: legacyVoiceWav)

    let legacyVoicePcm = root.appendingPathComponent("catbird-mls-voice-legacy.pcm")
    try Data("legacy-pcm".utf8).write(to: legacyVoicePcm)

    let legacyDiagnosticsDir = root.appendingPathComponent("CatbirdDiagnostics", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyDiagnosticsDir, withIntermediateDirectories: true)
    let legacyDiagnosticsFile = legacyDiagnosticsDir.appendingPathComponent("catbird-diagnostics-20260101-000000.txt")
    try Data("legacy-diagnostics".utf8).write(to: legacyDiagnosticsFile)

    // Seed an unrelated file that must survive the sweep.
    let unrelatedFile = root.appendingPathComponent("unrelated-temp-file.txt")
    try Data("keep".utf8).write(to: unrelatedFile)

    store.purgeAll()

    #expect(!FileManager.default.fileExists(atPath: activeExport.path))
    #expect(!FileManager.default.fileExists(atPath: activeVoice.path))
    #expect(!FileManager.default.fileExists(atPath: store.directoryURL.path))
    #expect(!FileManager.default.fileExists(atPath: legacyTrashDir.path))
    #expect(!FileManager.default.fileExists(atPath: legacyExport.path))
    #expect(!FileManager.default.fileExists(atPath: legacyVoiceWav.path))
    #expect(!FileManager.default.fileExists(atPath: legacyVoicePcm.path))
    #expect(!FileManager.default.fileExists(atPath: legacyDiagnosticsDir.path))
    #expect(FileManager.default.fileExists(atPath: unrelatedFile.path))
  }

  @Test("purgeDiagnosticBundles removes active and legacy diagnostic files without touching voice or chat exports")
  func purgeDiagnosticBundlesPreservesVoiceAndChatExports() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let diagnosticBundle = try store.writeProtectedData(
      Data("diagnostic".utf8),
      prefix: "catbird-diagnostics-20261211-050000",
      fileExtension: "txt"
    )
    let activeExport = try store.writeProtectedData(
      Data("export".utf8),
      prefix: "bluesky-chat-export-2026-01-01",
      fileExtension: "jsonl"
    )
    let activeVoice = try store.writeProtectedData(
      Data("audio".utf8),
      prefix: "catbird-mls-voice",
      fileExtension: "wav"
    )

    let legacyDiagnosticsDir = root.appendingPathComponent("CatbirdDiagnostics", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyDiagnosticsDir, withIntermediateDirectories: true)
    let legacyDiagnosticsFile = legacyDiagnosticsDir.appendingPathComponent("catbird-diagnostics-old.txt")
    try Data("legacy".utf8).write(to: legacyDiagnosticsFile)

    let unrelatedFile = root.appendingPathComponent("unrelated-temp-file.txt")
    try Data("keep".utf8).write(to: unrelatedFile)

    store.purgeDiagnosticBundles()

    #expect(!FileManager.default.fileExists(atPath: diagnosticBundle.path))
    #expect(!FileManager.default.fileExists(atPath: legacyDiagnosticsDir.path))
    #expect(FileManager.default.fileExists(atPath: store.directoryURL.path))
    #expect(FileManager.default.fileExists(atPath: activeExport.path))
    #expect(FileManager.default.fileExists(atPath: activeVoice.path))
    #expect(FileManager.default.fileExists(atPath: unrelatedFile.path))
  }
}
