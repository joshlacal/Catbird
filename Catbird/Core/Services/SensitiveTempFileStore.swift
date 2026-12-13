import Foundation
import os

/// Manages a dedicated ephemeral directory inside `temporaryDirectory` for sensitive temporary
/// files such as MLS voice recordings, Bluesky direct message exports, and diagnostic bundles.
///
/// On iOS, the directory and all files written through this store receive
/// `FileProtectionType.complete` (encrypted whenever the device is locked), owner-only POSIX
/// permissions (`0o700` for the directory, `0o600` for files), and `isExcludedFromBackup = true`.
/// On macOS, owner-only POSIX permissions and backup exclusion are enforced.
struct SensitiveTempFileStore: Sendable {
  static let shared = SensitiveTempFileStore()

  static let defaultDirectoryName = "catbird-sensitive-temp"
  static let legacyVoiceTrashDirectoryName = "catbird-voice-trash"
  static let legacyDiagnosticsDirectoryName = "CatbirdDiagnostics"
  static let diagnosticBundlePrefix = "catbird-diagnostics-"
  static let legacyChatExportPrefix = "bluesky-chat-export-"
  static let legacyChatExportSuffix = ".jsonl"
  static let legacyVoiceFilePrefix = "catbird-mls-voice-"

  let baseTemporaryDirectory: URL
  let directoryURL: URL

  private let logger = Logger(subsystem: "blue.catbird", category: "SensitiveTempFileStore")

  init(
    baseTemporaryDirectory: URL = FileManager.default.temporaryDirectory,
    directoryName: String = SensitiveTempFileStore.defaultDirectoryName
  ) {
    self.baseTemporaryDirectory = baseTemporaryDirectory
    self.directoryURL = baseTemporaryDirectory.appendingPathComponent(
      directoryName,
      isDirectory: true
    )
  }

  // MARK: - Directory & File Allocation

