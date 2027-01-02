//
//  CircleFeedContainerView.swift
//  Catbird
//

import AuthenticationServices
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// Copy and logging configuration for `CircleFeedContainerView`.
struct CircleFeedContainerConfiguration {
  let loadingTitle: String
  let expiredDescription: String
  let removedDescription: String
  let errorAction: String
  let loggerCategory: String

  static func singleCircle(name: String) -> CircleFeedContainerConfiguration {
    CircleFeedContainerConfiguration(
      loadingTitle: String(
        localized: "Loading \(name)…",
        comment: "Loading indicator while opening a specific Circle — %1$@ is the Circle name."
      ),
      expiredDescription: String(
        localized: "Your access to \(name) has expired. Reauthorize to continue.",
        comment: "Description when access to a specific Circle has expired — %1$@ is the Circle name."
      ),
      removedDescription: String(
        localized: "Your access to \(name) was removed or the Circle was deleted.",
        comment: "Description when a specific Circle is no longer accessible — %1$@ is the Circle name."
      ),
      errorAction: String(
        localized: "load this Circle",
        comment: "Action phrase when loading a Circle feed fails"
      ),
      loggerCategory: "CircleDetail"
    )
  }

  static var unified: CircleFeedContainerConfiguration {
    CircleFeedContainerConfiguration(
      loadingTitle: String(
        localized: "Loading Circles…",
        comment: "Loading indicator while opening the unified Circles feed."
      ),
      expiredDescription: String(
        localized: "Your session or access token for this Circle has expired. Reauthorize to continue.",
        comment: "Description when Circles feed access has expired."
      ),
      removedDescription: String(
        localized: "Your access to this Circle was removed or the Circle is no longer available.",
        comment: "Description when a Circle is no longer available."
      ),
      errorAction: String(
        localized: "load your Circles",
        comment: "Action phrase when loading the Circles feed fails"
      ),
      loggerCategory: "CirclesFeed"
    )
  }
}

/// Shared feed actions passed to `CircleFeedContainerView` content and toolbar builders.
struct CircleFeedActions {
  let errorMessage: String?
  let reload: @MainActor () async -> Void
  let setErrorMessage: @MainActor (String?) -> Void

  @MainActor
  @ViewBuilder
  func errorBanner(for model: CircleFeedModel) -> some View {
    if let error = model.error {
      CircleFeedErrorBanner(message: error.userFacingMessage(), onRetry: reload)
    } else if let errorMessage {
      CircleFeedErrorBanner(message: errorMessage, onRetry: reload)
    }
  }
}

private struct CircleFeedErrorBanner: View {
  let message: String
  let onRetry: @MainActor () async -> Void

  var body: some View {
    CatbirdNotice(
      tone: .warning,
      message: Text(message),
      actionTitle: Text("Retry"),
      action: {
        Task {
          await onRetry()
        }
      }
    )
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.sm)
  }
}

/// Composable container owning account-scoped `CircleFeedModel` lifecycle,
/// sign-out cleanup, active-model gating, error mapping, and recovery views.
struct CircleFeedContainerView<Content: View, Toolbar: ToolbarContent>: View {
  var space: SpaceRef?
  let configuration: CircleFeedContainerConfiguration
  var reloadTrigger: Int = 0
  let composeCircles: @MainActor (CircleFeedModel) -> [CircleSummary]
  let onReset: @MainActor () -> Void
  var onActiveReady: @MainActor (CircleFeedModel) async -> Void = { _ in }
  @ViewBuilder let content: (CircleFeedModel, CircleFeedActions) -> Content
  @ToolbarContentBuilder let toolbar: (CircleFeedModel?, CircleFeedActions?) -> Toolbar

  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Environment(\.scenePhase) private var scenePhase

  @State private var model: CircleFeedModel?
  @State private var errorMessage: String?
  @State private var accessRecovery = CircleAccessRecoveryHelper()

  private var authCoordinator: CircleAppViewAuthCoordinator { .shared }

  private var validModel: CircleFeedModel? {
    guard let model, model.accountDID == appState.userDID && !model.isInvalidated else { return nil }
    return model
  }

  // A moderation refusal leaves Circle membership active. Keep both pages and
  // their posting controls on the same account-scoped decision.
  private var isRestricted: Bool {
    guard let model = validModel else { return false }
    return model.error == .accountRestricted || appState.isCatbirdAccountRestricted
  }

  private var activeModel: CircleFeedModel? {
    guard let model = validModel, model.accessState == .active, !isRestricted else { return nil }
    return model
  }

  private func actions(for model: CircleFeedModel) -> CircleFeedActions {
    CircleFeedActions(
      errorMessage: errorMessage,
      reload: { await loadFeed(model: model) },
      setErrorMessage: { errorMessage = $0 }
    )
  }

