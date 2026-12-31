import Foundation
import Testing
@testable import Catbird

@Suite("Settings Polish: Icons, App Server & Cache Usage")
struct SettingsPolishTests {
  // MARK: - #18 Liquid Glass Classic App Icon

  @Test("AppIconChoice exposes Liquid Glass Classic alongside Default and Classic")
  func appIconChoicesIncludeClassicGlass() {
    #expect(AppIconChoice.allCases.contains(.default))
    #expect(AppIconChoice.allCases.contains(.classicGlass))
    #expect(AppIconChoice.allCases.contains(.classic))

    #expect(AppIconChoice.default.alternateIconName == nil)
    #expect(AppIconChoice.classicGlass.alternateIconName == "CatbirdClassicGlass")
    #expect(AppIconChoice.classicGlass.previewImageName == "AppIconPreviewClassicGlass")
    #expect(AppIconChoice.classicGlass.previewIncludesLiquidGlassMask == true)
    #expect(AppIconChoice.classic.alternateIconName == "CatbirdClassic")
    #expect(AppIconChoice.classic.previewIncludesLiquidGlassMask == false)
  }

  // MARK: - #20 App Server Rename & Eurosky AppView

  @Test("AppViewOption exposes Bluesky, Blacksky, and Eurosky presets with verified service DIDs")
  func appViewOptionPresetsAndResolution() {
    let presets = AdvancedSettingsView.AppViewOption.allCases.filter { $0 != .custom }
    #expect(presets == [.blueskyPBC, .blacksky, .eurosky])

    #expect(AdvancedSettingsView.AppViewOption.blueskyPBC.did == "did:web:api.bsky.app#bsky_appview")
    #expect(AdvancedSettingsView.AppViewOption.blacksky.did == "did:web:api.blacksky.community#bsky_appview")
    #expect(AdvancedSettingsView.AppViewOption.eurosky.did == "did:web:api.eurosky.network#bsky_appview")
    #expect(AdvancedSettingsView.AppViewOption.custom.did == nil)

    let bluesky = AdvancedSettingsView.AppViewOption.resolve(did: "did:web:api.bsky.app#bsky_appview")
    #expect(bluesky.option == .blueskyPBC)
    #expect(bluesky.customDID.isEmpty)

    let blacksky = AdvancedSettingsView.AppViewOption.resolve(did: "did:web:api.blacksky.community#bsky_appview")
    #expect(blacksky.option == .blacksky)
    #expect(blacksky.customDID.isEmpty)

    let eurosky = AdvancedSettingsView.AppViewOption.resolve(did: "  did:web:api.eurosky.network#bsky_appview \n")
    #expect(eurosky.option == .eurosky)
    #expect(eurosky.customDID.isEmpty)

    let custom = AdvancedSettingsView.AppViewOption.resolve(did: "did:web:custom.example#bsky_appview")
    #expect(custom.option == .custom)
    #expect(custom.customDID == "did:web:custom.example#bsky_appview")
  }

  @Test("SettingsCatalog indexes App Server, Eurosky, and legacy Feed Server alias")
  func settingsCatalogAppServerAndEuroskySearch() {
    let appServerMatches = SettingsCatalog.search("App Server")
    #expect(appServerMatches.contains { $0.title == "App Server" && $0.target.screen == .providers && $0.target.control?.rawValue == "advanced.appView" })

    let euroskyMatches = SettingsCatalog.search("Eurosky")
    #expect(euroskyMatches.contains { $0.target.screen == .providers && $0.target.control?.rawValue == "advanced.appView" })

    let legacyFeedServerMatches = SettingsCatalog.search("Feed Server")
    #expect(legacyFeedServerMatches.contains { $0.target.screen == .providers && $0.target.control?.rawValue == "advanced.appView" })
  }

