//
//  DiagnosticsBundleBuilderTests.swift
//  CatbirdTests
//
//  Swift Testing unit tests verifying diagnostic bundle redaction, metadata headers,
//  optional MLS diagnostics inclusion, and Settings catalog search indexing.
//

import Foundation
import Testing
@testable import Catbird

@Suite("Diagnostics Bundle Builder & Support Sheet")
struct DiagnosticsBundleBuilderTests {

  private func sampleEnvironment(mlsRuntimeAllowed: Bool) -> DiagnosticEnvironmentMetadata {
    DiagnosticEnvironmentMetadata(
      appVersion: "2.4.0 (412)",
      osVersion: "26.0.1",
      deviceModel: "iPhone",
      platform: "iOS",
      mlsRuntimeAllowed: mlsRuntimeAllowed,
      generatedAt: Date(timeIntervalSince1970: 1_765_432_800)
    )
  }

  // MARK: - Redaction Tests

  @Test("DiagnosticBundleRedactor strips AT Protocol DIDs, Authorization headers, Bearer/DPoP tokens, JWTs, cookies, and private message bodies")
  func redactorStripsSensitiveIdentifiersAndSecrets() {
    let fakeBearer = ["super", "secret", "access", "token", "1234567890"].joined(separator: "_")
    let fakeDPoPAuthJWT = [
      "eyJhbGciOiJFUzI1NiIsInR5cCI6ImRwb3Arand0In0",
      "eyJzdWIiOiIxMjM0NTY3ODkwIn0",
      "signatureValue12345",
    ].joined(separator: ".")
    let fakeDPoPHeaderJWT = [
      "eyJhbGciOiJFUzI1NiJ9",
      "eyJqdGkiOiJhYmMxMjMifQ",
      "dpopSig987654",
    ].joined(separator: ".")
    let sensitiveInput = """
    User did:plc:ewvi7nxzyoun6zhxrhs64oiz requested https://bsky.social/xrpc/app.bsky.actor.getProfile?actor=did%3Aweb%3Aexample.com
    Secondary key did:key:z6MkpTHR8VNsBxYAAWHut2Geadd9jSwuBV8xRoAnwWsdvktH
    Authorization: Bearer \(fakeBearer)
    Authorization: DPoP \(fakeDPoPAuthJWT)
    DPoP: \(fakeDPoPHeaderJWT)
    Cookie: session=top_secret_cookie_value; sid=99887766
    Set-Cookie: session=another_cookie_value; HttpOnly
    {"access_token":"oauth_access_999","refresh_token":"oauth_refresh_888","plaintext":"meet me at midnight"}
    messageBody=private chat secret text
    """

    let redacted = DiagnosticBundleRedactor.redact(sensitiveInput)

    #expect(!redacted.contains("ewvi7nxzyoun6zhxrhs64oiz"))
    #expect(!redacted.contains("example.com"))
    #expect(!redacted.contains("z6MkpTHR8VNsBxYAAWHut2Geadd9jSwuBV8xRoAnwWsdvktH"))
    #expect(redacted.contains("did:redacted"))

    #expect(!redacted.contains("super_secret_access_token_1234567890"))
    #expect(!redacted.contains("signatureValue12345"))
    #expect(!redacted.contains("dpopSig987654"))
    #expect(!redacted.contains("top_secret_cookie_value"))
    #expect(!redacted.contains("another_cookie_value"))
    #expect(!redacted.contains("oauth_access_999"))
    #expect(!redacted.contains("oauth_refresh_888"))
    #expect(!redacted.contains("meet me at midnight"))
    #expect(!redacted.contains("private chat secret text"))
    #expect(redacted.contains("[REDACTED]"))
  }

  // MARK: - Bundle Builder Tests

