import CatbirdMLSCore
import SwiftUI

// MARK: - Chat Checkup View

/// One screen that checks encrypted chat on this device from the top down, fixes what it can
/// by itself, and stops at the first problem only the person can fix, with the button that
/// fixes it.
struct ChatCheckupView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var model = ChatCheckupModel()
  @State private var presentedSheet: Sheet?
  @State private var resetPrompt: ResetLocalChatIdentityPrompt?
  @State private var signOutPreflight = SignOutPreflightCoordinator()

  /// A screen a problem's button opens. Checkup runs again when it closes.
  enum Sheet: String, Identifiable {
    case restore
    case backup
    case devices
    var id: String { rawValue }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        summaryCard
        if let failure = model.actionFailure {
          let title: Text? = model.actionFailureIsDeviceLimit
            ? Text(String(localized: "Review Devices", comment: "Chat Checkup action on device limit")) : nil
          let action: (() -> Void)? = model.actionFailureIsDeviceLimit ? { presentedSheet = .devices } : nil
          CatbirdNotice(tone: .danger, message: Text(failure), actionTitle: title, action: action)
            .accessibilityIdentifier("chat-checkup-action-failure")
        }
        VStack(alignment: .leading, spacing: Space.sm) {
          ForEach(entries) { entry in
            ChatCheckupRow(
              entry: entry,
              isCurrent: model.currentItem == entry.item,
              isBusy: model.isActing || model.phase == .running,
              perform: perform
            )
          }
        }
        Button(ChatCheckupAction.checkAgain.title) {
          perform(.checkAgain)
        }
        .buttonStyle(.catbird(.tonal, fullWidth: true, isLoading: model.phase == .running))
        .disabled(model.isActing || model.phase == .running)
        .accessibilityIdentifier("chat-checkup-check-again")
      }
      .padding(Space.screenMargin)
      .catbirdMeasure(.form)
    }
    .background(catbirdTheme.surface(.grouped))
    .navigationTitle(String(localized: "Chat Checkup", comment: "Chat Checkup screen title"))
    .modifier(InlineTitleModifier())
    .task {
      if model.phase == .idle {
        await model.run(appState: appState)
      }
    }
    .sheet(item: $presentedSheet, onDismiss: {
      Task { @MainActor in await model.run(appState: appState) }
    }) { sheet in
      Group {
        switch sheet {
        case .restore:
          CheckupRestoreBackupHost(
            coordinator: appState.mlsCoordinator,
            currentDeviceId: appState.resolvedMLSDeviceID()
          )
          .id(appState.mlsCoordinator?.accountDidHash)
        case .backup:
          NavigationStack {
            LabyrinthSettingsAndRestoreView(
              coordinator: appState.mlsCoordinator,
              currentDeviceId: appState.resolvedMLSDeviceID()
            )
            .id(appState.mlsCoordinator?.accountDidHash)
            .catbirdSheetToolbar(cancelTitle: "Done", onCancel: {
              presentedSheet = nil
            })
          }
          .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
        case .devices:
          NavigationStack {
            DeviceManagementView()
              .catbirdSheetToolbar(cancelTitle: "Done", onCancel: {
                presentedSheet = nil
              })
          }
          .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
        }
      }
      .environment(appState)
    }
    .resetLocalChatIdentityConfirmation($resetPrompt) { discardingUnsavedRecoveryMaterial in
      await model.resetThisDevice(
        appState: appState,
        discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
      )
    }
    .signOutPreflight(coordinator: signOutPreflight)
    .accessibilityIdentifier("chat-checkup")
  }

  /// The report's entries, or every item waiting its turn before the first run finishes.
  private var entries: [ChatCheckupEntry] {
    model.report?.entries
      ?? ChatCheckupItem.allCases.map { ChatCheckupEntry(item: $0, result: .notChecked) }
  }

  // MARK: Summary

  @ViewBuilder
  private var summaryCard: some View {
    let tone = summaryTone
    VStack(alignment: .leading, spacing: Space.sm) {
      Label {
        Text(summaryHeadline)
          .appFont(AppTextRole.headline)
      } icon: {
        Image(systemName: summarySymbol)
          .foregroundStyle(catbirdTheme.semantic(tone))
      }
      Text(summaryMessage)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("chat-checkup-summary")
  }

  private var isFirstRun: Bool { model.report == nil }

  private var summaryHeadline: String {
    if model.phase == .running, isFirstRun || model.isActing {
      return String(localized: "Checking encrypted chat…", comment: "Chat Checkup headline while it runs")
    }
    if model.phase == .running {
      return String(localized: "Checking again…", comment: "Chat Checkup headline while it runs again")
    }
    return model.report?.headline
      ?? String(localized: "Checking encrypted chat…", comment: "Chat Checkup headline while it runs")
  }

  private var summaryMessage: String {
    if model.phase == .running {
      if let item = model.currentItem {
        return String(localized: "Looking at \(item.title.lowercased()).", comment: "Chat Checkup progress line")
      }
      return String(localized: "Catbird fixes what it can by itself and asks you about the rest.", comment: "Chat Checkup intro")
    }
    guard let report = model.report else {
      return String(localized: "Catbird fixes what it can by itself and asks you about the rest.", comment: "Chat Checkup intro")
    }
    let fixed = report.fixedCount
    if report.isAllClear {
      switch fixed {
      case 0:
        return String(localized: "Everything Catbird checked looks right.", comment: "Chat Checkup summary")
      case 1:
        return String(localized: "Catbird fixed 1 thing along the way.", comment: "Chat Checkup summary")
      default:
        return String(localized: "Catbird fixed \(fixed) things along the way.", comment: "Chat Checkup summary")
      }
    }
    if let first = report.firstProblem {
      return first.problem.title
    }
    return String(localized: "Check again in a few minutes.", comment: "Chat Checkup summary when a check couldn't run")
  }

  private var summaryTone: CatbirdSemanticTone {
    guard model.phase == .finished, let report = model.report else { return .info }
    if report.isAllClear { return .success }
    return report.problemCount > 0 ? .warning : .neutral
  }

  private var summarySymbol: String {
    guard model.phase == .finished, let report = model.report else { return "stethoscope" }
    if report.isAllClear { return "checkmark.seal.fill" }
    return report.problemCount > 0 ? "exclamationmark.triangle.fill" : "questionmark.circle"
  }

  // MARK: Actions

  private func perform(_ action: ChatCheckupAction) {
    switch action {
    case .turnOnChat:
      let session = webAuthenticationSession
      Task { @MainActor in
        await model.turnOnChat(appState: appState) { authURL in
          try await session.presentEncryptedChatConsent(authURL)
        }
      }
    case .allowAccess:
      let session = webAuthenticationSession
      Task { @MainActor in
        await model.allowAccess(appState: appState) { authURL in
          try await session.presentEncryptedChatConsent(authURL)
        }
      }
    case .resetThisDevice:
      resetPrompt = ResetLocalChatIdentityPrompt(appState: appState)
    case .restoreBackup:
      presentedSheet = .restore
    case .openBackup:
      presentedSheet = .backup
    case .openDevices:
      presentedSheet = .devices
    case .approve(let peer):
      Task { @MainActor in await model.approve(peer, appState: appState) }
    case .checkAgain:
      Task { @MainActor in await model.run(appState: appState) }
    case .signOut:
      signOutPreflight.beginSignOut(using: appState)
    case .openAccountSettings:
      sceneContext?.navigationManager.navigate(to: .settings(.account))
    }
  }
}