  @Test("SettingsCatalog indexes Trending Topics Source with Discovery control ID and aliases")
  func settingsCatalogTrendingTopicsSourceSearch() {
    let expectedTarget = SettingsTarget(
      screen: .discovery,
      control: SettingsControlID(rawValue: "feed.trendingTopicsSource")
    )
    for query in ["Trending Topics Source", "communities", "global", "trending source"] {
      let matches = SettingsCatalog.search(query)
      #expect(
        matches.contains { $0.title == "Trending Topics Source" && $0.target == expectedTarget },
        "Expected query '\(query)' to resolve to Discovery's Trending Topics Source picker"
      )
    }
  }

  @Test("SettingsCatalog indexes Scan Encrypted Chat Images and Prioritize Followed Accounts")
  func settingsCatalogReconciledControlsSearch() {
    for query in ["sensitive content", "scan", "Scan Encrypted Chat Images"] {
      let matches = SettingsCatalog.search(query)
      #expect(
        matches.contains {
          $0.target.screen == .messages
            && $0.target.control?.rawValue == "messages.sensitiveContentScanning"
        },
        "Expected query '\(query)' to match messages.sensitiveContentScanning"
      )
    }

    for query in ["prioritize followed", "followed", "Prioritize Followed Accounts"] {
      let matches = SettingsCatalog.search(query)
      #expect(
        matches.contains {
          $0.target.screen == .threads
            && $0.target.control?.rawValue == "feed.prioritizeFollowedUsers"
        },
        "Expected query '\(query)' to match feed.prioritizeFollowedUsers"
      )
    }
  }

  @Test("ThreadSettingsView resolves defaults and formats pending change summaries")
  @MainActor
  func threadSettingsViewResolutionAndPendingSummary() {
    #expect(ThreadSettingsView.resolvedSort(from: nil) == "top")
    #expect(ThreadSettingsView.resolvedSort(from: "hot") == "top")
    #expect(ThreadSettingsView.resolvedSort(from: "newest") == "newest")
    #expect(ThreadSettingsView.resolvedSort(from: "oldest") == "oldest")

    #expect(ThreadSettingsView.resolvedPrioritizeFollowedUsers(from: nil) == true)
    #expect(ThreadSettingsView.resolvedPrioritizeFollowedUsers(from: true) == true)
    #expect(ThreadSettingsView.resolvedPrioritizeFollowedUsers(from: false) == false)

    #expect(ThreadSettingsView.pendingChangeSummary(sort: nil, prioritizeFollowedUsers: nil) == nil)
    let sortSummary = ThreadSettingsView.pendingChangeSummary(sort: "newest", prioritizeFollowedUsers: nil)
    #expect(sortSummary?.contains("Latest") == true)
    #expect(sortSummary?.contains("Bluesky") == true)

    let prioritizeSummary = ThreadSettingsView.pendingChangeSummary(sort: nil, prioritizeFollowedUsers: false)
    #expect(prioritizeSummary?.contains("Prioritize Followed Accounts: Off") == true)
    #expect(prioritizeSummary?.contains("Bluesky") == true)
  }

  // MARK: - #21 Image & Web Cache Storage Usage

  @Test("SettingsCacheUsage computes total bytes from image and web caches")
  func cacheUsageTotalBytes() {
    let usage = SettingsCacheUsage(imageCacheBytes: 12_500_000, webCacheBytes: 3_250_000)
    #expect(usage.totalBytes == 15_750_000)
    #expect(SettingsCacheUsage.zero.totalBytes == 0)
  }

  @Test("SettingsCacheStorage formats byte counts consistently with ByteCountFormatter")
  func cacheByteCountFormatting() {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
    formatter.includesUnit = true
    formatter.isAdaptive = true

    for sample: Int64 in [0, 512, 4_096, 1_500_000, 250_000_000] {
      #expect(SettingsCacheStorage.formatByteCount(sample) == formatter.string(fromByteCount: sample))
    }
    // Negative byte counts clamp cleanly to zero rather than rendering negative storage.
    #expect(SettingsCacheStorage.formatByteCount(-42) == formatter.string(fromByteCount: 0))
  }

  @Test("SettingsCacheStorage measures nested cache files accurately and returns zero for missing directories")
  func directorySizeCalculation() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory
      .appendingPathComponent("catbird-cache-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? fileManager.removeItem(at: root) }

    // Missing directory returns 0.
    #expect(SettingsCacheStorage.directorySize(at: root, fileManager: fileManager) == 0)

    let nested = root.appendingPathComponent("nested", isDirectory: true)
    try fileManager.createDirectory(at: nested, withIntermediateDirectories: true)

    // Empty directory returns 0.
    #expect(SettingsCacheStorage.directorySize(at: root, fileManager: fileManager) == 0)

    let fileA = root.appendingPathComponent("image-a.bin")
    let fileB = nested.appendingPathComponent("image-b.bin")
    let payloadA = Data(repeating: 0xAA, count: 16_384)
    let payloadB = Data(repeating: 0xBB, count: 8_192)
    try payloadA.write(to: fileA)
    try payloadB.write(to: fileB)

    let measured = SettingsCacheStorage.directorySize(at: root, fileManager: fileManager)
    #expect(measured >= Int64(payloadA.count + payloadB.count))

    // Removing files drops the measured directory size back to 0.
    try fileManager.removeItem(at: fileA)
    try fileManager.removeItem(at: fileB)
    #expect(SettingsCacheStorage.directorySize(at: root, fileManager: fileManager) == 0)
  }

  @Test("SettingsCacheStorage deduplicates identical and nested directory paths to avoid double counting")
  func deduplicatedRootDirectoriesPreventDoubleCounting() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory
      .appendingPathComponent("catbird-dedup-test-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("NetworkCache", isDirectory: true)
    let sibling = fileManager.temporaryDirectory
      .appendingPathComponent("catbird-dedup-test-\(UUID().uuidString)-sibling", isDirectory: true)
    defer {
      try? fileManager.removeItem(at: root)
      try? fileManager.removeItem(at: sibling)
    }

    try fileManager.createDirectory(at: child, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: sibling, withIntermediateDirectories: true)

    let childPayload = Data(repeating: 0x11, count: 12_288)
    let siblingPayload = Data(repeating: 0x22, count: 4_096)
    try childPayload.write(to: child.appendingPathComponent("entry.dat"))
    try siblingPayload.write(to: sibling.appendingPathComponent("other.dat"))

    let roots = SettingsCacheStorage.deduplicatedRootDirectories([child, root, root, sibling])
    #expect(roots.count == 2)

    let expectedSinglePass = SettingsCacheStorage.directorySize(at: root, fileManager: fileManager)
      + SettingsCacheStorage.directorySize(at: sibling, fileManager: fileManager)
    let combined = SettingsCacheStorage.totalDirectorySize(
      at: [child, root, root, sibling],
      fileManager: fileManager
    )
    #expect(combined == expectedSinglePass)
  }

  @Test("Deprecated SwiftData properties retain default values on AppSettingsModel for store compatibility")
  func deprecatedModelFieldsRetainDefaults() {
    let model = AppSettingsModel(accountDID: "did:plc:deprecated-schema-check")
    #expect(model.longPressDuration == 0.5)
    #expect(model.shakeToUndo == true)
    #expect(model.showSavedFeedSamples == false)
    #expect(model.mlsMessageRetentionDays == 30)
  }
}
