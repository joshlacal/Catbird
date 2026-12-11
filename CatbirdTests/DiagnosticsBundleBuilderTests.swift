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
