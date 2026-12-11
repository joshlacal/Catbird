import Foundation
import Testing
@testable import Catbird

@Suite("Diagnostics Bundle Builder & Support Handoff")
struct DiagnosticsBundleBuilderTests {

  private static func sampleEnvironment(mlsRuntimeAllowed: Bool = true) -> DiagnosticsEnvironmentInfo {
    DiagnosticsEnvironmentInfo(
      appVersion: "2.4.0 (420)",
      osVersion: "Version 26.0 (Build 23A123)",
      deviceModel: "iPhone17,1",
      platform: "iOS",
      mlsRuntimeAllowed: mlsRuntimeAllowed,
      generatedAt: Date(timeIntervalSince1970: 1_765_000_000)
    )
  }

  // MARK: - Redaction

  @Test("Redacts AT Protocol DIDs including percent-encoded DIDs in URLs")
  func redactsAccountDIDs() async {
    let syntheticDidKeySuffix = "z6MkTest0000000000000000000000000000000000000000"
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _, _ in
        [
          "[2026-12-11T08:00:00Z] [INFO] [blue.catbird/Sync] Syncing repo did:plc:ewvi7nxzyoun6zhxrhs64oiz",
          "[2026-12-11T08:00:01Z] [INFO] [blue.catbird/Net] GET /xrpc/app.bsky.actor.getProfile?actor=did%3Aplc%3Aabcdef1234567890",
          "[2026-12-11T08:00:02Z] [INFO] [blue.catbird/Auth] Resolved did:web:example.bsky.social and did:key:\(syntheticDidKeySuffix)"
        ]
      },
      mlsDiagnosticsProvider: { "" }
    )

    let bundle = await builder.buildBundle(
      environment: Self.sampleEnvironment(),
      options: DiagnosticsBundleOptions(
        category: .feedAndSync,
        userNotes: "My account did:plc:notesaccount123456 failed to refresh.",
        includeSystemLogs: true,
        includeMLSDiagnostics: false
      )
    )

    #expect(!bundle.text.contains("ewvi7nxzyoun6zhxrhs64oiz"))
    #expect(!bundle.text.contains("abcdef1234567890"))
    #expect(!bundle.text.contains("did:web:example.bsky.social"))
    #expect(!bundle.text.contains(syntheticDidKeySuffix))
    #expect(!bundle.text.contains("notesaccount123456"))
    #expect(bundle.text.contains("did:redacted"))
  }

  @Test("Redacts authorization headers, bearer tokens, DPoP proofs, JWTs, cookies, and private message bodies")
  func redactsTokensHeadersCookiesAndMessages() async {
    let fakeJWT = [
      "eyJhbGciOiJFUzI1NiIsInR5cCI6ImRwb3Arand0In0",
      "eyJzdWIiOiJkaWQ6cGxjOjEyMzQ1NiJ9",
      "signaturePart987654321"
    ].joined(separator: ".")
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _, _ in
        [
          "[2026-12-11T08:00:00Z] [DEBUG] [blue.catbird/Net] Authorization: Bearer superSecretAccessToken12345",
          "[2026-12-11T08:00:01Z] [DEBUG] [blue.catbird/Net] Authorization: DPoP \(fakeJWT)",
          "[2026-12-11T08:00:02Z] [DEBUG] [blue.catbird/Net] Cookie: session_id=abc123xyz; theme=dark",
          "[2026-12-11T08:00:03Z] [DEBUG] [blue.catbird/Auth] refresh_token=\"refresh_secret_999\" accessJwt=\(fakeJWT)",
          "[2026-12-11T08:00:04Z] [DEBUG] [blue.catbird/Chat] Received payload plaintext=\"meet me at noon\" messageBody=\"private chat secret\""
        ]
      },
      mlsDiagnosticsProvider: { "" }
    )

    let bundle = await builder.buildBundle(
      environment: Self.sampleEnvironment(),
      options: DiagnosticsBundleOptions(
        category: .accountAndAuth,
        includeSystemLogs: true,
        includeMLSDiagnostics: false
      )
    )

    #expect(!bundle.text.contains("superSecretAccessToken12345"))
    #expect(!bundle.text.contains("signaturePart987654321"))
    #expect(!bundle.text.contains("abc123xyz"))
    #expect(!bundle.text.contains("refresh_secret_999"))
    #expect(!bundle.text.contains("meet me at noon"))
    #expect(!bundle.text.contains("private chat secret"))
    #expect(bundle.text.contains("[REDACTED]"))
    #expect(bundle.text.contains("[REDACTED_MESSAGE]"))
  }

  // MARK: - Bundle Assembly & Metadata

  @Test("Includes environment metadata header and .txt filename in every bundle")
  func includesEnvironmentMetadataHeader() async {
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _, _ in [] },
      mlsDiagnosticsProvider: { "" }
    )

    let bundle = await builder.buildBundle(
      environment: Self.sampleEnvironment(mlsRuntimeAllowed: false),
      options: DiagnosticsBundleOptions(
        category: .general,
        includeSystemLogs: false,
        includeMLSDiagnostics: false
      )
    )

    #expect(bundle.filename.hasPrefix("catbird-diagnostics-"))
    #expect(bundle.filename.hasSuffix(".txt"))
    #expect(bundle.text.contains("App Version: 2.4.0 (420)"))
    #expect(bundle.text.contains("Platform: iOS"))
    #expect(bundle.text.contains("OS Version: Version 26.0 (Build 23A123)"))
    #expect(bundle.text.contains("Device Model: iPhone17,1"))
    #expect(bundle.text.contains("Encrypted Chat (MLS): Disabled"))
    #expect(bundle.systemLogLineCount == 0)
    #expect(bundle.includedMLSDiagnostics == false)
  }

  @Test("Appends redacted MLS diagnostics only when MLS runtime is allowed and user opts in")
  func mlsDiagnosticsGatingAndRedaction() async {
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _, _ in ["[2026-12-11T08:00:00Z] [INFO] [blue.catbird/App] Started"] },
      mlsDiagnosticsProvider: {
        "sendFailed code=400 StaleCoordinates actor=did:plc:mlsuser123456 token=Bearer mlsSecretToken99"
      }
    )

    // Case 1: MLS allowed + opted in -> included and redacted
    let includedBundle = await builder.buildBundle(
      environment: Self.sampleEnvironment(mlsRuntimeAllowed: true),
      options: DiagnosticsBundleOptions(
        category: .encryptedChat,
        includeSystemLogs: true,
        includeMLSDiagnostics: true
      )
    )
    #expect(includedBundle.includedMLSDiagnostics == true)
    #expect(includedBundle.text.contains("=== Encrypted Chat Diagnostics ==="))
    #expect(includedBundle.text.contains("StaleCoordinates"))
    #expect(!includedBundle.text.contains("mlsuser123456"))
    #expect(!includedBundle.text.contains("mlsSecretToken99"))

    // Case 2: MLS disabled + opted in -> omitted
    let disabledMLSBundle = await builder.buildBundle(
      environment: Self.sampleEnvironment(mlsRuntimeAllowed: false),
      options: DiagnosticsBundleOptions(
        category: .encryptedChat,
        includeSystemLogs: true,
        includeMLSDiagnostics: true
      )
    )
    #expect(disabledMLSBundle.includedMLSDiagnostics == false)
    #expect(!disabledMLSBundle.text.contains("=== Encrypted Chat Diagnostics ==="))
    #expect(!disabledMLSBundle.text.contains("StaleCoordinates"))

    // Case 3: MLS allowed + opted out -> omitted
    let optedOutBundle = await builder.buildBundle(
      environment: Self.sampleEnvironment(mlsRuntimeAllowed: true),
      options: DiagnosticsBundleOptions(
        category: .general,
        includeSystemLogs: true,
        includeMLSDiagnostics: false
      )
    )
    #expect(optedOutBundle.includedMLSDiagnostics == false)
    #expect(!optedOutBundle.text.contains("=== Encrypted Chat Diagnostics ==="))
  }

  // MARK: - ViewModel & Support Handoff

  @Test("SupportDiagnosticsViewModel generates mailto handoff URL and redacted clipboard summary")
  @MainActor
  func viewModelSupportHandoffAndRedaction() {
    let viewModel = SupportDiagnosticsViewModel(
      environmentInfo: Self.sampleEnvironment(mlsRuntimeAllowed: true),
      initialCategory: .feedAndSync,
      defaultIncludeMLSDiagnostics: true,
      builder: DiagnosticsBundleBuilder(
        logLinesProvider: { _, _ in [] },
        mlsDiagnosticsProvider: { "" }
      ),
      supportURLProvider: { URL(string: "https://catbird.blue/support") },
      supportEmailProvider: { "support@catbird.blue" }
    )
    viewModel.userNotes = "Feed error for did:plc:sensitiveuser999 with Bearer secretTokenXYZ"

    #expect(viewModel.supportWebURL == URL(string: "https://catbird.blue/support"))
    #expect(viewModel.supportMailtoURL?.scheme == "mailto")
    #expect(viewModel.supportMailtoURL?.absoluteString.contains("support@catbird.blue") == true)

    let summary = viewModel.redactedClipboardSummary
    #expect(summary.contains("App Version: 2.4.0 (420)"))
    #expect(summary.contains("Category: Feed & Sync"))
    #expect(!summary.contains("sensitiveuser999"))
    #expect(!summary.contains("secretTokenXYZ"))
  }

  // MARK: - SettingsCatalog Indexing

  @Test("SettingsCatalog indexes Report a Problem, Diagnostics, and System Logs for Release builds")
  func settingsCatalogIndexesDiagnosticsAndSupport() {
    let reportMatches = SettingsCatalog.search("Report a Problem")
    #expect(reportMatches.contains { $0.target.screen == .helpAbout && $0.target.control?.rawValue == "support.reportProblem" })

    let systemLogsMatches = SettingsCatalog.search("System Logs")
    #expect(systemLogsMatches.contains { $0.target.screen == .systemLogs })

    let diagnosticsMatches = SettingsCatalog.search("Diagnostics")
    #expect(diagnosticsMatches.contains { $0.target.screen == .systemLogs })
    #expect(diagnosticsMatches.contains { $0.target.screen == .helpAbout && $0.target.control?.rawValue == "support.reportProblem" })
  }
}