  @Test("DiagnosticsBundleBuilder includes environment metadata header and redacted app logs")
  func builderIncludesMetadataAndRedactedLogs() async {
    let env = sampleEnvironment(mlsRuntimeAllowed: false)
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _ in
        [
          "[2026-12-11T05:00:00.000Z] [ERROR] [blue.catbird/Feed] Failed for did:plc:abcdef1234567890 with Authorization: Bearer secret_token_xyz",
          "[2026-12-11T05:00:01.000Z] [INFO] [blue.catbird/Sync] Retrying request with refreshJwt=\(["eyJhbGciOiJIUzI1NiJ9", "eyJ1c2VyIjoiYSJ9", "sigToken1234"].joined(separator: "."))",
        ]
      },
      mlsDiagnosticsProvider: { "MLS event should not appear when disabled" }
    )

    let request = DiagnosticBundleRequest(
      environment: env,
      category: .feed,
      userNotes: "Feed failed for did:plc:notesuser12345",
      includeAppLogs: true,
      includeMLSDiagnostics: true
    )

    let bundle = await builder.buildBundle(for: request)

    #expect(bundle.fullText.contains("App Version: 2.4.0 (412)"))
    #expect(bundle.fullText.contains("Platform: iOS"))
    #expect(bundle.fullText.contains("OS Version: 26.0.1"))
    #expect(bundle.fullText.contains("Device Model: iPhone"))
    #expect(bundle.fullText.contains("MLS Runtime: Disabled"))
    #expect(bundle.fullText.contains("Category: Feeds & Timeline"))

    #expect(bundle.appLogLineCount == 2)
    #expect(bundle.includedMLSDiagnostics == false)
    #expect(!bundle.fullText.contains("MLS event should not appear when disabled"))

    #expect(!bundle.fullText.contains("abcdef1234567890"))
    #expect(!bundle.fullText.contains("secret_token_xyz"))
    #expect(!bundle.fullText.contains("sigToken1234"))
    #expect(!bundle.fullText.contains("notesuser12345"))
    #expect(bundle.fullText.contains("did:redacted"))
    #expect(bundle.suggestedFilename.hasSuffix(".txt"))
  }

  @Test("DiagnosticsBundleBuilder appends redacted MLS diagnostics only when MLS runtime is allowed and opted in")
  func builderAppendsMLSDiagnosticsWhenAllowedAndOptedIn() async {
    let env = sampleEnvironment(mlsRuntimeAllowed: true)
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _ in ["[2026-12-11T05:00:00.000Z] [INFO] [blue.catbird/App] Ready"] },
      mlsDiagnosticsProvider: {
        "2026-12-11T05:00:00Z sendFailed code=429 RateLimited did:plc:mlsuser987654321"
      }
    )

    let optedIn = await builder.buildBundle(
      for: DiagnosticBundleRequest(
        environment: env,
        category: .encryptedChat,
        includeAppLogs: true,
        includeMLSDiagnostics: true
      )
    )
    #expect(optedIn.includedMLSDiagnostics == true)
    #expect(optedIn.fullText.contains("=== Encrypted Chat Diagnostics ==="))
    #expect(optedIn.fullText.contains("429 RateLimited"))
    #expect(!optedIn.fullText.contains("mlsuser987654321"))
    #expect(optedIn.fullText.contains("did:redacted"))

    let optedOut = await builder.buildBundle(
      for: DiagnosticBundleRequest(
        environment: env,
        category: .encryptedChat,
        includeAppLogs: true,
        includeMLSDiagnostics: false
      )
    )
    #expect(optedOut.includedMLSDiagnostics == false)
    #expect(!optedOut.fullText.contains("=== Encrypted Chat Diagnostics ==="))
  }

  @Test("DiagnosticsBundleBuilder handles OSLogStore read errors gracefully without dropping metadata")
  func builderHandlesLogStoreErrorGracefully() async {
    struct TestLogError: LocalizedError {
      var errorDescription: String? { "OSLogStore failed for did:plc:erroruser12345" }
    }

    let env = sampleEnvironment(mlsRuntimeAllowed: false)
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _ in throw TestLogError() },
      mlsDiagnosticsProvider: { nil }
    )

    let bundle = await builder.buildBundle(
      for: DiagnosticBundleRequest(environment: env, includeAppLogs: true, includeMLSDiagnostics: false)
    )

    #expect(bundle.appLogLineCount == 0)
    #expect(bundle.fullText.contains("App Version: 2.4.0 (412)"))
    #expect(bundle.fullText.contains("Unable to read OSLogStore entries"))
    #expect(!bundle.fullText.contains("erroruser12345"))
    #expect(bundle.fullText.contains("did:redacted"))
  }

  // MARK: - ViewModel Tests

  @Test("SupportDiagnosticsViewModel resolves support web URL and mailto fallback")
  @MainActor
  func viewModelSupportURLResolution() {
    let webURL = URL(string: "https://catbird.blue/support")!
    let vmWithWeb = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: true,
      initialCategory: .encryptedChat,
      defaultIncludeMLSDiagnostics: true,
      environment: sampleEnvironment(mlsRuntimeAllowed: true),
      supportURLProvider: { webURL },
      supportEmailProvider: { "support@catbird.blue" }
    )
    #expect(vmWithWeb.includeMLSDiagnostics == true)
    #expect(vmWithWeb.supportWebURL == webURL)
    #expect(vmWithWeb.primarySupportURL == webURL)
    #expect(vmWithWeb.supportMailtoURL?.scheme == "mailto")

    let vmEmailOnly = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      initialCategory: .general,
      defaultIncludeMLSDiagnostics: true,
      environment: sampleEnvironment(mlsRuntimeAllowed: false),
      supportURLProvider: { nil },
      supportEmailProvider: { "support@catbird.blue" }
    )
    #expect(vmEmailOnly.includeMLSDiagnostics == false)
    #expect(vmEmailOnly.primarySupportURL?.scheme == "mailto")
  }

  @Test("SupportDiagnosticsViewModel includes redacted userNotes in summaryText and supportMailtoURL")
  @MainActor
  func viewModelIncludesRedactedNotesInSummaryAndMailto() {
    let vm = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      initialCategory: .account,
      initialNotes: "Sign-in failed for did:plc:signinuser12345 with Authorization: Bearer secret_login_token_999",
      environment: sampleEnvironment(mlsRuntimeAllowed: false),
      supportURLProvider: { URL(string: "https://catbird.blue/support") },
      supportEmailProvider: { "support@catbird.blue" }
    )

    #expect(vm.summaryText.contains("Category: Account & Sign In"))
    #expect(vm.summaryText.contains("Notes:"))
    #expect(vm.summaryText.contains("did:redacted"))
    #expect(!vm.summaryText.contains("signinuser12345"))
    #expect(!vm.summaryText.contains("secret_login_token_999"))

    let mailtoURL = vm.supportMailtoURL
    #expect(mailtoURL?.scheme == "mailto")
    let components = mailtoURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    let body = components?.queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(body.contains("Notes:"))
    #expect(body.contains("did:redacted"))
    #expect(!body.contains("signinuser12345"))
    #expect(!body.contains("secret_login_token_999"))
  }

  @Test("SupportDiagnosticsViewModel builds supportHandoffURL with redacted safe metadata and excludes sensitive data")
  @MainActor
  func viewModelSupportHandoffURLContainsOnlySafeRedactedMetadata() {
    let env = DiagnosticEnvironmentMetadata(
      appVersion: "2.4.0 (did:plc:leaktest12345)",
      osVersion: "26.0.1",
      deviceModel: "iPhone",
      platform: "iOS",
      mlsRuntimeAllowed: false,
      generatedAt: Date(timeIntervalSince1970: 1_765_432_800)
    )
    let vm = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      initialCategory: .account,
      initialNotes: "Private note for @alice.bsky.social with Bearer super_secret_token_abc",
      environment: env,
      supportURLProvider: { URL(string: "https://catbird.blue/support") },
      supportEmailProvider: { "support@catbird.blue" }
    )

    let handoffURL = vm.supportHandoffURL
    #expect(handoffURL != nil)
    let components = handoffURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    let queryMap = Dictionary(
      uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
    )

    #expect(queryMap["category"] == "account")
    #expect(queryMap["platform"] == "iOS")
    #expect(queryMap["os_version"] == "26.0.1")
    #expect(queryMap["app_version"] == "2.4.0 (did:redacted)")
    #expect(Set(queryMap.keys) == Set(["category", "app_version", "platform", "os_version"]))

    let absolute = handoffURL?.absoluteString ?? ""
    #expect(!absolute.contains("leaktest12345"))
    #expect(!absolute.contains("alice.bsky.social"))
    #expect(!absolute.contains("super_secret_token_abc"))
    #expect(!absolute.contains("Private note"))
  }

  @Test("Editing userNotes ten times invokes logLinesProvider once and updates redacted bundle, summary, and mailto URL")
  @MainActor
  func viewModelCachesLogsAcrossRepeatedNotesEdits() async {
    actor InvocationCounter {
      private(set) var count = 0
      func increment() { count += 1 }
    }

    let logCounter = InvocationCounter()
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _ in
        await logCounter.increment()
        return ["[2026-12-11T05:00:00.000Z] [ERROR] [blue.catbird/Auth] TLS handshake failed"]
      },
      mlsDiagnosticsProvider: { nil }
    )

    let vm = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      initialCategory: .account,
      environment: sampleEnvironment(mlsRuntimeAllowed: false),
      builder: builder,
      supportURLProvider: { URL(string: "https://catbird.blue/support") },
      supportEmailProvider: { "support@catbird.blue" },
      notesDebounceDuration: .milliseconds(25)
    )

    vm.rebuildBundle()
    await vm.waitForPendingBuild()
    #expect(await logCounter.count == 1)

    for index in 1...10 {
      vm.userNotes = "Edit \(index) for did:plc:noteuser\(index) Bearer secret_token_\(index)_value"
      vm.scheduleNotesRebuild()
    }

    await vm.waitForPendingBuild()
    #expect(await logCounter.count == 1)

    let bundle = vm.bundle
    #expect(bundle != nil)
    #expect(bundle?.summaryText.contains("Edit 10") == true)
    #expect(bundle?.summaryText.contains("did:redacted") == true)
    #expect(bundle?.summaryText.contains("noteuser10") == false)
    #expect(bundle?.summaryText.contains("secret_token_10_value") == false)
    #expect(bundle?.fullText.contains("Edit 10") == true)
    #expect(bundle?.fullText.contains("TLS handshake failed") == true)
    #expect(bundle?.fullText.contains("noteuser10") == false)

    #expect(vm.summaryText.contains("Edit 10"))
    #expect(!vm.summaryText.contains("noteuser10"))

    let mailtoBody = vm.supportMailtoURL
      .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
      .queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(mailtoBody.contains("Edit 10"))
    #expect(!mailtoBody.contains("noteuser10"))

    // Changing the cache key (logTimeRange) invalidates the cache and re-queries logs.
    vm.logTimeRange = .last24Hours
    vm.rebuildBundle()
    await vm.waitForPendingBuild()
    #expect(await logCounter.count == 2)
  }

  // MARK: - Settings Catalog Indexing Tests

  @Test("SettingsCatalog indexes Report a Problem, Diagnostics, and System Logs")
  func settingsCatalogIndexesDiagnosticsAndSupport() {
    let reportMatches = SettingsCatalog.search("Report a Problem")
    #expect(reportMatches.contains { $0.target.screen == .helpAbout && $0.target.control?.rawValue == "support.reportProblem" })

    let systemLogMatches = SettingsCatalog.search("System Logs")
    #expect(systemLogMatches.contains { $0.target.screen == .systemLogs })

    let diagnosticsMatches = SettingsCatalog.search("Diagnostics")
    #expect(diagnosticsMatches.contains { $0.target.screen == .systemLogs })
    #expect(diagnosticsMatches.contains { $0.target.screen == .helpAbout && $0.target.control?.rawValue == "support.reportProblem" })
  }
}

