import Petrel
import SwiftUI

/// Resolves only the identity and record reference needed for safety actions.
/// Post text, profile descriptions and media are never rendered here.
struct PlatformAgeSafetyToolsView: View {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var input: String
  @State private var target: SafetyTarget?
  @State private var report: SafetyReport?
  @State private var work: Task<Void, Never>?
  @State private var activeWork: ActiveWork?
  @State private var generation = UUID()
  @State private var errorMessage: String?
  @State private var statusNotice: SafetyStatus?
  @State private var confirmingBlock = false
  @State private var blockedDID: String?
  @State private var mutedDID: String?
  @State private var copiedDID: String?
  @State private var copyResetTask: Task<Void, Never>?
  @State private var didAutoLookupInitialTarget = false

  init(initialTarget: String? = nil) {
    _input = State(initialValue: initialTarget ?? "")
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          PlatformAgeSafetyLookupSection(
            input: $input,
            isBusy: work != nil,
            isLookingUp: activeWork == .lookup,
            onLookup: { lookUp() }
          )

          if let target {
            let targetDID = target.did.didString()
            PlatformAgeSafetyIdentityCard(
              did: targetDID,
              hasPostReference: target.post != nil,
              isCopied: copiedDID == targetDID,
              onCopy: { copyDID(targetDID) }
            )

            PlatformAgeSafetyActionsSection(
              hasPostReference: target.post != nil,
              isSelfTarget: targetDID == appState.userDID,
              isMuted: mutedDID == targetDID,
              isBlocked: blockedDID == targetDID,
              isBusy: work != nil,
              isMuting: activeWork == .mute,
              isBlocking: activeWork == .block,
              onReportPost: { presentReport(for: target, post: true) },
              onReportAccount: { presentReport(for: target, post: false) },
              onMute: { performSafetyAction(.mute, target: target) },
              onBlock: { confirmingBlock = true }
            )
          }

          if let errorMessage {
            CatbirdNotice(tone: .danger, message: Text(errorMessage))
          }

          if let statusNotice {
            CatbirdNotice(tone: statusNotice.tone, message: Text(statusNotice.message))
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.lg)
        .catbirdMeasure(.form)
        .catbirdAnimation(MotionIntent.enter, value: target?.did.didString())
        .catbirdAnimation(MotionIntent.enter, value: errorMessage)
        .catbirdAnimation(MotionIntent.enter, value: statusNotice)
      }
      .background(theme.surface(.grouped))
      .navigationTitle("Report or Block")
      .modifier(SafetySheetInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
      }
      .confirmationDialog("Block this account?", isPresented: $confirmingBlock, titleVisibility: .visible) {
        if let target {
          Button("Block Account", role: .destructive) { performSafetyAction(.block, target: target) }
        }
      } message: {
        Text("This uses your account’s existing block controls. You can manage blocks in Moderation Settings.")
      }
      .sheet(item: $report) { request in
        ReportFormView(
          reportingService: ReportingService(client: request.client),
          subject: request.subject,
          contentDescription: request.description,
          expectedAccountDID: request.accountDID
        )
      }
      .onChange(of: input) { _, _ in
        invalidateWork()
        cancelCopyFeedback()
        target = nil
        statusNotice = nil
        errorMessage = nil
      }
      .onChange(of: appStateManager.settingsAccountContextRevision) { _, _ in
        invalidateWork()
        cancelCopyFeedback()
        target = nil
        report = nil
      }
      .onChange(of: sceneContext.isInvalidated) { _, invalidated in
        if invalidated {
          invalidateWork()
          cancelCopyFeedback()
          report = nil
        }
      }
      .task {
        guard !didAutoLookupInitialTarget else { return }
        didAutoLookupInitialTarget = true
        if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          lookUp()
        }
      }
      .onDisappear {
        invalidateWork()
        cancelCopyFeedback()
      }
    }
    .modifier(PlatformAgeSafetyToolsSheetSizingModifier())
  }

  private enum ActiveWork: Equatable { case lookup, mute, block }

  private struct SafetyStatus: Equatable {
    let tone: CatbirdTone
    let message: String
  }

  private struct SafetyTarget {
    let did: DID
    let post: ComAtprotoRepoStrongRef?
  }

  private struct SafetyReport: Identifiable {
    let id = UUID()
    let client: ATProtoClient
    let accountDID: String
    let subject: ComAtprotoModerationCreateReport.InputSubjectUnion
    let description: String
  }

  private struct AccountContext {
    let accountDID: String
    let revision: UInt64
    let registrationID: UUID
    let client: ATProtoClient
  }

  private func captureAccount() -> AccountContext? {
    guard appStateManager.lifecycle.appState === appState,
          appStateManager.lifecycle.isAuthenticated, !appState.isTransitioningAccounts,
          !sceneContext.isInvalidated, sceneContext.accountDID == appState.userDID else { return nil }
    return AccountContext(
      accountDID: appState.userDID,
      revision: appStateManager.settingsAccountContextRevision,
      registrationID: sceneContext.activityRegistrationID,
      client: appState.client)
  }

  private func isCurrent(_ account: AccountContext, generation expected: UUID) -> Bool {
    guard !Task.isCancelled, generation == expected, let current = captureAccount() else { return false }
    return current.accountDID == account.accountDID && current.revision == account.revision
      && current.registrationID == account.registrationID && current.client === account.client
  }

  private func invalidateWork() {
    generation = UUID()
    work?.cancel()
    work = nil
    activeWork = nil
  }

  private func copyDID(_ did: String) {
    PlatformApplication.copyToClipboard(did)
    #if os(iOS)
    PlatformHaptics.light()
    #endif
    copiedDID = did
    copyResetTask?.cancel()
    copyResetTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.8))
      guard !Task.isCancelled else { return }
      if copiedDID == did {
        copiedDID = nil
      }
    }
  }

  private func cancelCopyFeedback() {
    copyResetTask?.cancel()
    copyResetTask = nil
    copiedDID = nil
  }

  private func lookUp() {
    guard work == nil, let account = captureAccount() else { return }
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let requestID = UUID()
    generation = requestID
    activeWork = .lookup
    target = nil
    errorMessage = nil
    statusNotice = nil
    work = Task { @MainActor in
      defer {
        if generation == requestID {
          work = nil
          activeWork = nil
        }
      }
      do {
        let parsed = try Self.parseTarget(text)
        guard isCurrent(account, generation: requestID) else { return }
        let finish = try appState.preferencesManager.beginSettingsAccountIO()
        defer { finish?() }
        let didString: String
        if parsed.actor.hasPrefix("did:") {
          didString = parsed.actor
        } else {
          didString = try await account.client.resolveHandleToDID(handle: parsed.actor)
        }
        guard isCurrent(account, generation: requestID) else { return }
        let did = try DID(didString: didString)
        target = SafetyTarget(did: did, post: nil)
        var postReference: ComAtprotoRepoStrongRef?
        if let recordKey = parsed.recordKey {
          let uri = try ATProtocolURI(uriString: "at://\(didString)/app.bsky.feed.post/\(recordKey)")
          let (code, output) = try await account.client.app.bsky.feed.getPosts(input: .init(uris: [uri]))
          guard isCurrent(account, generation: requestID) else { return }
          if (200..<300).contains(code),
             let post = output?.posts.first(where: { $0.uri == uri && $0.author.did == did }) {
            postReference = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
          } else {
            statusNotice = SafetyStatus(
              tone: .info,
              message: String(
                localized: "This post is unavailable. You can still report, block, or mute its account.",
                comment: "Safety tools status when looked-up post cannot be retrieved."
              )
            )
          }
        }
        target = SafetyTarget(did: did, post: postReference)
      } catch {
        guard isCurrent(account, generation: requestID) else { return }
        errorMessage = target == nil
          ? String(
            localized: "Couldn’t find this account or post. Check the handle or link and try again.",
            comment: "Safety tools error when handle or post link lookup fails."
          )
          : String(
            localized: "Couldn’t load this post. You can still report, block, or mute its account.",
            comment: "Safety tools error when post lookup fails after resolving account."
          )
      }
    }
  }

  private func presentReport(for target: SafetyTarget, post: Bool) {
    guard work == nil, let account = captureAccount() else { return }
    let subject: ComAtprotoModerationCreateReport.InputSubjectUnion
    if post, let reference = target.post {
      subject = .comAtprotoRepoStrongRef(reference)
    } else {
      subject = .comAtprotoAdminDefsRepoRef(ComAtprotoAdminDefs.RepoRef(did: target.did))
    }
    let didString = target.did.didString()
    report = SafetyReport(
      client: account.client, accountDID: account.accountDID, subject: subject,
      description: post
        ? String(localized: "Post by \(didString)", comment: "Safety report subject description for a post — variable is author DID.")
        : String(localized: "Account \(didString)", comment: "Safety report subject description for an account — variable is account DID.")
    )
  }

  private enum SafetyAction { case block, mute }

  private func performSafetyAction(_ action: SafetyAction, target: SafetyTarget) {
    guard work == nil, let account = captureAccount(), target.did.didString() != account.accountDID else { return }
    let requestID = UUID()
    generation = requestID
    activeWork = action == .block ? .block : .mute
    errorMessage = nil
    statusNotice = nil
    work = Task { @MainActor in
      defer {
        if generation == requestID {
          work = nil
          activeWork = nil
        }
      }
      do {
        guard isCurrent(account, generation: requestID) else { return }
        let finish = try appState.preferencesManager.beginSettingsAccountIO()
        defer { finish?() }
        let success: Bool
        switch action {
        case .block: success = try await appState.graphManager.block(did: target.did.didString())
        case .mute: success = try await appState.graphManager.mute(did: target.did.didString())
        }
        guard isCurrent(account, generation: requestID) else { return }
        guard success else { throw PreferencesManagerError.invalidData }
        switch action {
        case .block:
          blockedDID = target.did.didString()
          statusNotice = SafetyStatus(
            tone: .success,
            message: String(
              localized: "Account blocked. Manage blocked accounts in Moderation Settings.",
              comment: "Confirmation status after blocking an account in safety tools."
            )
          )
        case .mute:
          mutedDID = target.did.didString()
          statusNotice = SafetyStatus(
            tone: .success,
            message: String(
              localized: "Account muted. Manage muted accounts in Moderation Settings.",
              comment: "Confirmation status after muting an account in safety tools."
            )
          )
        }
      } catch {
        guard isCurrent(account, generation: requestID) else { return }
        errorMessage = String(localized: "This action could not be completed. Try again.", comment: "Error message when block or mute fails in safety tools.")
      }
    }
  }

  private static func parseTarget(_ text: String) throws -> (actor: String, recordKey: String?) {
    if text.hasPrefix("at://") {
      let uri = try ATProtocolURI(uriString: text)
      guard uri.collection == "app.bsky.feed.post", let key = uri.recordKey else {
        throw PreferencesManagerError.invalidData
      }
      _ = try ATIdentifier(string: uri.authority)
      return (uri.authority, key)
    }
    if text.contains("://") {
      guard let url = URLComponents(string: text), url.scheme?.lowercased() == "https",
            url.host?.lowercased() == "bsky.app", url.user == nil, url.password == nil,
            url.port == nil else { throw PreferencesManagerError.invalidData }
      let path = url.path.split(separator: "/").map(String.init)
      guard (path.count == 2 || path.count == 4), path[0] == "profile",
            path.count == 2 || path[2] == "post" else { throw PreferencesManagerError.invalidData }
      _ = try ATIdentifier(string: path[1])
      return (path[1], path.count == 4 ? path[3] : nil)
    }
    let actor = text.hasPrefix("@") ? String(text.dropFirst()) : text
    _ = try ATIdentifier(string: actor)
    return (actor, nil)
  }
}

private struct PlatformAgeSafetyToolsSheetSizingModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
    content.frame(minWidth: 440, idealWidth: 500, minHeight: 420, idealHeight: 520)
    #else
    content
    #endif
  }
}
