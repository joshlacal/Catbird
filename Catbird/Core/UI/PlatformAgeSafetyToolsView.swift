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
  @State private var target: PlatformAgeSafetyTarget?
  @State private var report: PlatformAgeSafetyReport?
  @State private var work: Task<Void, Never>?
  @State private var activeWork: ActiveWork?
  @State private var generation = UUID()
  @State private var errorMessage: String?
  @State private var statusNotice: PlatformAgeSafetyStatus?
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
    .modifier(SafetyToolsSheetSizingModifier())
  }

  private enum ActiveWork: Equatable { case lookup, mute, block }
  private enum SafetyAction { case block, mute }
}

extension PlatformAgeSafetyToolsView {
  private func captureAccount() -> PlatformAgeSafetyAccountContext? {
    guard appStateManager.lifecycle.appState === appState,
      appStateManager.lifecycle.isAuthenticated, !appState.isTransitioningAccounts,
      !sceneContext.isInvalidated, sceneContext.accountDID == appState.userDID
    else { return nil }
    return PlatformAgeSafetyAccountContext(
      accountDID: appState.userDID,
      revision: appStateManager.settingsAccountContextRevision,
      registrationID: sceneContext.activityRegistrationID,
      client: appState.client
    )
  }

  private func isCurrent(_ account: PlatformAgeSafetyAccountContext, generation expected: UUID) -> Bool {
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
      await runLookup(text: text, account: account, requestID: requestID)
    }
  }

  private func runLookup(text: String, account: PlatformAgeSafetyAccountContext, requestID: UUID) async {
    do {
      let parsed = try PlatformAgeSafetyLookup.parseTarget(text)
      guard isCurrent(account, generation: requestID) else { return }
      let finish = try appState.preferencesManager.beginSettingsAccountIO()
      defer { finish?() }
      let did = try await PlatformAgeSafetyLookup.resolveDID(for: parsed.actor, client: account.client)
      guard isCurrent(account, generation: requestID) else { return }
      target = PlatformAgeSafetyTarget(did: did, post: nil)
      guard let recordKey = parsed.recordKey else { return }
      let postReference = try await PlatformAgeSafetyLookup.resolvePostReference(
        did: did,
        recordKey: recordKey,
        client: account.client
      )
      guard isCurrent(account, generation: requestID) else { return }
      if let postReference {
        target = PlatformAgeSafetyTarget(did: did, post: postReference)
      } else {
        statusNotice = PlatformAgeSafetyLookup.unavailablePostNotice
      }
    } catch {
      guard isCurrent(account, generation: requestID) else { return }
      errorMessage = PlatformAgeSafetyLookup.lookupErrorMessage(resolvedAccount: target != nil)
    }
  }

  private func presentReport(for target: PlatformAgeSafetyTarget, post: Bool) {
    guard work == nil, let account = captureAccount() else { return }
    report = PlatformAgeSafetyLookup.makeReport(target: target, post: post, account: account)
  }

  private func performSafetyAction(_ action: SafetyAction, target: PlatformAgeSafetyTarget) {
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
      await runSafetyAction(action, target: target, account: account, requestID: requestID)
    }
  }

  private func runSafetyAction(
    _ action: SafetyAction,
    target: PlatformAgeSafetyTarget,
    account: PlatformAgeSafetyAccountContext,
    requestID: UUID
  ) async {
    do {
      guard isCurrent(account, generation: requestID) else { return }
      let finish = try appState.preferencesManager.beginSettingsAccountIO()
      defer { finish?() }
      let targetDID = target.did.didString()
      let success = try await executeSafetyAction(action, targetDID: targetDID)
      guard isCurrent(account, generation: requestID) else { return }
      guard success else { throw PreferencesManagerError.invalidData }
      recordSafetyActionSuccess(action, targetDID: targetDID)
    } catch {
      guard isCurrent(account, generation: requestID) else { return }
      errorMessage = PlatformAgeSafetyLookup.actionErrorMessage
    }
  }

  private func executeSafetyAction(_ action: SafetyAction, targetDID: String) async throws -> Bool {
    switch action {
    case .block:
      return try await appState.graphManager.block(did: targetDID)
    case .mute:
      return try await appState.graphManager.mute(did: targetDID)
    }
  }

  private func recordSafetyActionSuccess(_ action: SafetyAction, targetDID: String) {
    switch action {
    case .block:
      blockedDID = targetDID
      statusNotice = PlatformAgeSafetyLookup.actionSuccessNotice(blocked: true)
    case .mute:
      mutedDID = targetDID
      statusNotice = PlatformAgeSafetyLookup.actionSuccessNotice(blocked: false)
    }
  }
}

private struct SafetyToolsSheetSizingModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 440, idealWidth: 500, minHeight: 420, idealHeight: 520)
    #else
      content
    #endif
  }
}
