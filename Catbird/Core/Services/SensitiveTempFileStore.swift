import Foundation
import OSLog

/// Centralized ephemeral store for sensitive temporary files (voice recordings,
/// direct message exports) inside `temporaryDirectory`.
///
/// Enforces owner-only `0o700` directory permissions, `0o600` file permissions,
/// `isExcludedFromBackup = true`, and `FileProtectionType.complete` on iOS.
struct SensitiveTempFileStore: Sendable {
  static let shared = SensitiveTempFileStore()

  static let defaultDirectoryName = "catbird-sensitive-temp"
  static let legacyVoiceTrashDirectoryName = "catbird-voice-trash"
  static let legacyChatExportPrefix = "bluesky-chat-export-"
  static let legacyChatExportExtension = "jsonl"

  private static let logger = Logger(subsystem: "blue.catbird", category: "SensitiveTempFileStore")

  /// Parent temporary directory (defaults to `FileManager.default.temporaryDirectory`).
  let baseDirectory: URL
  /// Dedicated subdirectory name inside `baseDirectory` for active ephemeral files.
  let directoryName: String

  var directoryURL: URL {
    baseDirectory.appendingPathComponent(directoryName, isDirectory: true)
  }

  init(
    baseDirectory: URL = FileManager.default.temporaryDirectory,
    directoryName: String = Self.defaultDirectoryName
  ) {
    self.baseDirectory = baseDirectory
    self.directoryName = directoryName
  }

  // MARK: - Directory Management

  /// Ensures the protected ephemeral subdirectory exists with `0o700` permissions,
  /// backup exclusion, and `FileProtectionType.complete` on iOS.
  @discardableResult
  func ensureDirectory() throws -> URL {
    let dir = directoryURL
    let fileManager = FileManager.default
    var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
    #if os(iOS)
    attributes[.protectionKey] = FileProtectionType.complete
    #endif

    try fileManager.createDirectory(
      at: dir,
      withIntermediateDirectories: true,
      attributes: attributes
    )

    // Re-apply attributes in case the directory already existed with weaker permissions.
    try fileManager.setAttributes(attributes, ofItemAtPath: dir.path)

    var target = dir
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try target.setResourceValues(values)

    return dir
  }

  // MARK: - File Allocation & Protected Writes

  /// Allocates a unique file URL inside the protected ephemeral directory.
  func makeFileURL(prefix: String, fileExtension: String) throws -> URL {
    let dir = try ensureDirectory()
    let cleanExtension = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    let uniqueID = UUID().uuidString.lowercased()
    let fileName = cleanExtension.isEmpty
      ? "\(prefix)-\(uniqueID)"
      : "\(prefix)-\(uniqueID).\(cleanExtension)"
    return dir.appendingPathComponent(fileName, isDirectory: false)
  }

  /// Writes `data` atomically to a newly allocated protected file inside the ephemeral directory.
  @discardableResult
  func writeProtected(_ data: Data, prefix: String, fileExtension: String) throws -> URL {
    let fileURL = try makeFileURL(prefix: prefix, fileExtension: fileExtension)
    try writeProtected(data, to: fileURL)
    return fileURL
  }

  /// Writes `data` atomically to `url` with complete file protection (iOS), `0o600`
  /// permissions, and backup exclusion.
  func writeProtected(_ data: Data, to url: URL) throws {
    let parentDir = url.deletingLastPathComponent().standardizedFileURL
    if parentDir == directoryURL.standardizedFileURL {
      try ensureDirectory()
    }

    #if os(iOS)
    try data.write(to: url, options: [.atomic, .completeFileProtection])
    #else
    try data.write(to: url, options: [.atomic])
    #endif

    protectFile(at: url)
  }

  /// Applies `0o600` POSIX permissions, backup exclusion, and `FileProtectionType.complete`
  /// (on iOS) to an existing file (such as an audio recording created by `AVAudioRecorder`).
  func protectFile(at url: URL) {
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: url.path) else { return }

    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try target.setResourceValues(values)
    } catch {
      Self.logger.error(
        "Failed to exclude sensitive temp file from backup (\(url.lastPathComponent, privacy: .public)): \(error.localizedDescription, privacy: .public)"
      )
    }

    var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
    #if os(iOS)
    attributes[.protectionKey] = FileProtectionType.complete
    #endif
    do {
      try fileManager.setAttributes(attributes, ofItemAtPath: url.path)
    } catch {
      Self.logger.error(
        "Failed to apply protection attributes to sensitive temp file (\(url.lastPathComponent, privacy: .public)): \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  // MARK: - Deletion & Purge

  /// Immediately removes an individual file. Missing files are treated as success;
  /// unexpected filesystem errors are logged without throwing.
  func removeFile(at url: URL?) {
    guard let url else { return }
    removeItemIgnoringMissing(at: url)
  }

  /// Removes the entire ephemeral subdirectory and sweeps legacy temporary locations
  /// (`catbird-voice-trash` and top-level `bluesky-chat-export-*.jsonl`).
  func purgeAll() {
    removeItemIgnoringMissing(at: directoryURL)
    purgeLegacyFiles()
  }

  /// Sweeps legacy temporary locations in `baseDirectory` created by older builds.
  func purgeLegacyFiles() {
    let legacyTrashURL = baseDirectory.appendingPathComponent(
      Self.legacyVoiceTrashDirectoryName,
      isDirectory: true
    )
    removeItemIgnoringMissing(at: legacyTrashURL)

    let fileManager = FileManager.default
    do {
      let entries = try fileManager.contentsOfDirectory(
        at: baseDirectory,
        includingPropertiesForKeys: nil,
        options: []
      )
      for entry in entries where Self.isLegacyChatExportFile(entry) {
        removeItemIgnoringMissing(at: entry)
      }
    } catch {
      if !Self.isFileNotFoundError(error) {
        Self.logger.error(
          "Failed to scan temporary directory for legacy chat exports: \(error.localizedDescription, privacy: .public)"
        )
      }
    }
  }

  /// Purges the ephemeral directory and legacy files on a background utility task.
  func purgeAllInBackground() {
    let store = self
    Task.detached(priority: .utility) {
      store.purgeAll()
    }
  }

  /// Convenience static helper that purges the shared ephemeral store and legacy locations.
  static func purgeAll() {
    shared.purgeAll()
  }

  /// Convenience static helper for cold-start recovery sweeps off the main thread.
  static func purgeAllInBackground() {
    shared.purgeAllInBackground()
  }

  // MARK: - Private Helpers

  private func removeItemIgnoringMissing(at url: URL) {
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      if Self.isFileNotFoundError(error) { return }
      Self.logger.error(
        "Failed to remove sensitive temp item (\(url.lastPathComponent, privacy: .public)): \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  private static func isLegacyChatExportFile(_ url: URL) -> Bool {
    let name = url.lastPathComponent
    return name.hasPrefix(legacyChatExportPrefix) && url.pathExtension == legacyChatExportExtension
  }

  private static func isFileNotFoundError(_ error: Error) -> Bool {
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileNoSuchFile.rawValue {
      return true
    }
    if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
      return true
    }
    return false
  }
}
