//
//  MLSCleanSlateModels.swift
//  Catbird
//
//  Spaces-only clean-slate UI models, Space blob locator (I14), request gate,
//  compose draft store, moderation report sheet, and block coordinator.
//

import AVFoundation
import CatbirdMLSCore
import CoreGraphics
import Foundation
import ImageIO
import OSLog
import Petrel
import PetrelCatbird
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Space-Scoped Blob Locator (I14)

enum MLSSpaceBlobLocatorError: LocalizedError, Equatable {
  case invalidLocator(String)
  case missingDeviceId
  case unauthorizedSpace
  case invalidEndpoint(String)
  case delegationTokenFailed(Int)
  case serviceAuthFailed(lxm: String, statusCode: Int)
  case credentialExchangeFailed(Int)
  case unexpectedRedirect(Int)
  case responseTooLarge
  case cidMismatch(expected: String, actual: String)

  var errorDescription: String? {
    switch self {
    case .invalidLocator(let value):
      return String(localized: "Invalid Space blob locator: \(value)", comment: "Technical error when an encrypted attachment locator cannot be parsed. %@ is the invalid locator.")
    case .missingDeviceId:
      return String(localized: "Encrypted chat device ID is unavailable", comment: "Error when fetching an encrypted attachment without an active device identifier")
    case .unauthorizedSpace:
      return String(localized: "This encrypted attachment is outside your available chats.")
    case .invalidEndpoint(let value):
      return String(localized: "Invalid encrypted chat relay endpoint: \(value)", comment: "Technical error when the encrypted chat delivery service endpoint URL is invalid")
    case .delegationTokenFailed(let code):
      return String(localized: "Could not authorize Space read (delegation HTTP \(code))", comment: "Error when obtaining a Space delegation token fails. %lld is the HTTP status code.")
    case .serviceAuthFailed(_, let code):
      return String(localized: "Could not authorize encrypted chat relay (HTTP \(code))", comment: "Error when minting service auth for encrypted chat fails. %lld is the HTTP status code.")
    case .credentialExchangeFailed(let code):
      return String(localized: "Could not authorize Space access (HTTP \(code))", comment: "Error when exchanging a Space credential fails. %lld is the HTTP status code.")
    case .unexpectedRedirect(let code):
      return String(localized: "Blocked unexpected redirect (HTTP \(code))", comment: "Error when an encrypted attachment request receives a disallowed HTTP redirect. %lld is the HTTP status code.")
    case .responseTooLarge:
      return String(localized: "Encrypted attachment exceeds maximum allowed size", comment: "Error when a downloaded encrypted attachment exceeds the size cap")
    case .cidMismatch:
      return String(localized: "Encrypted attachment integrity check failed", comment: "Error when a downloaded blob does not match its content-addressed CID")
    }
  }
}

enum MLSSpaceBlobLocator {
  /// Format a Space-scoped blob reference: `"{spaceURI}|{repoDID}|{cid}"`.
  static func makeLocator(spaceURI: String, repoDID: String, cid: String) -> String {
    "\(spaceURI)|\(repoDID)|\(cid)"
  }

  /// Parse either `"{spaceURI}|{repoDID}|{cid}"` or `"at:space/{spaceDID}/{spaceType}/{skey}/{repoDID}#{cid}"`.
  /// Locators come from message payloads, so one written during the Spaces alpha
  /// (`at://{spaceDID}/space/...`) is read leniently and normalized.
  static func parse(_ rawLocator: String) throws -> (space: SpaceRef, repo: DID, cid: CID) {
    let trimmed = LegacySpaceURI.normalized(rawLocator.trimmingCharacters(in: .whitespacesAndNewlines))
    if trimmed.contains("|") {
      let parts = trimmed.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 3 else {
        throw MLSSpaceBlobLocatorError.invalidLocator(rawLocator)
      }
      let space = try SpaceRef(uriString: parts[0])
      let repo = try DID(didString: parts[1])
      let cid = try CID.parse(parts[2])
      return (space, repo, cid)
    }

    if let hashIndex = trimmed.firstIndex(of: "#") {
      let beforeHash = String(trimmed[..<hashIndex])
      let cidPart = String(trimmed[trimmed.index(after: hashIndex)...])
      guard let lastSlash = beforeHash.lastIndex(of: "/") else {
        throw MLSSpaceBlobLocatorError.invalidLocator(rawLocator)
      }
      let spaceURI = String(beforeHash[..<lastSlash])
      let repoPart = String(beforeHash[beforeHash.index(after: lastSlash)...])
      let space = try SpaceRef(uriString: spaceURI)
      let repo = try DID(didString: repoPart)
      let cid = try CID.parse(cidPart)
      return (space, repo, cid)
    }

    throw MLSSpaceBlobLocatorError.invalidLocator(rawLocator)
  }

  /// Resolves the home `mls-ds` `MLSEnvironment` configured for `userDID`.
  static func mlsEnvironment(for userDID: String) -> MLSEnvironment {
    if let serviceDID = CatbirdGatewayConfiguration.current.mlsServiceDID(for: userDID) {
      return .custom(serviceDID: serviceDID)
    }
    return .production
  }

  /// Fetch an encrypted blob referenced by a Space blob locator (`I14`, `D1`).
  ///
  /// Conversation-Space blobs route through `blue.catbird.chat.relaySpaceCredential` +
  /// `blue.catbird.chat.relaySpaceRead` with RFC 9421 Proof-of-Possession so cross-PDS
  /// and cross-user attachments succeed without exposing conversation membership to the PDS.
  /// Personal mailbox blobs read directly from the user's own PDS. Every 2xx response is
  /// verified against the locator's raw blob CID.
  static func fetchEncryptedBlob(
    blobId: String,
    using client: ATProtoClient,
    actorDeviceId: String?,
    coordinator: MLSClientCoordinator?,
    conversationID: String?,
    environment: MLSEnvironment = .production
  ) async throws -> (responseCode: Int, data: Data?) {
    let locator = try parse(blobId)
    guard let coordinator else {
      throw MLSSpaceBlobLocatorError.unauthorizedSpace
    }
    let accountDID = await coordinator.accountDid
    guard accountDID == (try await client.getDid()) else {
      throw MLSSpaceBlobLocatorError.unauthorizedSpace
    }
    let spaceURI = locator.space.uriString()
    if locator.space.spaceType == MLSSpaceBlobFetcher.personalMailboxSpaceType {
      let status = try await coordinator.labyrinthStatus()
      guard LegacySpaceURI.normalized(status.mailboxSpaceUri) == spaceURI,
            locator.repo.didString() == accountDID else {
        throw MLSSpaceBlobLocatorError.unauthorizedSpace
      }
    } else {
      // Match the locally verified Space, including authority and generation, before asking
      // the PDS to mint a token for a locator supplied by a message.
      guard let conversationID,
            locator.space.spaceType == MLSSpaceBlobFetcher.conversationSpaceType,
            !MLSDeletedForMe(accountDID: accountDID).isHidden(conversationID, latestMessageAt: nil)
      else {
        throw MLSSpaceBlobLocatorError.unauthorizedSpace
      }
      var cursor: Int64?
      while true {
        try Task.checkCancellation()
        let page = try await coordinator.listConversations(beforeUpdatedMs: cursor, limit: 500)
        if let conversation = page.first(where: { $0.conversationId == conversationID }) {
          guard let verifiedSpaceURI = conversation.spaceUri,
                LegacySpaceURI.normalized(verifiedSpaceURI) == spaceURI else {
            throw MLSSpaceBlobLocatorError.unauthorizedSpace
          }
          break
        }
        guard page.count == 500, let oldest = page.last else {
          throw MLSSpaceBlobLocatorError.unauthorizedSpace
        }
        cursor = oldest.updatedAtMs
      }
    }
    try Task.checkCancellation()
    return try await MLSSpaceBlobFetcher.shared.fetchEncryptedBlob(
      blobId: blobId,
      using: client,
      authorizedAccountDID: accountDID,
      actorDeviceId: actorDeviceId,
      environment: environment
    )
  }
}

// MARK: - Request Presentation & Acceptance Fence

enum MLSChatRequestPresentation {
  static func groupTitle(_ raw: String?) -> String {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty
    else {
      return String(localized: "Group chat invitation", comment: "Fallback title for an unnamed encrypted group chat invitation")
    }
    return trimmed
  }
}

