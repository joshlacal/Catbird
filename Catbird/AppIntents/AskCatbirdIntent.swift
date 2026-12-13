//
//  AskCatbirdIntent.swift
//  Catbird
//
//  Standalone App Intents for opening Ask Catbird from Shortcuts, Spotlight, and
//  the Share Sheet without altering CatbirdShortcuts' 10-shortcut Siri cap.
//

import AppIntents
import Foundation

/// Pure routing helper for Ask Catbird App Intents so SSRF URL validation,
/// signed-out gating, and `SceneRouteCoordinator` delivery stay unit-testable.
enum AskCatbirdIntentRouter {
  @MainActor
  static func isAppLocked(manager: AppStateManager = .shared) -> Bool {
    if manager.appLock.shouldWithholdContent(for: manager.lifecycle) {
      return true
    }
    return AppLockPreferenceStore.shared.isEnabled()
      && manager.appLock.isLocked
      && manager.lifecycle != .unauthenticated
  }

  @MainActor
  @discardableResult
  static func enqueue(
    prompt: String?,
    attachedURL: URL? = nil,
    accountDID: String?,
    coordinator: SceneRouteCoordinator = .shared,
    isAppLocked: Bool = false
  ) throws -> SceneRouteCoordinator.DeliveryResult {
    guard let accountDID, !accountDID.isEmpty else {
      throw IntentError.notSignedIn
    }

    let validatedURL: URL?
    if let attachedURL {
      do {
        validatedURL = try WebFetchURLPolicy.validate(attachedURL)
      } catch {
        throw IntentError.invalidParameter(
          LocalizedStringResource(
            "Ask Catbird can only open public web links.",
            comment: "Error when Ask Catbird URL App Intent receives a private or unsupported link."
          )
        )
      }
    } else {
      validatedURL = nil
    }

    let trimmedPrompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedPrompt = trimmedPrompt?.isEmpty == false ? trimmedPrompt : nil

    if isAppLocked {
      coordinator.setDeliveryPaused(true)
    }

    let preferredSceneID = coordinator.preferredSceneIDForExternalEvent()
    return coordinator.submit(
      SceneRouteRequest(
        accountDID: accountDID,
        command: .openCopilot(prompt: normalizedPrompt, attachedURL: validatedURL),
        preferredSceneID: preferredSceneID
      )
    )
  }
}

@available(iOS 26.0, macOS 26.0, *)
struct AskCatbirdIntent: AppIntent {
  static var title: LocalizedStringResource = LocalizedStringResource(
    "Ask Catbird",
    comment: "App Intent title for opening Ask Catbird with an optional question."
  )
  static var description = IntentDescription(
    LocalizedStringResource(
      "Open Ask Catbird to explore Bluesky posts, threads, accounts, or feeds.",
      comment: "App Intent description for Ask Catbird."
    )
  )
  static let openAppWhenRun: Bool = true
  static var supportedModes: IntentModes { .foreground }

  @Parameter(
    title: LocalizedStringResource(
      "Question",
      comment: "Optional question parameter for Ask Catbird App Intent."
    ),
    default: nil
  )
  var prompt: String?

  static var parameterSummary: some ParameterSummary {
    Summary("Ask Catbird \(\.$prompt)")
  }

  init() {}

  init(prompt: String?) {
    self.prompt = prompt
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    let manager = AppStateManager.shared
    let isAppLocked = AskCatbirdIntentRouter.isAppLocked(manager: manager)
    let accountDID = manager.lifecycle.userDID ?? (isAppLocked ? IntentAccountResolver.activeDID() : nil)
    try AskCatbirdIntentRouter.enqueue(
      prompt: prompt,
      attachedURL: nil,
      accountDID: accountDID,
      isAppLocked: isAppLocked
    )
    return .result()
  }
}

@available(iOS 26.0, macOS 26.0, *)
struct AskCatbirdAboutURLIntent: AppIntent {
  static var title: LocalizedStringResource = LocalizedStringResource(
    "Ask Catbird About Link",
    comment: "App Intent title for asking Catbird about a public web link."
  )
  static var description = IntentDescription(
    LocalizedStringResource(
      "Open Ask Catbird with a public web link to summarize, check context, or draft a post.",
      comment: "App Intent description for Ask Catbird About Link."
    )
  )
  static let openAppWhenRun: Bool = true
  static var supportedModes: IntentModes { .foreground }

  @Parameter(
    title: LocalizedStringResource(
      "Link",
      comment: "Public web link parameter for Ask Catbird About Link App Intent."
    )
  )
  var url: URL

  @Parameter(
    title: LocalizedStringResource(
      "Question",
      comment: "Optional question parameter for Ask Catbird About Link App Intent."
    ),
    default: nil
  )
  var prompt: String?

  static var parameterSummary: some ParameterSummary {
    Summary("Ask Catbird about \(\.$url)") {
      \.$prompt
    }
  }

  init() {}

  init(url: URL, prompt: String? = nil) {
    self.url = url
    self.prompt = prompt
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    let manager = AppStateManager.shared
    let isAppLocked = AskCatbirdIntentRouter.isAppLocked(manager: manager)
    let accountDID = manager.lifecycle.userDID ?? (isAppLocked ? IntentAccountResolver.activeDID() : nil)
    try AskCatbirdIntentRouter.enqueue(
      prompt: prompt,
      attachedURL: url,
      accountDID: accountDID,
      isAppLocked: isAppLocked
    )
    return .result()
  }
}
