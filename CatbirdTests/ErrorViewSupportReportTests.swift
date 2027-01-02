//
//  ErrorViewSupportReportTests.swift
//  CatbirdTests
//
//  Unit tests for ErrorStateView built-in Report a Problem visibility,
//  DiagnosticProblemCategory inference, and redacted support handoff notes.
//

import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Error view support report handoff")
struct ErrorViewSupportReportTests {
  // MARK: - Category Inference

  @Test("Explicit supportCategory override takes precedence over all inferred signals")
  func explicitCategoryOverrideWins() {
    let request = ErrorSupportSheetRequest.make(
      title: "Couldn’t Load Public Notifications",
      action: "load notifications",
      error: AuthenticationError.sessionExpired,
      serverTarget: .chat,
      supportCategory: .feed
    )

    #expect(request.category == .feed)
    #expect(request.defaultIncludeMLSDiagnostics == false)
  }

  @Test("Bluesky chat server errors keep MLS diagnostics off by default")
  @MainActor
  func blueskyChatServerErrorsKeepMLSDiagnosticsOff() {
    let chatServerRequest = ErrorSupportSheetRequest.make(
      title: "Couldn’t Load Conversation",
      action: "load messages",
      error: Petrel.NetworkError.responseError(statusCode: 500),
      serverTarget: .chat,
      supportCategory: nil
    )
    #expect(chatServerRequest.category == .sync)
    #expect(chatServerRequest.defaultIncludeMLSDiagnostics == false)

    let chatServerVM = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: true,
      initialCategory: chatServerRequest.category,
      defaultIncludeMLSDiagnostics: chatServerRequest.defaultIncludeMLSDiagnostics,
      initialNotes: chatServerRequest.initialNotes
    )
    #expect(chatServerVM.category == .sync)
    #expect(chatServerVM.includeMLSDiagnostics == false)

    let customChatAuthRequest = ErrorSupportSheetRequest.make(
      title: "Couldn’t Load Messages",
      action: nil,
      error: ChatManager.ChatError.customServerUnauthorized,
      serverTarget: .chat,
      supportCategory: nil
    )
    #expect(customChatAuthRequest.category == .account)
    #expect(customChatAuthRequest.defaultIncludeMLSDiagnostics == false)