@Suite("Diagnostic Bundle Security & Log Filtering")
struct DiagnosticBundleSecurityTests {

  private func makeIsolatedRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("DiagnosticBundleSecurityTests-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  @Test("DiagnosticBundleFile writes protected, owner-only, backup-excluded files through SensitiveTempFileStore")
  func diagnosticBundleFileWritesProtectedFile() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let file = DiagnosticBundleFile(
      filename: "catbird-diagnostics-20261211-050000.txt",
      content: "=== Catbird Diagnostic Bundle ===\nStatus: OK"
    )

    let exportedURL = try file.writeProtectedFile(using: store)

    #expect(exportedURL.deletingLastPathComponent().standardizedFileURL == store.directoryURL.standardizedFileURL)
    #expect(exportedURL.lastPathComponent.hasPrefix("catbird-diagnostics-20261211-050000-"))
    #expect(exportedURL.pathExtension == "txt")
    #expect(try String(contentsOf: exportedURL, encoding: .utf8) == file.content)

    let legacyDir = root.appendingPathComponent("CatbirdDiagnostics", isDirectory: true)
    #expect(!FileManager.default.fileExists(atPath: legacyDir.path))

    let attributes = try FileManager.default.attributesOfItem(atPath: exportedURL.path)
    let permissions = try #require(attributes[.posixPermissions] as? Int)
    #expect(permissions == 0o600)

    let resourceValues = try exportedURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(resourceValues.isExcludedFromBackup == true)

    #if os(iOS) && !targetEnvironment(simulator)
    let protection = try #require(attributes[.protectionKey] as? FileProtectionType)
    #expect(protection == .complete)
    #endif
  }