  var body: some View {
    Group {
      if let model = validModel {
        switch model.accessState {
        case .active where isRestricted:
          restrictionView(model: model)
        case .active:
          content(model, actions(for: model))
        case .expired:
          accessExpiredView(model: model)
        case .removed:
          accessRemovedView
        case .unsupported:
          unsupportedView
        case .needsAuthorization:
          needsAuthorizationView(model: model)
        }
      } else {
        ProgressView(configuration.loadingTitle)
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .circleComposeButton(for: activeModel.map { composeCircles($0) } ?? [])
    .toolbar {
      if (validModel?.accessState ?? .active) == .active, !isRestricted {
        toolbar(activeModel, activeModel.map { actions(for: $0) })
      }
    }
    .task(id: appState.userDID) {
      await handleAccountChange()
    }
    .task(id: reloadTrigger) {
      guard reloadTrigger > 0, let model = validModel else { return }
      await loadFeed(model: model)
    }
    .onChange(of: scenePhase) { _, phase in
      // The owner's device may have given access back meanwhile.
      guard phase == .active, let model = activeModel, model.isWaitingForAccess else { return }
      Task { await loadFeed(model: model) }
    }
  }

  // MARK: - Account Lifecycle & Loading

  @MainActor
  private func handleAccountChange() async {
    let currentDID = appState.userDID
    guard !currentDID.isEmpty else {
      model = nil
      errorMessage = nil
      onReset()
      return
    }

    if let existingModel = model, existingModel.accountDID != currentDID || existingModel.isInvalidated {
      model = nil
      errorMessage = nil
      onReset()
    }

    guard model == nil else { return }

    let newModel = CircleFeedModel(
      service: appState.circleService,
      space: space,
      accountDID: currentDID,
      activeDIDProvider: { AppStateManager.shared.lifecycle.userDID },
      openerProvider: { [weak appState] in appState?.circlePostOpener() },
      ownerHandleResolver: appState.circleOwnerHandleResolver
    )
    model = newModel
    await loadFeed(model: newModel, initialLoad: true)
    // Keep browser consent on the explicit Authorize action. Opening or restoring
    // a feed screen must not auto-launch authorization on initial load.
  }

  @MainActor
  private func loadFeed(model: CircleFeedModel, initialLoad: Bool = false) async {
    guard model === validModel, !model.isLoading else { return }
    let prepareContent = initialLoad || isRestricted
    errorMessage = nil
    let appState = appState
    Task { await appState.refreshOwnedCirclesIfDue() }
    do {
      try await model.load()
      // `load` also returns without reading when another load is running or the
      // account changed; only a finished, successful read lifts the restriction.
      guard model === validModel else { return }
      if appState.isCatbirdAccountRestricted, !model.isLoading, model.error == nil {
        appState.isCatbirdAccountRestricted = false
      }
    } catch {
      guard model === validModel else { return }
      let typed = error as? CircleError
      if typed == .accountRestricted, model.error == .accountRestricted {
        appState.isCatbirdAccountRestricted = true
      }
      if model.accessState == .needsAuthorization || model.accessState == .expired {
        if typed == .authRequired || typed == .notAuthorized || typed == .accessExpired,
          !model.accountDID.isEmpty,
          !authCoordinator.needsAuthorization(for: model.accountDID)
        {
          errorMessage = CircleManagementCopy.feedConsentNotAccepted
        } else {
          errorMessage = nil
        }
      } else {
        Logger(subsystem: "blue.catbird", category: configuration.loggerCategory)
          .error("Failed to load Circle feed: \(error.localizedDescription, privacy: .public)")
        errorMessage =
          typed?.userFacingMessage(action: configuration.errorAction)
          ?? UserFacingError.message(for: error, action: configuration.errorAction)
      }
    }
    if prepareContent, model === activeModel {
      await onActiveReady(model)
    }
  }

  @MainActor
  private func recoverAccess(model: CircleFeedModel) async {
    let outcome = await accessRecovery.recover(
      model: model,
      appState: appState,
      appStateManager: appStateManager,
      webAuthenticationSession: webAuthenticationSession
    )
    switch outcome {
    case .recovered:
      errorMessage = nil
      guard model.accountDID == appState.userDID && !model.isInvalidated else { return }
      await onActiveReady(model)
    case .failed(let message):
      errorMessage = message
    case .cancelled, .stale:
      break
    }
  }

  // MARK: - Recovery & Unavailable Views

  private func restrictionView(model: CircleFeedModel) -> some View {
    ScrollView {
      VStack(spacing: Space.md) {
        CatbirdAccountRestrictedNotice()
        Button("Refresh") {
          Task { await loadFeed(model: model) }
        }
        .buttonStyle(.catbird(.tonal, size: .md))
        .disabled(model.isLoading)
        .accessibilityIdentifier("circles.retryRestriction")
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.sm)
    }
    .refreshable { await loadFeed(model: model) }
  }

  @ViewBuilder
  private func accessExpiredView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Access Expired", systemImage: "lock.badge.clock")
    } description: {
      if let errorMessage {
        Text(errorMessage)
      } else if case .failed(let message) = authCoordinator.state {
        Text(message)
      } else {
        Text(configuration.expiredDescription)
      }
    } actions: {
      Button("Reauthorize") {
        Task {
          errorMessage = nil
          await recoverAccess(model: model)
        }
      }
      .buttonStyle(.catbird(.primary, size: .md))
    }
  }

  private var accessRemovedView: some View {
    ContentUnavailableView {
      Label("Circle Unavailable", systemImage: "person.crop.circle.badge.xmark")
    } description: {
      Text(configuration.removedDescription)
    }
  }

  /// The AppView refused the read for want of its own OAuth grant. This is a
  /// second, separate consent from gateway sign-in, and it is recoverable —
  /// never treated as a deleted Circle.
  @ViewBuilder
  private func needsAuthorizationView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Authorize Circles", systemImage: "lock.shield")
    } description: {
      if let errorMessage {
        Text(errorMessage)
      } else if case .failed(let message) = authCoordinator.state {
        Text(message)
      } else {
        Text(
          "Catbird needs your permission to read your Circles. This approval is separate from signing in."
        )
      }
    } actions: {
      Button("Authorize") {
        Task {
          errorMessage = nil
          await recoverAccess(model: model)
        }
      }
      .buttonStyle(.catbird(.primary, size: .md))
      .accessibilityIdentifier("circles.authorizeAppView")
    }
  }

  private var unsupportedView: some View {
    ContentUnavailableView {
      Label("Circles Unsupported", systemImage: "exclamationmark.triangle")
    } description: {
      Text("This server does not support Spaces protocol for private Circles.")
    }
  }
}