enum MLSChatRequestAcceptance {
  @MainActor
  static func perform(
    conversationID: String,
    isCurrent: @MainActor () -> Bool,
    accept: @MainActor (String) async throws -> Void,
    didAccept: @MainActor (String) -> Void
  ) async throws {
    guard isCurrent() else { throw CancellationError() }
    try await accept(conversationID)
    guard isCurrent() else { throw CancellationError() }
    didAccept(conversationID)
  }
}

// MARK: - Direct Compose Drafts & Group Invitation Notes

struct MLSDirectComposeDraft: Identifiable, Hashable, Codable, Sendable {
  let id: UUID
  let accountDID: String
  let recipientDID: String
  var recipientHandle: String?
  var recipientDisplayName: String?
  var recipientAvatarURL: URL?
  var text: String
  var submitted: Bool
  var noteAttempted: Bool?
  var updatedAt: Date

  init(
    id: UUID = UUID(),
    accountDID: String,
    recipientDID: String,
    recipientHandle: String? = nil,
    recipientDisplayName: String? = nil,
    recipientAvatarURL: URL? = nil,
    text: String = "",
    submitted: Bool = false,
    noteAttempted: Bool? = nil,
    updatedAt: Date = Date()
  ) {
    self.id = id
    self.accountDID = accountDID
    self.recipientDID = recipientDID
    self.recipientHandle = recipientHandle
    self.recipientDisplayName = recipientDisplayName
    self.recipientAvatarURL = recipientAvatarURL
    self.text = text
    self.submitted = submitted
    self.noteAttempted = noteAttempted
    self.updatedAt = updatedAt
  }
}

enum MLSDirectComposeDraftStore {
  static let didRequestPresentation = Notification.Name("CatbirdMLSDirectComposePresentationRequested")

  enum Failure: LocalizedError {
    case invalidText
    case accountChanged
    case immutableSubmittedDraft

    var errorDescription: String? {
      switch self {
      case .invalidText:
        return String(localized: "Write a non-empty message up to 1,000 characters.", comment: "Validation error for an opening encrypted direct message")
      case .accountChanged:
        return String(localized: "The active account changed.", comment: "Error when the signed-in account changes during compose")
      case .immutableSubmittedDraft:
        return String(localized: "This request has already been submitted.", comment: "Error when attempting to re-submit an already sent encrypted chat request")
      }
    }
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var draftsByKey: [String: MLSDirectComposeDraft] = [:]

  private static func key(accountDID: String, recipientDID: String) -> String {
    "\(accountDID)|\(recipientDID)"
  }

  static func validateText(_ text: String) throws {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 1_000 else {
      throw Failure.invalidText
    }
  }

  static func open(accountDID: String, recipientDID: String) -> MLSDirectComposeDraft {
    lock.lock()
    defer { lock.unlock() }
    let storageKey = key(accountDID: accountDID, recipientDID: recipientDID)
    if let existing = draftsByKey[storageKey] {
      return existing
    }
    let created = MLSDirectComposeDraft(accountDID: accountDID, recipientDID: recipientDID)
    draftsByKey[storageKey] = created
    return created
  }

  static func save(_ draft: MLSDirectComposeDraft) {
    lock.lock()
    defer { lock.unlock() }
    var updated = draft
    updated.updatedAt = Date()
    draftsByKey[key(accountDID: draft.accountDID, recipientDID: draft.recipientDID)] = updated
  }

  static func archive(_ draft: MLSDirectComposeDraft) {
    lock.lock()
    defer { lock.unlock() }
    draftsByKey.removeValue(forKey: key(accountDID: draft.accountDID, recipientDID: draft.recipientDID))
  }

  static func reopenAfterTerminal(_ draft: MLSDirectComposeDraft) -> MLSDirectComposeDraft {
    lock.lock()
    defer { lock.unlock() }
    let reopened = MLSDirectComposeDraft(
      accountDID: draft.accountDID,
      recipientDID: draft.recipientDID,
      recipientHandle: draft.recipientHandle,
      recipientDisplayName: draft.recipientDisplayName,
      recipientAvatarURL: draft.recipientAvatarURL,
      text: draft.text
    )
    draftsByKey[key(accountDID: draft.accountDID, recipientDID: draft.recipientDID)] = reopened
    return reopened
  }

  static func savedInvitationNotes(accountDID: String) -> [MLSDirectComposeDraft] {
    lock.lock()
    defer { lock.unlock() }
    return draftsByKey.values
      .filter { $0.accountDID == accountDID && !$0.text.isEmpty }
      .sorted { $0.updatedAt > $1.updatedAt }
  }

  static func requestPresentation(_ draft: MLSDirectComposeDraft) {
    save(draft)
    NotificationCenter.default.post(name: didRequestPresentation, object: draft)
  }
}

struct MLSGroupInvitationNotes: Identifiable, Hashable, Codable, Sendable {
  let id: String
  let accountDID: String
  let conversationID: String
  let recipients: [String]
  let text: String

  init(
    id: String = UUID().uuidString.lowercased(),
    accountDID: String,
    conversationID: String,
    recipients: [String],
    text: String
  ) {
    self.id = id
    self.accountDID = accountDID
    self.conversationID = conversationID
    self.recipients = recipients
    self.text = text
  }
}

enum MLSGroupInvitationNotesStore {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var notesByID: [String: MLSGroupInvitationNotes] = [:]

  static func save(_ batch: MLSGroupInvitationNotes) {
    lock.lock()
    defer { lock.unlock() }
    notesByID[batch.id] = batch
  }

  static func remove(id: String) {
    lock.lock()
    defer { lock.unlock() }
    notesByID.removeValue(forKey: id)
  }

  static func list(accountDID: String) -> [MLSGroupInvitationNotes] {
    lock.lock()
    defer { lock.unlock() }
    return notesByID.values.filter { $0.accountDID == accountDID }
  }
}

// MARK: - Direct Compose & Group Invitation Views

enum MLSDirectComposeSendGate {
  static func canSend(text: String, capability: MLSChatCapability?, isSubmitting: Bool) -> Bool {
    !isSubmitting
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && capability?.isCapable == true
  }
}

struct MLSDirectComposeView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let draft: MLSDirectComposeDraft
  let onCreated: (String) -> Void

  @State private var messageText: String
  @State private var isSubmitting = false
  @State private var errorMessage: String?
  /// The recipient's encrypted chat answer. This screen is also reached from Siri, shortcuts
  /// and links, so it says plainly when the person cannot be messaged this way yet.
  @State private var recipientCapability: MLSChatCapability?
  @State private var capabilityCheckID = UUID()
  /// Looked up when the draft arrives without a profile (Siri, shortcuts), so the screen
  /// names the person instead of showing their DID.
  @State private var loadedRecipientName: String?