    let customChatAuthVM = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: true,
      initialCategory: customChatAuthRequest.category,
      defaultIncludeMLSDiagnostics: customChatAuthRequest.defaultIncludeMLSDiagnostics,
      initialNotes: customChatAuthRequest.initialNotes
    )
    #expect(customChatAuthVM.category == .account)
    #expect(customChatAuthVM.includeMLSDiagnostics == false)
  }

  @Test("Bluesky AppView server errors keep MLS diagnostics off by default")
  @MainActor
  func blueskyAppViewServerErrorsKeepMLSDiagnosticsOff() {
    let appViewServerRequest = ErrorSupportSheetRequest.make(
      title: "Something went wrong",
      action: nil,
      error: Petrel.NetworkError.responseError(statusCode: 503),
      serverTarget: .appView,
      supportCategory: nil
    )
    #expect(appViewServerRequest.category == .sync)
    #expect(appViewServerRequest.defaultIncludeMLSDiagnostics == false)

    let appViewServerVM = SupportDiagnosticsViewModel(
      mlsRuntimeAllowed: true,
      initialCategory: appViewServerRequest.category,
      defaultIncludeMLSDiagnostics: appViewServerRequest.defaultIncludeMLSDiagnostics,
      initialNotes: appViewServerRequest.initialNotes
    )
    #expect(appViewServerVM.category == .sync)
    #expect(appViewServerVM.includeMLSDiagnostics == false)
  }

  @Test("Generic message text in multiple languages never opts into encrypted-chat diagnostics")
  @MainActor
  func genericMessageTextAcrossLanguagesNeverEnablesMLSDiagnostics() {
    let localizedTitles = [
      "Couldn’t Load Messages",
      "Messages Not Loaded",
      "Encrypted MLS chat unavailable",
      "No se pudieron cargar los mensajes",
      "Impossible de charger les messages",
      "メッセージを読み込めませんでした",
      "Nachrichten konnten nicht geladen werden"
    ]

    for title in localizedTitles {
      let request = ErrorSupportSheetRequest.make(
        title: title,
        action: nil,
        error: nil,
        serverTarget: nil,
        supportCategory: nil
      )
      #expect(request.category == .general)
      #expect(request.defaultIncludeMLSDiagnostics == false)

      let viewModel = SupportDiagnosticsViewModel(
        mlsRuntimeAllowed: true,
        initialCategory: request.category,
        defaultIncludeMLSDiagnostics: request.defaultIncludeMLSDiagnostics,
        initialNotes: request.initialNotes
      )
      #expect(viewModel.category == .general)
      #expect(viewModel.includeMLSDiagnostics == false)
    }
  }

  @Test("Explicit encrypted-chat context opts in across languages and respects disabled MLS runtime")
  @MainActor
  func explicitEncryptedChatContextAndDisabledMLSRuntime() {
    let localizedTitles: [String?] = [
      "Couldn’t Load Messages",
      "No se pudieron cargar los mensajes",
      "メッセージを読み込めませんでした",
      nil
    ]

    for title in localizedTitles {
      let request = ErrorSupportSheetRequest.make(
        title: title,
        action: nil,
        error: nil,
        serverTarget: nil,
        supportCategory: .encryptedChat
      )
      #expect(request.category == .encryptedChat)
      #expect(request.defaultIncludeMLSDiagnostics == true)

      let enabledVM = SupportDiagnosticsViewModel(
        mlsRuntimeAllowed: true,
        initialCategory: request.category,
        defaultIncludeMLSDiagnostics: request.defaultIncludeMLSDiagnostics,
        initialNotes: request.initialNotes
      )
      #expect(enabledVM.category == .encryptedChat)
      #expect(enabledVM.includeMLSDiagnostics == true)

      let disabledVM = SupportDiagnosticsViewModel(
        mlsRuntimeAllowed: false,
        initialCategory: request.category,
        defaultIncludeMLSDiagnostics: request.defaultIncludeMLSDiagnostics,
        initialNotes: request.initialNotes
      )
      #expect(disabledVM.category == .encryptedChat)
      #expect(disabledVM.includeMLSDiagnostics == false)
    }
  }

  @Test("Sign-in required errors map to account category")
  func signInRequiredMapsToAccount() {
    let authErrors: [Error] = [
      AuthenticationError.sessionExpired,
      Petrel.NetworkError.expiredToken,
      Petrel.NetworkError.responseError(statusCode: 401)
    ]

    for error in authErrors {
      let request = ErrorSupportSheetRequest.make(
        title: "Couldn’t Load Public Notifications",
        action: "load notifications",
        error: error,
        serverTarget: nil,
        supportCategory: nil
      )
      #expect(request.category == .account)
      #expect(request.defaultIncludeMLSDiagnostics == false)
    }
  }

  @Test("Action and title text infer domain categories without enabling MLS diagnostics")
  func actionAndTitleInferDomainCategories() {
    let serverError = Petrel.NetworkError.responseError(statusCode: 503)

    let notificationsRequest = ErrorSupportSheetRequest.make(
      title: "Couldn’t Load Public Notifications",
      action: nil,
      error: serverError,
      serverTarget: nil,
      supportCategory: nil
    )
    #expect(notificationsRequest.category == .notifications)
    #expect(notificationsRequest.defaultIncludeMLSDiagnostics == false)

    let feedRequest = ErrorSupportSheetRequest.make(
      title: nil,
      action: "load feeds",
      error: serverError,
      serverTarget: nil,
      supportCategory: nil
    )
    #expect(feedRequest.category == .feed)
    #expect(feedRequest.defaultIncludeMLSDiagnostics == false)

    let accountRequest = ErrorSupportSheetRequest.make(
      title: "Account Unavailable",
      action: nil,
      error: nil,
      serverTarget: nil,
      supportCategory: nil
    )
    #expect(accountRequest.category == .account)
    #expect(accountRequest.defaultIncludeMLSDiagnostics == false)

    let syncFallback = ErrorSupportSheetRequest.make(
      title: "Something went wrong",
      action: nil,
      error: URLError(.timedOut),
      serverTarget: .appView,
      supportCategory: nil
    )
    #expect(syncFallback.category == .sync)
    #expect(syncFallback.defaultIncludeMLSDiagnostics == false)

    let generalFallback = ErrorSupportSheetRequest.make(
      title: "Something went wrong",
      action: nil,
      error: nil,
      serverTarget: nil,
      supportCategory: nil
    )
    #expect(generalFallback.category == .general)
    #expect(generalFallback.defaultIncludeMLSDiagnostics == false)
  }

  @Test("Word-boundary matching does not misclassify admin as DM or likely as like")
  func keywordMatchingAvoidsFalseSubstringMatches() {
    let adminRequest = ErrorSupportSheetRequest.make(
      title: "Admin settings unavailable",
      action: "verify likely permissions",
      error: nil,
      serverTarget: nil,
      supportCategory: nil
    )
    #expect(adminRequest.category == .general)
    #expect(adminRequest.defaultIncludeMLSDiagnostics == false)
  }
}

@Suite("Error view support report redaction and visibility")
struct ErrorViewSupportReportVisibilityTests {
  // MARK: - Redaction & Structured Notes