  @Test("SupportDiagnosticsViewModel.cleanupExportedFiles sweeps diagnostic files without touching chat exports")
  @MainActor
  func viewModelCleanupExportedFilesSweepsDiagnosticsOnly() throws {
    let root = try makeIsolatedRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = SensitiveTempFileStore(baseTemporaryDirectory: root)
    let bundleFile = DiagnosticBundleFile(
      filename: "catbird-diagnostics-20261211-050000.txt",
      content: "diagnostics"
    )
    let exportedURL = try bundleFile.writeProtectedFile(using: store)
    let chatExportURL = try store.writeProtectedData(
      Data("chat".utf8),
      prefix: "bluesky-chat-export-2026-01-01",
      fileExtension: "jsonl"
    )

    let viewModel = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      environment: DiagnosticEnvironmentMetadata(
        appVersion: "2.4.0 (412)",
        osVersion: "26.0.1",
        deviceModel: "iPhone",
        platform: "iOS",
        mlsRuntimeAllowed: false
      ),
      tempFileStore: store
    )

    viewModel.cleanupExportedFiles()

    #expect(!FileManager.default.fileExists(atPath: exportedURL.path))
    #expect(FileManager.default.fileExists(atPath: chatExportURL.path))
  }

  @Test("DiagnosticBundleRedactor redacts emails and Bluesky handles while preserving log headers and XRPC hosts")
  func redactorStripsEmailsAndHandlesWithoutCorruptingHeadersOrXRPCHosts() {
    let input = """
    [2026-12-11T05:00:00.000Z] [ERROR] [blue.catbird/Feed] Failed to handle: timeout
    Contact alice.smith+support@example.co.uk or user@bsky.social
    Mentioned @alice.example.com and @bob-2.bsky.social in reply
    Bare handle carol.bsky.social and sub.dave.bsky.social
    {"handle":"eve.custom.dev","actorHandle":"frank.org"}
    handle=grace.example.org user_handle: @heidi.io
    GET https://bsky.social/xrpc/app.bsky.actor.getProfile?actor=ivan.bsky.social
    GET https://api.bsky.social/xrpc/app.bsky.feed.getFeed
    """

    let redacted = DiagnosticBundleRedactor.redact(input)

    #expect(redacted.contains("[blue.catbird/Feed] Failed to handle: timeout"))
    #expect(redacted.contains("https://bsky.social/xrpc/app.bsky.actor.getProfile?actor=[REDACTED_HANDLE]"))
    #expect(redacted.contains("https://api.bsky.social/xrpc/app.bsky.feed.getFeed"))
    #expect(redacted.contains("Contact [REDACTED_EMAIL] or [REDACTED_EMAIL]"))
    #expect(redacted.contains("Mentioned [REDACTED_HANDLE] and [REDACTED_HANDLE] in reply"))
    #expect(redacted.contains("Bare handle [REDACTED_HANDLE] and [REDACTED_HANDLE]"))
    #expect(redacted.contains(#"{"handle":"[REDACTED_HANDLE]","actorHandle":"[REDACTED_HANDLE]"}"#))
    #expect(redacted.contains("handle=[REDACTED_HANDLE] user_handle: [REDACTED_HANDLE]"))
    #expect(!redacted.contains("alice.smith+support@example.co.uk"))
    #expect(!redacted.contains("user@bsky.social"))
    #expect(!redacted.contains("alice.example.com"))
    #expect(!redacted.contains("bob-2.bsky.social"))
    #expect(!redacted.contains("carol.bsky.social"))
    #expect(!redacted.contains("eve.custom.dev"))
    #expect(!redacted.contains("grace.example.org"))
    #expect(!redacted.contains("ivan.bsky.social"))
  }

  @Test("SystemLogService diagnostic log filter includes Catbird subsystems and excludes system noise")
  func systemLogServiceFiltersToCatbirdSubsystems() {
    let defaultPrefixes = SystemLogService.defaultDiagnosticSubsystemPrefixes
    #expect(defaultPrefixes.contains("blue.catbird"))

    let prefixes = ["blue.catbird", "blue.catbird.Catbird"]
    let startDate = Date(timeIntervalSince1970: 1_765_432_800)
    let predicate = SystemLogService.diagnosticLogPredicate(
      startDate: startDate,
      allowedSubsystemPrefixes: prefixes
    )

    let recentDate = startDate.addingTimeInterval(30) as NSDate
    let olderDate = startDate.addingTimeInterval(-30) as NSDate

    #expect(predicate.evaluate(with: ["date": recentDate, "subsystem": "blue.catbird"]))
    #expect(predicate.evaluate(with: ["date": recentDate, "subsystem": "blue.catbird.Catbird"]))
    #expect(predicate.evaluate(with: ["date": recentDate, "subsystem": "blue.catbird.mls"]))
    #expect(!predicate.evaluate(with: ["date": recentDate, "subsystem": "com.apple.UIKit"]))
    #expect(!predicate.evaluate(with: ["date": recentDate, "subsystem": "com.apple.network"]))
    #expect(!predicate.evaluate(with: ["date": olderDate, "subsystem": "blue.catbird"]))

    #expect(SystemLogService.matchesAllowedSubsystem("blue.catbird", allowedPrefixes: prefixes))
    #expect(SystemLogService.matchesAllowedSubsystem("blue.catbird.Feed", allowedPrefixes: prefixes))
    #expect(!SystemLogService.matchesAllowedSubsystem("com.apple.UIKit", allowedPrefixes: prefixes))
    #expect(!SystemLogService.matchesAllowedSubsystem("", allowedPrefixes: prefixes))
  }
}