  init(draft: MLSDirectComposeDraft, onCreated: @escaping (String) -> Void) {
    self.draft = draft
    self.onCreated = onCreated
    _messageText = State(initialValue: draft.text)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Recipient") {
          Text(verbatim: recipientName)
            .appFont(AppTextRole.headline)
            .redacted(reason: hasRecipientName ? [] : .placeholder)
        }
        Section("Opening Encrypted Message") {
          TextEditor(text: $messageText)
            .frame(minHeight: 110)
        }
        if let capability = recipientCapability, let notice = ChatFailureMessage.text(for: capability) {
          Section {
            Text(notice)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(.secondary)
            if case .unknown = capability {
              Button("Try again") {
                Task { await checkRecipient(forceRefresh: true) }
              }
              .disabled(isSubmitting)
            } else {
              Text("You can send them a Bluesky DM from New Message.")
                .appFont(AppTextRole.footnote)
                .foregroundStyle(.secondary)
            }
          }
        }
        if let errorMessage {
          Section {
            Text(errorMessage)
              .foregroundStyle(.red)
              .appFont(AppTextRole.footnote)
          }
        }
      }
      .navigationTitle("New Encrypted Chat")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Send") {
            Task { await sendInitialMessage() }
          }
          .disabled(!MLSDirectComposeSendGate.canSend(
            text: messageText, capability: recipientCapability, isSubmitting: isSubmitting))
        }
      }
      .task { await checkRecipient(forceRefresh: false) }
      .task { await loadRecipientName() }
    }
  }

  private var hasRecipientName: Bool {
    draft.recipientDisplayName != nil || draft.recipientHandle != nil || loadedRecipientName != nil
  }

  private var recipientName: String {
    if let name = draft.recipientDisplayName, !name.isEmpty { return name }
    if let handle = draft.recipientHandle { return "@\(handle)" }
    return loadedRecipientName
      ?? String(localized: "Loading name", comment: "Placeholder while the recipient profile loads")
  }

  @MainActor
  private func loadRecipientName() async {
    guard draft.recipientDisplayName == nil, draft.recipientHandle == nil,
          let client = appState.atProtoClient,
          let actor = try? ATIdentifier(string: draft.recipientDID) else { return }
    let response = try? await client.app.bsky.actor.getProfile(
      input: AppBskyActorGetProfile.Parameters(actor: actor))
    guard !Task.isCancelled, let profile = response?.1 else { return }
    let handle = profile.handle.description
    if let displayName = profile.displayName, !displayName.isEmpty {
      loadedRecipientName = displayName
    } else {
      loadedRecipientName = "@\(handle)"
    }
  }

  @MainActor
  private func checkRecipient(forceRefresh: Bool) async {
    let checkID = UUID()
    capabilityCheckID = checkID
    recipientCapability = nil
    let result = await MLSChatCapabilityResolver.shared.capability(
      for: draft.recipientDID, forceRefresh: forceRefresh)
    guard !Task.isCancelled, capabilityCheckID == checkID, draft.accountDID == appState.userDID else { return }
    recipientCapability = result
  }

  @MainActor
  private func sendInitialMessage() async {
    guard MLSDirectComposeSendGate.canSend(
      text: messageText, capability: recipientCapability, isSubmitting: isSubmitting),
      draft.accountDID == appState.userDID else { return }
    let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
    isSubmitting = true
    defer { isSubmitting = false }
    do {
      try MLSDirectComposeDraftStore.validateText(trimmed)
      await checkRecipient(forceRefresh: true)
      guard !Task.isCancelled, draft.accountDID == appState.userDID else { return }
      guard recipientCapability?.isCapable == true else { return }
      guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
        errorMessage = String(localized: "Encrypted chat isn’t ready on this device yet. Try again in a moment.", comment: "Error when the MLS coordinator is not yet ready")
        return
      }
      guard !Task.isCancelled, draft.accountDID == appState.userDID,
            recipientCapability?.isCapable == true else { return }
      let outcome = try await MLSDirectChatStart.start(
        coordinator: coordinator,
        sequencerDID: appState.defaultMLSSequencerDID,
        recipientDID: draft.recipientDID,
        text: trimmed
      )
      if let notice = outcome.delivery.notice {
        // The text was not delivered; keep it in the sheet and say why.
        errorMessage = notice
        return
      }
      MLSDirectComposeDraftStore.archive(draft)
      onCreated(outcome.conversationID)
      dismiss()
    } catch {
      errorMessage = ChatFailureMessage.text(for: error, context: .startEncryptedChat)
    }
  }
}

struct MLSDirectDraftPresentation: ViewModifier {
  @Environment(AppState.self) private var appState
  @State private var presentedDraft: MLSDirectComposeDraft?

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: MLSDirectComposeDraftStore.didRequestPresentation)) { note in
        guard let draft = note.object as? MLSDirectComposeDraft,
              draft.accountDID == appState.userDID else {
          return
        }
        presentedDraft = draft
      }
      .sheet(item: $presentedDraft) { draft in
        MLSDirectComposeView(draft: draft) { conversationID in
          presentedDraft = nil
          appState.navigateToMLSConversation(conversationID)
        }
        .environment(appState)
      }
  }
}

struct MLSGroupInvitationNotesView: View {
  let batch: MLSGroupInvitationNotes
  let onDone: () -> Void

  var body: some View {
    Form {
      Section("Invitation Note") {
        Text(verbatim: batch.text)
      }
      Section("Recipients (\(batch.recipients.count))") {
        ForEach(batch.recipients, id: \.self) { recipient in
          Text(verbatim: recipient)
            .appFont(AppTextRole.footnote).monospaced()
        }
      }
      Section {
        Button("Done") {
          MLSGroupInvitationNotesStore.remove(id: batch.id)
          onDone()
        }
      }
    }
    .navigationTitle("Invitation Notes")
  }
}

// MARK: - Verified Request Conversation Gate

struct MLSRequestConversationGate<Content: View>: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let conversationID: String
  var onAccepted: ((String) -> Void)?
  @ViewBuilder let content: () -> Content

  @State private var pendingRequest: MLSRequestRow?
  @State private var senderModerationWarning: MessageRequestModerationWarning?
  @State private var hasChecked = false
  @State private var isMutating = false
  @State private var errorMessage: String?

  /// What the caller already knows. A conversation known not to be an incoming request is
  /// shown at once; the gate still checks behind it and switches only if a request appears.
  let knownClassification: MLSRequestClassification?

  init(
    conversationID: String,
    knownClassification: MLSRequestClassification? = nil,
    onAccepted: ((String) -> Void)? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.conversationID = conversationID
    self.knownClassification = knownClassification
    self.onAccepted = onAccepted
    self.content = content
  }

  private var classification: MLSRequestClassification {
    knownClassification
      ?? MLSRequestClassificationStore.shared.classification(of: conversationID, accountDID: appState.userDID)
  }

  var body: some View {
    Group {
      if let request = pendingRequest {
        requestGateBody(request)
      } else if hasChecked || classification == .notIncomingRequest {
        content()
      } else {
        ChatDelayedProgress()
      }
    }
    .task(id: "\(appState.userDID):\(conversationID)") {
      await loadPendingRequest()
    }
  }

  @ViewBuilder private var moderationNotice: some View {
    if let warning = senderModerationWarning {
      MessageRequestModerationNotice(warning: warning)
        .padding(.horizontal, Space.xl)
        .accessibilityIdentifier("mlsRequestGate.moderationNotice")
    }
  }

  private func requestGateBody(_ request: MLSRequestRow) -> some View {
    VStack(spacing: 20) {
      Spacer()
      Image(systemName: "lock.shield")
        .font(.system(size: 44))
        .foregroundStyle(.secondary)
      Text("Encrypted Chat Request")
        .appFont(AppTextRole.title3).bold()
      if let previewText = request.previewText {
        Text(verbatim: previewText)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 24)
      } else {
        Text("Wants to start an end-to-end encrypted chat.")
          .multilineTextAlignment(.center)
          .padding(.horizontal, 24)
      }
      moderationNotice
      if let errorMessage {
        Text(errorMessage)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.red)
      }
      Spacer()
      HStack(spacing: 12) {
        Button(role: .destructive) {
          Task { await decline(request) }
        } label: {
          Text("Decline")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.destructive, fullWidth: true))
        .disabled(isMutating)

        Button {
          Task { await accept(request) }
        } label: {
          Text("Accept")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.primary, fullWidth: true))
        .disabled(isMutating)
      }
      .padding()
    }
  }

  @MainActor
  private func loadPendingRequest() async {
    defer { hasChecked = true }
    guard let coordinator = appState.mlsCoordinator else {
      pendingRequest = nil
      return
    }
    let accountDID = appState.userDID
    guard let requests = try? await coordinator.listRequests(consentFilter: "incomingPending"),
          !Task.isCancelled, appState.userDID == accountDID else {
      pendingRequest = nil
      return
    }
    pendingRequest = requests.first {
      $0.conversationId == conversationID || $0.requestId == conversationID
    }
    if pendingRequest == nil {
      MLSRequestClassificationStore.shared.recordNotIncomingRequest(conversationID, accountDID: accountDID)
    } else {
      MLSRequestClassificationStore.shared.recordIncomingRequest(conversationID, accountDID: accountDID)
    }
    await loadSenderWarning(accountDID: accountDID)
  }

  @MainActor
  private func loadSenderWarning(accountDID: String) async {
    senderModerationWarning = nil
    guard let senderDid = pendingRequest?.senderDid, !senderDid.isEmpty, senderDid != accountDID else { return }
    async let profilesTask = appState.mlsProfileEnricher.ensureProfiles(
      for: [senderDid],
      using: appState.client,
      currentUserDID: accountDID
    )
    async let spamLabelsTask = CatbirdSpamLabelHydrator.shared.getSpamLabels(
      dids: [senderDid],
      client: appState.client
    )
    let (profiles, spamLabelsByDID) = await (profilesTask, spamLabelsTask)
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    let profileLabels = profiles[senderDid]?.labels ?? []
    let canonical = MLSProfileEnricher.canonicalDID(senderDid).lowercased()
    let spamLabels = spamLabelsByDID[canonical] ?? []
    senderModerationWarning = MessageRequestPresentation.moderationWarning(
      for: profileLabels + spamLabels,
      senderDID: senderDid,
      prefs: appState.moderationPolicy.prefs
    )
  }

  @MainActor
  private func accept(_ request: MLSRequestRow) async {
    guard let coordinator = appState.mlsCoordinator else { return }
    isMutating = true
    defer { isMutating = false }
    do {
      try await coordinator.acceptDirectRequest(requestId: request.requestId)
      MLSRequestClassificationStore.shared.recordNotIncomingRequest(conversationID, accountDID: appState.userDID)
      pendingRequest = nil
      onAccepted?(conversationID)
    } catch {
      Logger(subsystem: "blue.catbird", category: "MLSRequest")
        .error("Failed to accept encrypted message request: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "accept this message request", comment: "Action phrase when accepting an encrypted message request fails")
      )
    }
  }

  @MainActor
  private func decline(_ request: MLSRequestRow) async {
    guard let coordinator = appState.mlsCoordinator else { return }
    isMutating = true
    defer { isMutating = false }
    do {
      try await coordinator.declineDirectRequest(requestId: request.requestId)
      await MLSImageCache.shared.purge(for: coordinator.accountDid)
      dismiss()
    } catch {
      Logger(subsystem: "blue.catbird", category: "MLSRequest")
        .error("Failed to decline encrypted message request: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "decline this message request", comment: "Action phrase when declining an encrypted message request fails")
      )
    }
  }
}