  /// Ensures the protected ephemeral directory exists with owner-only permissions, backup
  /// exclusion, and `FileProtectionType.complete` on iOS.
  @discardableResult
  func ensureDirectory() throws -> URL {
    let fileManager = FileManager.default
    try fileManager.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: true,
      attributes: Self.directoryAttributes()
    )
    applyDirectoryProtection(at: directoryURL)
    return directoryURL
  }

  /// Allocates a unique file URL inside the protected ephemeral directory.
  func makeFileURL(prefix: String, fileExtension: String) throws -> URL {
    let directory = try ensureDirectory()
    let trimmedExtension = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    let fileName: String
    if trimmedExtension.isEmpty {
      fileName = "\(prefix)-\(UUID().uuidString.lowercased())"
    } else {
      fileName = "\(prefix)-\(UUID().uuidString.lowercased()).\(trimmedExtension)"
    }
    return directory.appendingPathComponent(fileName, isDirectory: false)
  }

  /// Atomically writes `data` into a unique file inside the protected ephemeral directory with
  /// `FileProtectionType.complete` (iOS), `0o600` permissions, and backup exclusion.
  @discardableResult
  func writeProtectedData(
    _ data: Data,
    prefix: String,
    fileExtension: String
  ) throws -> URL {
    let url = try makeFileURL(prefix: prefix, fileExtension: fileExtension)
    #if os(iOS)
    try data.write(to: url, options: [.atomic, .completeFileProtection])
    #else
    try data.write(to: url, options: [.atomic])
    #endif
    protectExistingFile(at: url)
    return url
  }

  /// Applies OS file protection, owner-only `0o600` permissions, and backup exclusion to a file
  /// that was created externally (such as by `AVAudioRecorder`).
  func protectExistingFile(at url: URL) {
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: url.path) else { return }

    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try target.setResourceValues(values)
    } catch where !Self.isMissingFileError(error) {
      logger.debug(
        "Could not exclude sensitive temp file \(url.lastPathComponent, privacy: .public) from backup: \(error.localizedDescription, privacy: .public)"
      )
    } catch {}

    do {
      try fileManager.setAttributes(Self.fileAttributes(), ofItemAtPath: url.path)
    } catch where !Self.isMissingFileError(error) {
      logger.debug(
        "Could not apply protection attributes to \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
      )
    } catch {}
  }

  // MARK: - Deterministic Deletion & Purge Sweeps

  /// Immediately deletes a single file. Missing files are treated as success; unexpected errors
  /// are logged without crashing or throwing.
  func removeFile(at url: URL?) {
    guard let url else { return }
    do {
      try FileManager.default.removeItem(at: url)
    } catch where Self.isMissingFileError(error) {
      return
    } catch {
      logger.error(
        "Failed to remove sensitive temp file \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  /// Deletes the entire ephemeral directory and sweeps legacy temporary locations
  /// (`catbird-voice-trash`, `CatbirdDiagnostics`, and top-level `bluesky-chat-export-*.jsonl` /
  /// `catbird-mls-voice-*`).
  func purgeAll() {
    removeItemIgnoringMissing(at: directoryURL)
    purgeLegacyArtifacts()
  }

  /// Deletes exported diagnostic bundle files inside the protected ephemeral directory and
  /// removes any legacy `CatbirdDiagnostics` directory without touching voice or chat exports.
  func purgeDiagnosticBundles() {
    let legacyDiagnosticsURL = baseTemporaryDirectory.appendingPathComponent(
      Self.legacyDiagnosticsDirectoryName,
      isDirectory: true
    )
    removeItemIgnoringMissing(at: legacyDiagnosticsURL)

    let contents: [URL]
    do {
      contents = try FileManager.default.contentsOfDirectory(
        at: directoryURL,
        includingPropertiesForKeys: nil,
        options: []
      )
    } catch where Self.isMissingFileError(error) {
      return
    } catch {
      logger.error(
        "Failed to scan sensitive temp directory for diagnostic bundles: \(error.localizedDescription, privacy: .public)"
      )
      return
    }

    for itemURL in contents where itemURL.lastPathComponent.hasPrefix(Self.diagnosticBundlePrefix) {
      removeItemIgnoringMissing(at: itemURL)
    }
  }

  /// Removes legacy uncleaned temporary voice, chat export, and diagnostic artifacts from
  /// `baseTemporaryDirectory` without disturbing unrelated temporary files.
  func purgeLegacyArtifacts() {
    let legacyTrashURL = baseTemporaryDirectory.appendingPathComponent(
      Self.legacyVoiceTrashDirectoryName,
      isDirectory: true
    )
    removeItemIgnoringMissing(at: legacyTrashURL)

    let legacyDiagnosticsURL = baseTemporaryDirectory.appendingPathComponent(
      Self.legacyDiagnosticsDirectoryName,
      isDirectory: true
    )
    removeItemIgnoringMissing(at: legacyDiagnosticsURL)

    let contents: [URL]
    do {
      contents = try FileManager.default.contentsOfDirectory(
        at: baseTemporaryDirectory,
        includingPropertiesForKeys: nil,
        options: []
      )
    } catch where Self.isMissingFileError(error) {
      return
    } catch {
      logger.error(
        "Failed to scan temporary directory for legacy sensitive files: \(error.localizedDescription, privacy: .public)"
      )
      return
    }

    for itemURL in contents {
      let name = itemURL.lastPathComponent
      let isLegacyChatExport =
        name.hasPrefix(Self.legacyChatExportPrefix) && name.hasSuffix(Self.legacyChatExportSuffix)
      let isLegacyVoiceFile =
        name.hasPrefix(Self.legacyVoiceFilePrefix)
        && (name.hasSuffix(".wav") || name.hasSuffix(".pcm"))
      if isLegacyChatExport || isLegacyVoiceFile {
        removeItemIgnoringMissing(at: itemURL)
      }
    }
  }

  /// Purges exported diagnostic bundles and legacy diagnostic directories from the shared store.
  static func purgeDiagnosticBundles() {
    shared.purgeDiagnosticBundles()
  }

  /// Purges the shared ephemeral store and legacy temporary artifacts synchronously.
  static func purgeAll() {
    shared.purgeAll()
  }

  /// Purges the shared ephemeral store and legacy temporary artifacts off the main thread
  /// during cold app launch.
  static func purgeAllInBackground() {
    Task.detached(priority: .utility) {
      shared.purgeAll()
    }
  }

  // MARK: - Private Helpers

  private static func directoryAttributes() -> [FileAttributeKey: Any] {
    #if os(iOS)
    return [
      .posixPermissions: 0o700,
      .protectionKey: FileProtectionType.complete,
    ]
    #else
    return [
      .posixPermissions: 0o700,
    ]
    #endif
  }

  private static func fileAttributes() -> [FileAttributeKey: Any] {
    #if os(iOS)
    return [
      .posixPermissions: 0o600,
      .protectionKey: FileProtectionType.complete,
    ]
    #else
    return [
      .posixPermissions: 0o600,
    ]
    #endif
  }

  private func applyDirectoryProtection(at url: URL) {
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try target.setResourceValues(values)
    } catch {
      logger.debug(
        "Could not exclude sensitive temp directory from backup: \(error.localizedDescription, privacy: .public)"
      )
    }

    do {
      try FileManager.default.setAttributes(Self.directoryAttributes(), ofItemAtPath: url.path)
    } catch {
      logger.debug(
        "Could not apply protection attributes to sensitive temp directory: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  private func removeItemIgnoringMissing(at url: URL) {
    do {
      try FileManager.default.removeItem(at: url)
    } catch where Self.isMissingFileError(error) {
      return
    } catch {
      logger.error(
        "Failed to purge sensitive temp item \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  private static func isMissingFileError(_ error: Error) -> Bool {
    if let cocoaError = error as? CocoaError, cocoaError.code == .fileNoSuchFile {
      return true
    }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError {
      return true
    }
    if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
      return true
    }
    return false
  }
}
