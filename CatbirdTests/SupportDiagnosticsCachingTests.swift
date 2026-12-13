//
//  SupportDiagnosticsCachingTests.swift
//  CatbirdTests
//
//  Swift Testing unit tests verifying redacted user notes in support summaries/mailto,
//  safe metadata-only support handoff URLs, and cached log collection across notes edits.
//

import Foundation
import Testing
@testable import Catbird

@Suite("Support Diagnostics Notes & Caching")
struct SupportDiagnosticsCachingTests {
  private actor InvocationCounter {
    private(set) var count = 0
    func increment() { count += 1 }
  }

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

  @Test("SupportDiagnosticsViewModel includes redacted userNotes in summaryText and supportMailtoURL")
  @MainActor
  func viewModelIncludesRedactedNotesInSummaryAndMailto() {
    let viewModel = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      initialCategory: .account,
      initialNotes: "Sign-in failed for did:plc:signinuser12345 with Authorization: Bearer secret_login_token_999",
      environment: sampleEnvironment(mlsRuntimeAllowed: false),
      supportURLProvider: { URL(string: "https://catbird.blue/support") },
      supportEmailProvider: { "support@catbird.blue" }
    )

    #expect(viewModel.summaryText.contains("Category: Account & Sign In"))
    #expect(viewModel.summaryText.contains("Notes:"))
    #expect(viewModel.summaryText.contains("did:redacted"))
    #expect(!viewModel.summaryText.contains("signinuser12345"))
    #expect(!viewModel.summaryText.contains("secret_login_token_999"))

    let mailtoURL = viewModel.supportMailtoURL
    #expect(mailtoURL?.scheme == "mailto")
    let components = mailtoURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    let body = components?.queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(body.contains("Notes:"))
    #expect(body.contains("did:redacted"))
    #expect(!body.contains("signinuser12345"))
    #expect(!body.contains("secret_login_token_999"))
  }

  @Test("SupportDiagnosticsViewModel builds supportHandoffURL with redacted safe metadata only")
  @MainActor
  func viewModelSupportHandoffURLContainsOnlySafeRedactedMetadata() {
    let environment = DiagnosticEnvironmentMetadata(
      appVersion: "2.4.0 (did:plc:leaktest12345)",
      osVersion: "26.0.1",
      deviceModel: "iPhone",
      platform: "iOS",
      mlsRuntimeAllowed: false,
      generatedAt: Date(timeIntervalSince1970: 1_765_432_800)
    )
    let viewModel = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      initialCategory: .account,
      initialNotes: "Private note for @alice.bsky.social with Bearer super_secret_token_abc",
      environment: environment,
      supportURLProvider: { URL(string: "https://catbird.blue/support") },
      supportEmailProvider: { "support@catbird.blue" }
    )

    let handoffURL = viewModel.supportHandoffURL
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

  @Test("Editing userNotes ten times invokes logLinesProvider once and updates redacted outputs")
  @MainActor
  func viewModelCachesLogsAcrossRepeatedNotesEdits() async {
    let logCounter = InvocationCounter()
    let builder = DiagnosticsBundleBuilder(
      logLinesProvider: { _ in
        await logCounter.increment()
        return ["[2026-12-11T05:00:00.000Z] [ERROR] [blue.catbird/Auth] TLS handshake failed"]
      },
      mlsDiagnosticsProvider: { nil }
    )

    let viewModel = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: false,
      initialCategory: .account,
      environment: sampleEnvironment(mlsRuntimeAllowed: false),
      builder: builder,
      supportURLProvider: { URL(string: "https://catbird.blue/support") },
      supportEmailProvider: { "support@catbird.blue" },
      notesDebounceDuration: .milliseconds(25)
    )

    viewModel.rebuildBundle()
    await viewModel.waitForPendingBuild()
    #expect(await logCounter.count == 1)

    for index in 1...10 {
      viewModel.userNotes = "Edit \(index) for did:plc:noteuser\(index) Bearer secret_token_\(index)_value"
      viewModel.scheduleNotesRebuild()
    }

    await viewModel.waitForPendingBuild()
    #expect(await logCounter.count == 1)

    let bundle = viewModel.bundle
    #expect(bundle != nil)
    #expect(bundle?.summaryText.contains("Edit 10") == true)
    #expect(bundle?.summaryText.contains("did:redacted") == true)
    #expect(bundle?.summaryText.contains("noteuser10") == false)
    #expect(bundle?.summaryText.contains("secret_token_10_value") == false)
    #expect(bundle?.fullText.contains("Edit 10") == true)
    #expect(bundle?.fullText.contains("TLS handshake failed") == true)
    #expect(bundle?.fullText.contains("noteuser10") == false)

    #expect(viewModel.summaryText.contains("Edit 10"))
    #expect(!viewModel.summaryText.contains("noteuser10"))

    let mailtoComponents = viewModel.supportMailtoURL.flatMap {
      URLComponents(url: $0, resolvingAgainstBaseURL: false)
    }
    let mailtoBody = mailtoComponents?.queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(mailtoBody.contains("Edit 10"))
    #expect(!mailtoBody.contains("noteuser10"))

    // Changing the cache key (logTimeRange) invalidates the cache and re-queries logs.
    viewModel.logTimeRange = .last24Hours
    viewModel.rebuildBundle()
    await viewModel.waitForPendingBuild()
    #expect(await logCounter.count == 2)
  }
}