// MARK: - Block Sheet & Report Spam Sheet

struct BlockChatSenderSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let senderDid: String
  let senderHandle: String?
  let senderDisplayName: String?
  var requestId: String = ""
  var conversationId: String? = nil
  let onBlocked: () -> Void

  @State private var isSubmitting = false
  @State private var leaveConversationToo = true
  @State private var errorMessage: String?

  private var displayTarget: String {
    senderDisplayName ?? senderHandle.map { "@\($0)" } ?? String(localized: "this account", comment: "Fallback noun phrase when blocking an account with no display name or handle")
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if !requestId.isEmpty {
            Text("Block \(displayTarget) and close this encrypted request?")
          } else {
            Text("Block \(displayTarget) on Bluesky? Blocked accounts cannot start new encrypted chats with you.")
            if conversationId != nil {
              Toggle("Also leave this encrypted conversation", isOn: $leaveConversationToo)
            }
          }
        }
        if let errorMessage {
          Section {
            Text(errorMessage)
              .foregroundStyle(.red)
              .appFont(AppTextRole.footnote)
          }
        }
      }
      .navigationTitle("Block Account")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Block", role: .destructive) {
            Task { await performBlock() }
          }
          .disabled(isSubmitting)
        }
      }
    }
  }

  @MainActor
  private func performBlock() async {
    isSubmitting = true
    defer { isSubmitting = false }
    do {
      if let coordinator = appState.mlsCoordinator {
        let blockCoordinator = MLSBlockCoordinator(
          coordinator: coordinator,
          graphManager: appState.graphManager
        )
        try await blockCoordinator.block(did: senderDid)
      } else if !(await appState.graphManager.isBlocking(did: senderDid)) {
        _ = try await appState.graphManager.block(did: senderDid)
      }
      if !requestId.isEmpty {
        try? await appState.mlsCoordinator?.declineDirectRequest(requestId: requestId)
      }
      if let conversationId, leaveConversationToo, let coordinator = appState.mlsCoordinator {
        _ = try await coordinator.leaveConversation(conversationId: conversationId)
        await MLSImageCache.shared.purge(for: coordinator.accountDid)
        await appState.loadMLSConversations()
      }
      onBlocked()
      dismiss()
    } catch {
      Logger(subsystem: "blue.catbird", category: "BlockChatSender")
        .error("Failed to block chat sender: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "block this account", comment: "Action phrase when blocking an encrypted chat sender fails")
      )
    }
  }
}

/// Reports an encrypted chat to Catbird's moderation service (Ozone) through
/// the reporter's PDS. Like Signal, the report names the account, the
/// conversation and, when one was picked, the message by id, plus a reason
/// category. It never carries message text and has no free-text box.
struct MLSReportSpamSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let conversationId: String
  let reportedDid: String
  let reportedDisplayName: String
  /// The reported message, when the report started from a message.
  var messageId: String? = nil
  var apiClient: MLSAPIClient? = nil
  var client: ATProtoClient? = nil

  @State private var isSubmitting = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      ChatReportFormView(
        title: messageId == nil
          ? String(localized: "Report Account", comment: "Navigation title for reporting an encrypted chat participant")
          : String(localized: "Report Message", comment: "Navigation title for reporting an encrypted chat message"),
        subtitle: reportedDisplayName,
        isSubmitting: isSubmitting,
        errorMessage: errorMessage,
        onSubmit: { reason, _ in
          Task { await submitReport(reason: reason) }
        },
        onCancel: { dismiss() },
        showsDetails: false,
        footnote: CatbirdModeration.whatIsShared
      )
    }
  }

  @MainActor
  private func submitReport(reason: ComAtprotoModerationDefs.ReasonType) async {
    guard let serviceDID = CatbirdModeration.serviceDID else {
      errorMessage = CatbirdModeration.notConfigured
      return
    }
    guard let activeClient = apiClient?.client ?? client ?? appState.atProtoClient else {
      errorMessage = String(localized: "Reporting is unavailable while offline.", comment: "Error when submitting a moderation report without a network client")
      return
    }
    isSubmitting = true
    defer { isSubmitting = false }
    do {
      let subject = try CatbirdModeration.chatSubject(
        senderDID: reportedDid, conversationID: conversationId, messageID: messageId
      )
      let sent = try await ReportingService(client: activeClient).submitReport(
        subject: subject,
        reasonType: reason,
        reason: CatbirdModeration.chatReason,
        labelerDid: serviceDID
      )
      guard sent else {
        errorMessage = String(localized: "Couldn’t send the report. Please try again.", comment: "Error message when submitting a chat report fails")
        return
      }
      appState.toastManager.show(ToastItem(message: CatbirdModeration.sent))
      dismiss()
    } catch {
      Logger(subsystem: "blue.catbird", category: "MLSReportSpam")
        .error("Failed to submit encrypted chat report: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "send this report", comment: "Action phrase when submitting an encrypted chat moderation report fails")
      )
    }
  }
}

// MARK: - Block Coordinator

@MainActor
final class MLSBlockCoordinator {
  private let coordinator: MLSClientCoordinator
  private let graphManager: GraphManager
  private let logger = Logger(subsystem: "blue.catbird", category: "MLSBlockCoordinator")

  init(coordinator: MLSClientCoordinator, graphManager: GraphManager) {
    self.coordinator = coordinator
    self.graphManager = graphManager
  }

  func block(did: String) async throws {
    if !(await graphManager.isBlocking(did: did)) {
      _ = try await graphManager.block(did: did)
    }
    if let requests = try? await coordinator.listRequests(consentFilter: "incomingPending") {
      for request in requests where request.senderDid == did {
        try? await coordinator.declineDirectRequest(requestId: request.requestId)
      }
    }
    logger.info("Published ATProto block and reconciled pending MLS requests")
  }

  func unblock(did: String) async throws {
    if await graphManager.isBlocking(did: did) {
      _ = try await graphManager.unblock(did: did)
    }
    logger.info("Removed ATProto block for \(did, privacy: .private)")
  }

  func affectedConversations(for did: String) async -> [MLSConversationModel] {
    guard let rows = try? await coordinator.listConversations(limit: 100) else { return [] }
    return await Self.resolveAffectedConversations(
      for: did,
      selfDID: coordinator.accountDid,
      rows: rows,
      memberCache: coordinator.memberCache,
      fetchMessagesBatch: { ids, limit in
        await coordinator.listMessagesBatch(conversationIds: ids, limit: limit)
      }
    )
  }