// MARK: - Row

/// One check: what it looked at, what it found and, for a problem, the buttons that fix it.
private struct ChatCheckupRow: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let entry: ChatCheckupEntry
  let isCurrent: Bool
  let isBusy: Bool
  let perform: (ChatCheckupAction) -> Void

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      statusIcon
        .frame(width: AvatarSize.xs, height: AvatarSize.xs)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(entry.item.title)
          .appFont(AppTextRole.subheadline.weight(.semibold))
        detail
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(cardStyle)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("chat-checkup-\(entry.item.rawValue)")
  }

  private var cardStyle: CatbirdCardStyle {
    if case .needsYou(let problem) = entry.result {
      return .notice(problem.blocksLaterChecks ? .warning : .info)
    }
    return .embed
  }

  @ViewBuilder
  private var statusIcon: some View {
    if isCurrent {
      ProgressView()
        .controlSize(.small)
        .accessibilityLabel(String(localized: "Checking", comment: "Chat Checkup row status"))
    } else {
      Image(systemName: symbol)
        .foregroundStyle(catbirdTheme.semantic(tone))
        .accessibilityLabel(statusLabel)
    }
  }

  @ViewBuilder
  private var detail: some View {
    switch entry.result {
    case .ok(let message), .fixed(let message), .couldntCheck(let message):
      secondaryText(message)
    case .notChecked:
      secondaryText(String(localized: "Checked after the problem above is fixed.", comment: "Chat Checkup row that hasn't run"))
    case .needsYou(let problem):
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(problem.title)
          .appFont(AppTextRole.subheadline)
          .fixedSize(horizontal: false, vertical: true)
        secondaryText(problem.message)
        if !problem.actions.isEmpty {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.sm) { actionButtons(problem.actions) }
            VStack(alignment: .leading, spacing: Space.sm) { actionButtons(problem.actions) }
          }
        }
      }
    }
  }

  private func secondaryText(_ text: String) -> some View {
    Text(text)
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder
  private func actionButtons(_ actions: [ChatCheckupAction]) -> some View {
    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
      Button(action.title) { perform(action) }
        .buttonStyle(.catbird(buttonKind(for: action, isFirst: index == 0), size: .sm))
        .disabled(isBusy)
        .accessibilityIdentifier("chat-checkup-action-\(action.id)")
    }
  }

  private func buttonKind(for action: ChatCheckupAction, isFirst: Bool) -> CatbirdButtonKind {
    if action.isDestructive { return .destructive }
    return isFirst ? .primary : .tonal
  }

  private var symbol: String {
    switch entry.result {
    case .ok: "checkmark.circle.fill"
    case .fixed: "wrench.and.screwdriver.fill"
    case .needsYou: "exclamationmark.circle.fill"
    case .couldntCheck: "questionmark.circle"
    case .notChecked: "circle.dashed"
    }
  }

  private var tone: CatbirdSemanticTone {
    switch entry.result {
    case .ok, .fixed: .success
    case .needsYou(let problem): problem.blocksLaterChecks ? .warning : .info
    case .couldntCheck, .notChecked: .neutral
    }
  }

  private var statusLabel: String {
    switch entry.result {
    case .ok: String(localized: "Passed", comment: "Chat Checkup row status")
    case .fixed: String(localized: "Fixed", comment: "Chat Checkup row status")
    case .needsYou: String(localized: "Needs you", comment: "Chat Checkup row status")
    case .couldntCheck: String(localized: "Couldn’t check", comment: "Chat Checkup row status")
    case .notChecked: String(localized: "Not checked yet", comment: "Chat Checkup row status")
    }
  }
}

// MARK: - Direct Restore Sheet Host

/// Hosts `RestoreBackupSheet` directly from Chat Checkup without stacking a
/// second sheet on top of the Backups hub, so finishing or cancelling restore
/// returns straight to Chat Checkup and triggers a fresh checkup run.
@MainActor
private struct CheckupRestoreBackupHost: View {
  @Environment(AppState.self) private var appState: AppState?
  @State private var viewModel: BackupHubViewModel

  init(coordinator: MLSClientCoordinator?, currentDeviceId: String?) {
    _viewModel = State(
      initialValue: BackupHubViewModel(
        coordinator: coordinator,
        currentDeviceId: currentDeviceId
      )
    )
  }

  var body: some View {
    RestoreBackupSheet(viewModel: viewModel)
      .task(id: viewModel.coordinator?.accountDidHash) {
        await viewModel.refreshStatus(appState: appState)
      }
  }
}

// MARK: - Platform

private struct InlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

#if DEBUG
#Preview("Chat Checkup") {
  NavigationStack {
    ChatCheckupView()
  }
  .previewWithAuthenticatedState()
}
#endif
