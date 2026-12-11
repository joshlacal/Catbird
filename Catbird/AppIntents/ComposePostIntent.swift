//
//  ComposePostIntent.swift
//  Catbird
//
//  "Draft Post" intent: stashes a composer draft in the shared app-group slot
//  drained by IncomingSharedDraftHandler (launch + scene-active), so the draft
//  survives even when the app process isn't running when the intent executes.
//  Publishing happens in CreatePostIntent; this one only prepares the composer.
//

import AppIntents
import Foundation

/// Writes a composer draft into the app-group handoff slot shared with the
/// share extension. Kept as a standalone helper so the encode/store contract
/// with `IncomingSharedDraftHandler.importIfAvailable()` is unit-testable.
enum ComposeDraftStasher {
  static let draftKey = "incoming_shared_draft"

  struct Envelope: Codable, Equatable {
    let accountDID: String
    let draft: PostComposerDraft
  }

  static func stash(
    _ draft: PostComposerDraft,
    accountDID: String,
    defaults: UserDefaults
  ) throws {
    let trimmedDID = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty else {
      throw IntentError.notSignedIn
    }
    let envelope = Envelope(accountDID: trimmedDID, draft: draft)
    let data = try JSONEncoder().encode(envelope)
    defaults.set(data, forKey: draftKey)
  }
}

@available(iOS 18.0, *)
struct ComposePostIntent: AppIntent {
  static var title: LocalizedStringResource = LocalizedStringResource(
    "Draft Post",
    comment: "App Intent title for saving a post draft to open in Catbird's composer."
  )
  static var description = IntentDescription(
    LocalizedStringResource(
      "Save a Bluesky post draft with optional text and URL. The draft opens in the composer in Catbird.",
      comment: "App Intent description for Draft Post."
    )
  )
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

  @Parameter(
    title: LocalizedStringResource(
      "Text",
      comment: "Parameter title for the body text of a drafted Bluesky post."
    )
  )
  var text: String?

  @Parameter(
    title: LocalizedStringResource(
      "URL",
      comment: "Parameter title for an optional link attached to a drafted Bluesky post."
    ),
    default: nil
  )
  var url: URL?

  static var parameterSummary: some ParameterSummary {
    Summary("Draft post \(\.$text)") {
      \.$url
    }
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    guard let rawDID = IntentAccountResolver.activeDID()?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !rawDID.isEmpty else {
      throw IntentError.notSignedIn
    }
    let accountDID = rawDID

    var combined = text ?? ""
    if let u = url { combined += (combined.isEmpty ? "" : " ") + u.absoluteString }

    let draft = PostComposerDraft(
      postText: combined,
      mediaItems: [],
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [],
      selectedLabels: [],
      outlineTags: [],
      threadEntries: [],
      isThreadMode: false,
      currentThreadIndex: 0,
      parentPostURI: nil,
      quotedPostURI: nil
    )

    guard let defaults = IntentAccountResolver.store else {
      throw IntentError.serviceUnavailable(
        LocalizedStringResource(
          "Catbird's shared storage is unavailable.",
          comment: "Error spoken by Siri or shown in Shortcuts when the App Group UserDefaults container cannot be accessed."
        )
      )
    }
    try ComposeDraftStasher.stash(draft, accountDID: accountDID, defaults: defaults)

    // If the app process is already alive on the same account, drain the slot now
    // so the draft reaches the composer without waiting for the next launch/foreground.
    await MainActor.run {
      if AppStateManager.shared.lifecycle.appState?.userDID == accountDID {
        IncomingSharedDraftHandler.importIfAvailable()
      }
    }

    return .result(
      dialog: IntentDialog(
        LocalizedStringResource(
          "Draft saved. Open Catbird to continue composing.",
          comment: "Confirmation spoken by Siri or shown in Shortcuts after saving a post draft."
        )
      )
    )
  }
}