  /// Scans `rows` for conversations with recent messages sent by `did`, reusing valid
  /// cached recent senders from `memberCache` and batch-fetching uncached or shallowly
  /// cached conversations concurrently.
  static func resolveAffectedConversations(
    for did: String,
    selfDID: String,
    rows: [MLSConversationRow],
    memberCache: MLSConversationMemberCache,
    fetchMessagesBatch: ([String], UInt32) async -> [String: [MLSMessageRow]]
  ) async -> [MLSConversationModel] {
    memberCache.resetIfNeeded(for: selfDID)
    guard !rows.isEmpty, !Task.isCancelled else { return [] }

    let scanLimit: UInt32 = 50
    let normalizedTarget = MLSConversationMemberCache.normalizedRootDID(did)
    var matchedIDs = Set<String>()
    var rowsToFetch: [MLSConversationRow] = []

    for row in rows {
      let version = MLSConversationMemberCache.RecentSendersVersion(row: row)
      if let cached = memberCache.recentSenders(for: row.conversationId, version: version) {
        if cached.containsSender(did) {
          matchedIDs.insert(row.conversationId)
          continue
        }
        if cached.covers(limit: scanLimit) {
          continue
        }
      }
      rowsToFetch.append(row)
    }

    if !rowsToFetch.isEmpty && !Task.isCancelled {
      let fetchedByID = await fetchMessagesBatch(rowsToFetch.map(\.conversationId), scanLimit)
      if !Task.isCancelled {
        for row in rowsToFetch {
          guard let messages = fetchedByID[row.conversationId] else { continue }
          let senders = messages.map(\.senderDid)
          memberCache.setRecentSenders(
            senders,
            for: row.conversationId,
            version: MLSConversationMemberCache.RecentSendersVersion(row: row),
            coveredLimit: scanLimit,
            isComplete: messages.count < Int(scanLimit)
          )
          if messages.contains(where: {
            MLSConversationMemberCache.normalizedRootDID($0.senderDid) == normalizedTarget
          }) {
            matchedIDs.insert(row.conversationId)
          }
        }
      }
    }

    return rows.compactMap { row in
      matchedIDs.contains(row.conversationId)
        ? MLSConversationModel(row: row, currentUserDID: selfDID)
        : nil
    }
  }
}

// MARK: - UniFFI Row Presentation Helpers

extension MLSConversationRow {
  var groupIdHex: String {
    groupId.hexEncodedString()
  }
}

extension MLSMessageRow {
  var plaintext: String {
    if let payload = try? MLSMessagePayload.decodeFromJSON(Data(plaintextJson.utf8)),
       let text = payload.text
    {
      return text
    }
    return plaintextJson
  }
}

extension MLSRequestRow {
  /// The request's opening message as a person reads it, never its payload JSON.
  var previewText: String? {
    MLSChatPayloadPreview.requestPreviewText(payloadJSON: payloadJson)
  }
}

// MARK: - Encrypted Image Attachment Preparation

enum MLSImagePreparationError: UserFacingLocalizedError, Equatable {
  case invalidImageFormat
  case imageTooLarge

  var errorDescription: String? {
    switch self {
    case .invalidImageFormat:
      return String(localized: "Invalid image format", comment: "Error when selected image data cannot be decoded")
    case .imageTooLarge:
      return String(localized: "Image too large (max 10 MB)", comment: "Error when an image attachment exceeds the 10 MB limit")
    }
  }
}

private struct MLSPhotoPickerTransferable: Transferable {
  let data: Data

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(importedContentType: .image) { data in
      MLSPhotoPickerTransferable(data: data)
    }
    FileRepresentation(importedContentType: .image) { received in
      MLSPhotoPickerTransferable(data: try Data(contentsOf: received.file))
    }
  }
}

@Observable
final class MLSImageSender {
  struct PreparedImage: Sendable, Equatable {
    let data: Data
    let contentType: String
    let width: Int
    let height: Int
  }

  var isUploading = false
  var uploadError: String?
  private(set) var lastPreviewImage: PlatformImage?

  private let client: ATProtoClient
  @ObservationIgnored private weak var coordinator: MLSClientCoordinator?
  private let logger = Logger(subsystem: "blue.catbird", category: "MLSImageSender")

  /// Caps plaintext strictly below 10 MiB so AES-256-GCM overhead (+16 bytes tag)
  /// stays safely underneath any 10 MiB upstream/proxy limit.
  static let maxPlaintextBytes = 10 * 1024 * 1024 - 4096

  init(client: ATProtoClient, coordinator: MLSClientCoordinator? = nil) {
    self.client = client
    self.coordinator = coordinator
  }

  @MainActor
  func processImage(
    from item: PhotosPickerItem,
    convoId: String,
    coordinator overrideCoordinator: MLSClientCoordinator? = nil
  ) async -> MLSImageEmbed? {
    await processImage(convoId: convoId, coordinator: overrideCoordinator) {
      try await Self.loadImageData(from: item)
    }
  }

  /// Image bytes pasted into the composer. They take the same path as a picked
  /// photo: `prepareImageForUpload` strips EXIF/GPS and enforces the size ceiling.
  @MainActor
  func processImage(
    data: Data,
    convoId: String,
    coordinator overrideCoordinator: MLSClientCoordinator? = nil
  ) async -> MLSImageEmbed? {
    await processImage(convoId: convoId, coordinator: overrideCoordinator) { data }
  }

  @MainActor
  private func processImage(
    convoId: String,
    coordinator overrideCoordinator: MLSClientCoordinator?,
    loadData: () async throws -> Data?
  ) async -> MLSImageEmbed? {
    isUploading = true
    uploadError = nil
    lastPreviewImage = nil
    defer { isUploading = false }

    do {
      guard let imageData = try await loadData(), !imageData.isEmpty else {
        uploadError = String(localized: "Could not load image", comment: "Error when loading a selected image attachment fails")
        return nil
      }

      let prepared = try await Task.detached(priority: .userInitiated) {
        try Self.prepareImageForUpload(from: imageData)
      }.value

      let resolvedCoordinator: MLSClientCoordinator?
      if let overrideCoordinator {
        resolvedCoordinator = overrideCoordinator
      } else if let coordinator {
        resolvedCoordinator = coordinator
      } else {
        resolvedCoordinator = AppStateManager.shared.lifecycle.appState?.mlsCoordinator
      }
      guard let activeCoordinator = resolvedCoordinator else {
        uploadError = String(localized: "Encrypted chat coordinator is unavailable", comment: "Error when sending an encrypted attachment without an active MLS coordinator")
        return nil
      }

      let activeDID = activeCoordinator.accountDid
      let cacheRevision = await MLSImageCache.shared.revision(for: activeDID)
      let uploaded = try await activeCoordinator.uploadConversationAttachment(
        conversationId: convoId,
        plaintext: prepared.data,
        mimeType: prepared.contentType
      )
      logger.info(
        "Uploaded Space-encrypted image attachment \(uploaded.locator, privacy: .public) mime=\(uploaded.mimeType, privacy: .public) plaintext=\(prepared.data.count)B ciphertext=\(uploaded.ciphertextSize)B"
      )

      await MLSImageCache.shared.put(
        blobId: uploaded.locator,
        userDID: activeDID,
        imageData: prepared.data,
        expectedRevision: cacheRevision
      )

      lastPreviewImage = Self.makePreviewThumbnail(from: prepared.data, maxPixelSize: 128)

      return MLSImageEmbed(
        blobId: uploaded.locator,
        key: uploaded.symmetricKey,
        iv: uploaded.iv,
        sha256: uploaded.ciphertextSha256.hexEncodedString(),
        contentType: uploaded.mimeType,
        size: Int(clamping: uploaded.ciphertextSize),
        width: prepared.width,
        height: prepared.height,
        altText: nil,
        blurhash: nil
      )
    } catch let prepError as MLSImagePreparationError {
      logger.error("Image preparation error: \(prepError.localizedDescription, privacy: .public)")
      uploadError = UserFacingError.message(for: prepError)
      return nil
    } catch {
      logger.error("Image processing error: \(error.localizedDescription, privacy: .public)")
      uploadError = UserFacingError.message(
        for: error,
        action: String(localized: "send this image", comment: "Action phrase when uploading an encrypted image attachment fails")
      )
      return nil
    }
  }

  private static func loadImageData(from item: PhotosPickerItem) async throws -> Data? {
    if let transferable = try? await item.loadTransferable(type: MLSPhotoPickerTransferable.self),
       !transferable.data.isEmpty
    {
      return transferable.data
    }
    return try await item.loadTransferable(type: Data.self)
  }