  @Test("Initial notes redact sensitive tokens, DIDs, handles, emails, and private text without leaking raw errors")
  func initialNotesRedactSensitiveContextAndOmitRawErrors() {
    struct LeakyRawError: LocalizedError {
      var errorDescription: String? {
        "HTTP 500 InternalServerError com.atproto.sync.getBlob raw_swift_secret_payload"
      }
    }

    let fakeToken = ["oauth", "bearer", "secret", "9988776655"].joined(separator: "_")
    let did = "did:plc:ewvi7nxzyoun6zhxrhs64oiz"
    let request = ErrorSupportSheetRequest.make(
      title: "Couldn’t load @alice.bsky.social (\(did))",
      action: "sync alice@example.com with Authorization: Bearer \(fakeToken) plaintext=meet at midnight",
      error: LeakyRawError(),
      serverTarget: .appView,
      supportCategory: nil
    )

    #expect(!request.initialNotes.contains(did))
    #expect(!request.initialNotes.contains("@alice.bsky.social"))
    #expect(!request.initialNotes.contains("alice@example.com"))
    #expect(!request.initialNotes.contains(fakeToken))
    #expect(!request.initialNotes.contains("meet at midnight"))
    #expect(!request.initialNotes.contains("HTTP 500"))
    #expect(!request.initialNotes.contains("InternalServerError"))
    #expect(!request.initialNotes.contains("com.atproto.sync.getBlob"))
    #expect(!request.initialNotes.contains("raw_swift_secret_payload"))
    #expect(!request.initialNotes.contains("LeakyRawError"))

    #expect(request.initialNotes.contains("did:redacted"))
    #expect(request.initialNotes.contains("[REDACTED_HANDLE]"))
    #expect(request.initialNotes.contains("[REDACTED_EMAIL]"))
    #expect(request.initialNotes.contains("[REDACTED]"))
    #expect(request.initialNotes.contains("Error Kind: Unexpected Error"))
    #expect(request.initialNotes.contains("Server Target: AppView"))
  }

  // MARK: - Visibility Rules

  @Test("Full-screen and overlay error views show Report a Problem except when cancelled or opted out")
  @MainActor
  func fullScreenAndOverlayVisibilityRules() {
    let serverError = Petrel.NetworkError.responseError(statusCode: 503)

    let fullScreenView = ErrorStateView(error: serverError, style: .fullScreen, retryAction: {})
    #expect(fullScreenView.showsSupportReportButton == true)

    let overlayView = ErrorStateView(error: serverError, style: .overlay, retryAction: {})
    #expect(overlayView.showsSupportReportButton == true)

    let deadEndView = ErrorStateView(error: serverError, style: .fullScreen)
    #expect(deadEndView.actionMode == .none)
    #expect(deadEndView.showsSupportReportButton == true)

    let cancelledTaskView = ErrorStateView(error: CancellationError(), style: .fullScreen, retryAction: {})
    #expect(cancelledTaskView.showsSupportReportButton == false)

    let cancelledURLView = ErrorStateView(error: URLError(.cancelled), style: .overlay, retryAction: {})
    #expect(cancelledURLView.showsSupportReportButton == false)

    let optedOutView = ErrorStateView(
      message: "This invite link isn’t valid. Ask for a new one.",
      title: "Invalid Invite Link",
      systemImage: "link.badge.plus",
      style: .overlay,
      allowsSupportReport: false
    )
    #expect(optedOutView.showsSupportReportButton == false)
  }

  @Test("Custom-server authorization errors preserve Report a Problem alongside server recovery actions")
  @MainActor
  func customServerErrorsShowSupportReport() {
    let accountDID = "did:plc:errorstateview-support-test"
    defer { CatbirdOAuthScopes.clearActiveServerAuthorizationContext(for: accountDID) }
    CatbirdOAuthScopes.updateActiveServerAuthorizationContext(
      accountDID: accountDID,
      appViewDID: "did:web:custom.example.org#bsky_appview",
      chatDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
      grantedScopes: Set(CatbirdOAuthScopes.granularSignInScopes)
    )

    let view = ErrorStateView(
      error: Petrel.NetworkError.responseError(statusCode: 401),
      title: "Couldn’t Load Timeline",
      action: "load your timeline",
      serverTarget: .appView,
      style: .fullScreen,
      retryAction: {},
      signInAction: {}
    )

    #expect(view.showsCustomServerRecovery == true)
    #expect(view.showsSupportReportButton == true)

    let request = view.makeSupportSheetRequest()
    #expect(request.category == .account)
    #expect(request.initialNotes.contains("Error Kind: Sign In Required"))
    #expect(request.initialNotes.contains("Server Target: AppView"))
  }

  @Test("Compact error views show Report a Problem only when actionMode is .none or explicitly requested")
  @MainActor
  func compactVisibilityRules() {
    let serverError = Petrel.NetworkError.responseError(statusCode: 500)

    let retryableCompact = ErrorStateView(error: serverError, style: .compact, retryAction: {})
    #expect(retryableCompact.actionMode == .retryOnly)
    #expect(retryableCompact.showsSupportReportButton == false)

    let deadEndCompact = ErrorStateView(error: serverError, style: .compact)
    #expect(deadEndCompact.actionMode == .none)
    #expect(deadEndCompact.showsSupportReportButton == true)

    let explicitCompact = ErrorStateView(
      error: serverError,
      style: .compact,
      allowsSupportReport: true,
      retryAction: {}
    )
    #expect(explicitCompact.showsSupportReportButton == true)

    let optedOutDeadEndCompact = ErrorStateView(
      error: serverError,
      style: .compact,
      allowsSupportReport: false
    )
    #expect(optedOutDeadEndCompact.showsSupportReportButton == false)

    let cancelledCompact = ErrorStateView(error: CancellationError(), style: .compact)
    #expect(cancelledCompact.showsSupportReportButton == false)
  }
}