  /// Normalizes picked image bytes for cross-platform encrypted MLS attachments:
  /// - Preserves animated/static GIFs when already within `maxBytes`.
  /// - Re-encodes PNGs with orientation baked and EXIF/GPS metadata stripped, downscaling if needed.
  /// - Transcodes HEIC/JPEG/WebP/RAW to universally supported JPEG with orientation baked and
  ///   EXIF/GPS metadata stripped, ensuring plaintext stays strictly `<= maxBytes`.
  static func prepareImageForUpload(
    from rawData: Data,
    maxBytes: Int = maxPlaintextBytes
  ) throws -> PreparedImage {
    guard !rawData.isEmpty,
          let source = CGImageSourceCreateWithData(rawData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          CGImageSourceGetCount(source) > 0
    else {
      throw MLSImagePreparationError.invalidImageFormat
    }

    let detectedType = detectMimeType(from: rawData)

    // Keep GIFs intact (including animated GIFs) when already within the size budget.
    if detectedType == "image/gif", rawData.count <= maxBytes {
      let dims = orientedSourcePixelDimensions(from: source)
      guard dims.width > 0, dims.height > 0 else {
        throw MLSImagePreparationError.invalidImageFormat
      }
      return PreparedImage(
        data: rawData,
        contentType: "image/gif",
        width: dims.width,
        height: dims.height
      )
    }

    guard let baseImage = decodeOrientedCGImage(from: source, maxPixelSize: nil) else {
      throw MLSImagePreparationError.invalidImageFormat
    }

    if detectedType == "image/png" {
      if let pngData = encodeCGImage(baseImage, type: .png), pngData.count <= maxBytes {
        return PreparedImage(
          data: pngData,
          contentType: "image/png",
          width: baseImage.width,
          height: baseImage.height
        )
      }
      if let fitted = fitPNG(source: source, baseMaxEdge: max(baseImage.width, baseImage.height), maxBytes: maxBytes) {
        return fitted
      }
      throw MLSImagePreparationError.imageTooLarge
    }

    if let fitted = fitJPEG(
      source: source,
      baseImage: baseImage,
      maxBytes: maxBytes
    ) {
      return fitted
    }
    throw MLSImagePreparationError.imageTooLarge
  }

  static func makePreviewThumbnail(from data: Data, maxPixelSize: CGFloat = 128) -> PlatformImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let cgImage = decodeOrientedCGImage(from: source, maxPixelSize: Int(maxPixelSize.rounded()))
    else {
      return PlatformImage(data: data)
    }
    return PlatformImage.image(from: cgImage)
  }

  static func detectMimeType(from data: Data) -> String {
    guard data.count >= 12 else { return "image/jpeg" }
    let header = [UInt8](data.prefix(12))
    if header[0] == 0x89, header[1] == 0x50, header[2] == 0x4E, header[3] == 0x47 { return "image/png" }
    if header[0] == 0xFF, header[1] == 0xD8 { return "image/jpeg" }
    if header[0] == 0x47, header[1] == 0x49, header[2] == 0x46 { return "image/gif" }
    if header[4] == 0x66, header[5] == 0x74, header[6] == 0x79, header[7] == 0x70 { return "image/heic" }
    return "image/jpeg"
  }

  private static func orientedSourcePixelDimensions(from source: CGImageSource) -> (width: Int, height: Int) {
    guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let rawWidth = props[kCGImagePropertyPixelWidth] as? Int,
          let rawHeight = props[kCGImagePropertyPixelHeight] as? Int,
          rawWidth > 0, rawHeight > 0
    else {
      return (0, 0)
    }
    let orientation = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
    if (5...8).contains(orientation) {
      return (rawHeight, rawWidth)
    }
    return (rawWidth, rawHeight)
  }

  private static func decodeOrientedCGImage(from source: CGImageSource, maxPixelSize: Int?) -> CGImage? {
    let dims = orientedSourcePixelDimensions(from: source)
    let fallbackMaxEdge = max(dims.width, dims.height)
    let targetMaxEdge = maxPixelSize ?? fallbackMaxEdge
    guard targetMaxEdge > 0 else {
      return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: false,
      kCGImageSourceThumbnailMaxPixelSize: targetMaxEdge
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private static func encodeCGImage(_ cgImage: CGImage, type: UTType, quality: CGFloat? = nil) -> Data? {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      output as CFMutableData,
      type.identifier as CFString,
      1,
      nil
    ) else {
      return nil
    }
    var properties: [CFString: Any] = [:]
    if let quality {
      properties[kCGImageDestinationLossyCompressionQuality] = quality
    }
    CGImageDestinationAddImage(destination, cgImage, properties.isEmpty ? nil : properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return output as Data
  }

  private static func fitPNG(
    source: CGImageSource,
    baseMaxEdge: Int,
    maxBytes: Int
  ) -> PreparedImage? {
    var scale: Double = 0.75
    for _ in 0..<8 {
      let edge = max(Int((Double(baseMaxEdge) * scale).rounded()), 1)
      if let resized = decodeOrientedCGImage(from: source, maxPixelSize: edge),
         let data = encodeCGImage(resized, type: .png),
         data.count <= maxBytes
      {
        return PreparedImage(
          data: data,
          contentType: "image/png",
          width: resized.width,
          height: resized.height
        )
      }
      scale *= 0.75
    }
    return nil
  }

  private static func fitJPEG(
    source: CGImageSource,
    baseImage: CGImage,
    maxBytes: Int
  ) -> PreparedImage? {
    for quality: CGFloat in [0.88, 0.78, 0.62, 0.45] {
      if let data = encodeCGImage(baseImage, type: .jpeg, quality: quality), data.count <= maxBytes {
        return PreparedImage(
          data: data,
          contentType: "image/jpeg",
          width: baseImage.width,
          height: baseImage.height
        )
      }
    }

    let baseMaxEdge = max(baseImage.width, baseImage.height)
    var scale: Double = 0.75
    for _ in 0..<8 {
      let edge = max(Int((Double(baseMaxEdge) * scale).rounded()), 1)
      if let resized = decodeOrientedCGImage(from: source, maxPixelSize: edge) {
        for quality: CGFloat in [0.80, 0.60, 0.45] {
          if let data = encodeCGImage(resized, type: .jpeg, quality: quality), data.count <= maxBytes {
            return PreparedImage(
              data: data,
              contentType: "image/jpeg",
              width: resized.width,
              height: resized.height
            )
          }
        }
      }
      scale *= 0.75
    }
    return nil
  }
}

// MARK: - Encrypted Voice Message Recording & Opus Preparation (FC-09)

@MainActor
@Observable
final class MLSVoiceSender {
  #if os(iOS)
  private(set) var voiceMode: ComposerMode = .compose
  #endif
  private(set) var isRecording = false
  private(set) var voicePreviewURL: URL?
  private(set) var recordingDuration: TimeInterval = 0
  private(set) var isUploading = false
  var voiceError: String?

  @ObservationIgnored private let audioSession: any AudioRecordingSession
  @ObservationIgnored private let requestPermission: @MainActor () async -> Bool
  @ObservationIgnored private let makeRecorder: @MainActor (URL, [String: Any]) throws -> any AudioRecordingDevice
  @ObservationIgnored private let tempFileStore: SensitiveTempFileStore
  @ObservationIgnored private var recorder: (any AudioRecordingDevice)?
  @ObservationIgnored private var recordingSessionOwner: UUID?
  @ObservationIgnored private var pendingStartID: UUID?
  @ObservationIgnored private var startRecordingTask: Task<Void, Never>?
  @ObservationIgnored private var durationTimer: Timer?
  @ObservationIgnored private var recordingStartDate: Date?
  @ObservationIgnored private var activeWavURL: URL?
  @ObservationIgnored private var activePcmURL: URL?
  @ObservationIgnored private var preparedVoice: VoicePrepareResult?
  private let logger = Logger(subsystem: "blue.catbird", category: "MLSVoiceSender")

  private static let sampleRate: Double = 48_000

  init(
    audioSession: any AudioRecordingSession = AudioSessionManager.shared,
    requestPermission: @escaping @MainActor () async -> Bool = { await MLSVoiceSender.requestMicrophonePermission() },
    makeRecorder: @escaping @MainActor (URL, [String: Any]) throws -> any AudioRecordingDevice = {
      try AVAudioRecorder(url: $0, settings: $1)
    },
    tempFileStore: SensitiveTempFileStore = .shared
  ) {
    self.audioSession = audioSession
    self.requestPermission = requestPermission
    self.makeRecorder = makeRecorder
    self.tempFileStore = tempFileStore
  }

  isolated deinit {
    startRecordingTask?.cancel()
    startRecordingTask = nil
    durationTimer?.invalidate()
    durationTimer = nil
    recorder?.stop()
    recorder = nil
    if let owner = recordingSessionOwner {
      recordingSessionOwner = nil
      audioSession.resetAfterRecording(owner: owner)
    }
    tempFileStore.removeFile(at: activeWavURL)
    tempFileStore.removeFile(at: activePcmURL)
    activeWavURL = nil
    activePcmURL = nil
  }

  func startRecording() {
    cancelOrDiscard()
    voiceError = nil
    let startID = UUID()
    pendingStartID = startID
    let session = audioSession
    startRecordingTask = Task { @MainActor [weak self] in
      let permitted: Bool
      do {
        guard let permissionCheck = self?.requestPermission else { return }
        permitted = await permissionCheck()
      }

      let owner = UUID()
      let shouldConfigure: Bool = {
        guard let self, !Task.isCancelled, self.pendingStartID == startID else { return false }
        guard permitted else {
          self.pendingStartID = nil
          self.startRecordingTask = nil
          self.voiceError = String(localized: "Microphone access is required to record voice messages.", comment: "Error when microphone permission is denied for voice messages")
          return false
        }
        self.recordingSessionOwner = owner
        return true
      }()
      guard shouldConfigure else { return }

      do {
        try await session.configureForRecording(owner: owner)
      } catch {
        session.resetAfterRecording(owner: owner)
        if let self {
          if self.recordingSessionOwner == owner {
            self.recordingSessionOwner = nil
          }
          if self.pendingStartID == startID {
            self.pendingStartID = nil
            self.startRecordingTask = nil
          }
          if !Task.isCancelled {
            self.logger.error("Failed to start voice recorder: \(error.localizedDescription)")
            self.voiceError = UserFacingError.message(
              for: error,
              action: String(localized: "start voice recording", comment: "Action phrase when configuring the voice recorder fails")
            )
          }
        }
        return
      }

      guard let self,
            !Task.isCancelled,
            self.pendingStartID == startID,
            self.recordingSessionOwner == owner else {
        session.resetAfterRecording(owner: owner)
        return
      }

      var allocatedWavURL: URL?
      do {
        let wavURL = try self.tempFileStore.makeFileURL(
          prefix: "catbird-mls-voice",
          fileExtension: "wav"
        )
        allocatedWavURL = wavURL
        let settings: [String: Any] = [
          AVFormatIDKey: Int(kAudioFormatLinearPCM),
          AVSampleRateKey: Self.sampleRate,
          AVNumberOfChannelsKey: 1,
          AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsBigEndianKey: false,
          AVLinearPCMIsFloatKey: false,
          AVLinearPCMIsNonInterleaved: false,
        ]
        let newRecorder = try self.makeRecorder(wavURL, settings)
        guard newRecorder.prepareToRecord(), newRecorder.record() else {
          newRecorder.stop()
          self.tempFileStore.removeFile(at: wavURL)
          self.releaseRecordingSession(owner: owner)
          if self.pendingStartID == startID {
            self.pendingStartID = nil
            self.startRecordingTask = nil
          }
          self.voiceError = String(localized: "Couldn't start voice recording.", comment: "Error when audio recorder fails to start")
          return
        }
        self.tempFileStore.protectExistingFile(at: wavURL)
        self.recorder = newRecorder
        self.activeWavURL = wavURL
        self.recordingStartDate = Date()
        self.recordingDuration = 0
        self.pendingStartID = nil
        self.startRecordingTask = nil
        self.isRecording = true
        #if os(iOS)
        self.voiceMode = .recording(locked: false)
        #endif
        self.startDurationTimer()
      } catch {
        self.tempFileStore.removeFile(at: allocatedWavURL)
        self.releaseRecordingSession(owner: owner)
        if self.pendingStartID == startID {
          self.pendingStartID = nil
          self.startRecordingTask = nil
        }
        guard !Task.isCancelled else { return }
        self.logger.error("Failed to start voice recorder: \(error.localizedDescription)")
        self.voiceError = UserFacingError.message(
          for: error,
          action: String(localized: "start voice recording", comment: "Action phrase when starting the voice recorder fails")
        )
      }
    }
  }

  func lockRecording() {
    #if os(iOS)
    if case .recording = voiceMode {
      voiceMode = .recording(locked: true)
    }
    #endif
  }

  func stopRecordingToPreview() async {
    startRecordingTask?.cancel()
    startRecordingTask = nil
    pendingStartID = nil
    stopDurationTimer()
    let elapsed = recordingStartDate.map { Date().timeIntervalSince($0) } ?? recordingDuration
    recorder?.stop()
    recorder = nil
    isRecording = false
    releaseRecordingSession()

    guard let wavURL = activeWavURL else {
      cancelOrDiscard()
      return
    }

    do {
      let pcmURL = try Self.writeRawS16LEPcmFile(fromWavURL: wavURL, store: tempFileStore)
      activePcmURL = pcmURL
      let prepared: VoicePrepareResult
      do {
        prepared = try await MLSClientCoordinator.prepareVoiceMessage(
          pcmPath: pcmURL.path,
          sampleRate: UInt32(Self.sampleRate)
        )
      } catch {
        tempFileStore.removeFile(at: pcmURL)
        if activePcmURL == pcmURL {
          activePcmURL = nil
        }
        throw error
      }
      tempFileStore.removeFile(at: pcmURL)
      if activePcmURL == pcmURL {
        activePcmURL = nil
      }
      preparedVoice = prepared
      voicePreviewURL = wavURL
      let durationSeconds = max(elapsed, Double(prepared.durationMs) / 1_000.0)
      recordingDuration = durationSeconds
      #if os(iOS)
      voiceMode = .preview(duration: durationSeconds, waveform: prepared.waveform)
      #endif
    } catch {
      logger.error("Failed to encode Opus voice preview: \(error.localizedDescription)")
      voiceError = UserFacingError.message(
        for: error,
        action: String(localized: "prepare this voice message", comment: "Action phrase when encoding a recorded voice message fails")
      )
      cancelOrDiscard()
    }
  }

  func cancelOrDiscard() {
    startRecordingTask?.cancel()
    startRecordingTask = nil
    pendingStartID = nil
    stopDurationTimer()
    recorder?.stop()
    recorder = nil
    isRecording = false
    recordingStartDate = nil
    recordingDuration = 0
    preparedVoice = nil
    voicePreviewURL = nil
    #if os(iOS)
    voiceMode = .compose
    #endif
    releaseRecordingSession()
    tempFileStore.removeFile(at: activeWavURL)
    tempFileStore.removeFile(at: activePcmURL)
    activeWavURL = nil
    activePcmURL = nil
  }

  private func releaseRecordingSession(owner specificOwner: UUID? = nil) {
    if let specificOwner {
      if recordingSessionOwner == specificOwner {
        recordingSessionOwner = nil
      }
      audioSession.resetAfterRecording(owner: specificOwner)
    } else if let activeOwner = recordingSessionOwner {
      recordingSessionOwner = nil
      audioSession.resetAfterRecording(owner: activeOwner)
    }
  }

  func sendPreview(
    convoId: String,
    coordinator: MLSClientCoordinator?
  ) async -> MLSAudioEmbed? {
    let resolvedCoordinator = coordinator ?? AppStateManager.shared.lifecycle.appState?.mlsCoordinator
    guard let activeCoordinator = resolvedCoordinator else {
      voiceError = String(localized: "Encrypted chat coordinator is unavailable.", comment: "Error when sending a voice message without an active MLS coordinator")
      return nil
    }
    guard let prepared = preparedVoice else {
      voiceError = String(localized: "No recorded voice message to send.", comment: "Error when attempting to send a voice message with no prepared recording")
      return nil
    }

    isUploading = true
    voiceError = nil
    defer { isUploading = false }

    do {
      let uploaded = try await activeCoordinator.uploadConversationAttachment(
        conversationId: convoId,
        plaintext: prepared.opusData,
        mimeType: "audio/ogg; codecs=opus"
      )
      let embed = MLSAudioEmbed(
        blobId: uploaded.locator,
        key: uploaded.symmetricKey,
        iv: uploaded.iv,
        sha256: uploaded.ciphertextSha256.hexEncodedString(),
        contentType: uploaded.mimeType,
        size: uploaded.ciphertextSize,
        durationMs: prepared.durationMs,
        waveform: prepared.waveform,
        transcript: nil
      )
      cancelOrDiscard()
      return embed
    } catch {
      logger.error("Voice upload failed: \(error.localizedDescription)")
      voiceError = UserFacingError.message(
        for: error,
        action: String(localized: "upload this voice message", comment: "Action phrase when uploading an encrypted voice message fails")
      )
      return nil
    }
  }

  nonisolated static func extractRawPcmBytes(fromWavData wavData: Data) -> Data {
    // Standard RIFF/WAVE header starts with "RIFF" <size:u32> "WAVE", followed by subchunks.
    if wavData.count > 12,
       String(data: wavData.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
       String(data: wavData.subdata(in: 8..<12), encoding: .ascii) == "WAVE"
    {
      var offset = 12
      while offset + 8 <= wavData.count {
        let chunkID = String(data: wavData.subdata(in: offset..<(offset + 4)), encoding: .ascii)
        let chunkSize = wavData.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes { raw -> Int in
          Int(raw.loadUnaligned(as: UInt32.self).littleEndian)
        }
        let payloadStart = offset + 8
        let payloadEnd = min(wavData.count, payloadStart + max(0, chunkSize))
        if chunkID == "data" {
          return wavData.subdata(in: payloadStart..<payloadEnd)
        }
        let paddedAdvance = chunkSize + (chunkSize % 2)
        guard paddedAdvance >= 0, payloadStart + paddedAdvance <= wavData.count else { break }
        offset = payloadStart + paddedAdvance
      }
    }
    return wavData
  }

  nonisolated private static func writeRawS16LEPcmFile(
    fromWavURL wavURL: URL,
    store: SensitiveTempFileStore
  ) throws -> URL {
    let wavData = try Data(contentsOf: wavURL)
    let rawPcm = extractRawPcmBytes(fromWavData: wavData)
    return try store.writeProtectedData(
      rawPcm,
      prefix: "catbird-mls-voice",
      fileExtension: "pcm"
    )
  }

  private func startDurationTimer() {
    stopDurationTimer()
    durationTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, let start = self.recordingStartDate else { return }
        self.recordingDuration = Date().timeIntervalSince(start)
      }
    }
  }

  private func stopDurationTimer() {
    durationTimer?.invalidate()
    durationTimer = nil
  }

  private static func requestMicrophonePermission() async -> Bool {
    switch AVAudioApplication.shared.recordPermission {
    case .granted:
      return true
    case .denied:
      return false
    case .undetermined:
      return await AVAudioApplication.requestRecordPermission()
    @unknown default:
      return false
    }
  }
}

// MARK: - Pending Group Creation Recovery Banner (P1-1)

struct MLSPendingGroupCreationBanner: View {
  let status: PendingGroupCreationStatus
  var isBusy: Bool = false
  let onRetry: () -> Void
  let onCancel: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var copy: GroupSetupCopy {
    ChatFailureMessage.groupSetupCopy(for: status)
  }

  /// The chat server's last refusal of this setup, recorded by the chat library
  /// (`"<status> <code>"`, or `"transport"` when the request never got an answer).
  private var serverAnswer: String? {
    guard let refusal = status.lastServerRefusal?.trimmingCharacters(in: .whitespacesAndNewlines),
          !refusal.isEmpty else { return nil }
    if refusal == "transport" {
      return String(localized: "no answer (couldn't connect)", comment: "Shown when the chat server never answered a group setup request")
    }
    return refusal
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Label(copy.title, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(catbirdTheme.semantic(.warning))
      Text(copy.message)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
      if let detail = copy.technicalDetail {
        DisclosureGroup("Details for Support") {
          Text(verbatim: detail)
            .appFont(AppTextRole.caption2.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .accessibilityIdentifier("mls-pending-group-details")
      }
      if let answer = serverAnswer {
        Text("Chat server's last answer: \(answer)", comment: "Last refusal from the chat server for a stuck group setup. %@ is a status such as 403 Forbidden.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .accessibilityIdentifier("mls-pending-group-server-answer")
      }
      HStack(spacing: Space.md) {
        Button {
          self.onRetry()
        } label: {
          Label("Retry Setup", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.catbird(.primary, size: .sm))
        .disabled(isBusy)
        .accessibilityIdentifier("mls-pending-group-retry")

        Button(role: .destructive) {
          self.onCancel()
        } label: {
          Text("Cancel Group")
        }
        .buttonStyle(.catbird(.destructive, size: .sm))
        .disabled(isBusy)
        .accessibilityIdentifier("mls-pending-group-cancel")
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(.warning))
    .accessibilityIdentifier("mls-pending-group-banner")
  }
}

// MARK: - Shared Participant & Group Configuration UI Components

struct MLSOptionalGroupIntroductionSection: View {
  @Binding var text: String

  var body: some View {
    Section {
      TextField("Optional invitation note", text: $text, axis: .vertical)
        .lineLimit(3...6)
      if text.utf8.count > 16_384 {
        Text("Use at most 16 KiB of text.")
          .foregroundStyle(.red)
      }
    } header: {
      Text("Separate encrypted introductions")
    } footer: {
      Text("The group is created first. You can then review and send this note separately to each selected invitee. Accepting a note never accepts the group invitation.")
    }
  }
}

struct ParticipantRow: View {
  let participant: MLSParticipantViewModel
  let isSelected: Bool
  var isMLSAvailable: Bool = true
  var showsEncryptionBadge: Bool = true
  var unavailableLabel: String = String(localized: "Not available", comment: "Badge label when a contact cannot be added to an encrypted chat")
  let onTap: () -> Void

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: Space.md) {
        ZStack(alignment: .bottomTrailing) {
          AsyncProfileImage(
            url: participant.avatarURL,
            displayName: participant.displayName,
            handle: participant.handle,
            size: AvatarSize.md,
            did: participant.id
          )

          if showsEncryptionBadge && isMLSAvailable {
            Image(systemName: "lock.shield.fill")
              .font(.system(size: 12))
              .foregroundColor(.green)
              .background(
                Circle()
                  #if os(iOS)
                  .fill(Color(.systemBackground))
                  #else
                  .fill(Color(nsColor: .windowBackgroundColor))
                  #endif
                  .frame(width: 16, height: 16)
              )
              .offset(x: 2, y: 2)
          }
        }

        VStack(alignment: .leading, spacing: 4) {
          if let displayName = participant.displayName {
            Text(displayName)
              .appFont(AppTextRole.callout)
              .foregroundColor(.primary)
              .lineLimit(1)
          }

          HStack(spacing: 4) {
            Text(verbatim: "@\(participant.handle)")
              .appFont(AppTextRole.caption)
              .foregroundColor(.secondary)
              .lineLimit(1)

            if !isMLSAvailable {
              Text("• \(unavailableLabel)", comment: "Inline unavailability badge next to a contact handle. %@ is the unavailability reason.")
                .appFont(AppTextRole.caption)
                .foregroundColor(.orange)
            }
          }
        }

        Spacer()

        if isMLSAvailable {
          Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 24))
            .foregroundColor(isSelected ? .accentColor : .secondary.opacity(0.3))
            .animation(.spring(response: 0.3), value: isSelected)
        } else {
          Image(systemName: "xmark.circle")
            .font(.system(size: 24))
            .foregroundColor(.secondary.opacity(0.3))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

struct ParticipantChip: View {
  let participant: MLSParticipantViewModel
  let onRemove: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.xs) {
      AsyncProfileImage(
        url: participant.avatarURL,
        displayName: participant.displayName,
        handle: participant.handle,
        size: AvatarSize.xs,
        did: participant.id
      )

      Text(participant.displayName ?? participant.handle)
        .appFont(AppTextRole.caption)
        .lineLimit(1)

      CatbirdIconButton(
        systemImage: "xmark.circle.fill",
        label: Text(
          "Remove \(participant.displayName ?? participant.handle)",
          comment: "Accessibility label to remove a selected participant chip"
        ),
        size: .sm,
        style: .quiet,
        action: onRemove
      )
    }
    .padding(.leading, Space.sm)
    .padding(.trailing, Space.xs)
    .background(theme.surface(.card))
    .catbirdClipCapsule()
  }
}

struct SelectedParticipantsSummaryList: View {
  let participants: [MLSParticipantViewModel]

  var body: some View {
    if participants.isEmpty {
      Text("No participants selected")
        .appFont(AppTextRole.caption)
        .foregroundColor(.secondary)
    } else {
      VStack(alignment: .leading, spacing: Space.sm) {
        ForEach(participants, id: \.id) { participant in
          HStack(spacing: Space.md) {
            AsyncProfileImage(
              url: participant.avatarURL,
              displayName: participant.displayName,
              handle: participant.handle,
              size: AvatarSize.sm,
              did: participant.id
            )

            VStack(alignment: .leading, spacing: 2) {
              Text(participant.displayName ?? participant.handle)
                .appFont(AppTextRole.callout)
                .foregroundColor(.primary)
                .lineLimit(1)
              Text(verbatim: "@\(participant.handle)")
                .appFont(AppTextRole.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            }
            Spacer()
          }
        }
      }
    }
  }
}

struct EmptyStateRow: View {
  let icon: String
  let message: String

  var body: some View {
    HStack {
      Spacer()
      VStack(spacing: Space.sm) {
        Image(systemName: icon)
          .font(.system(size: 32))
          .foregroundColor(.secondary.opacity(0.5))
        Text(message)
          .appFont(AppTextRole.callout)
          .foregroundColor(.secondary)
          .multilineTextAlignment(.center)
      }
      .padding(.vertical, 32)
      Spacer()
    }
  }
}
