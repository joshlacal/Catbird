import CatbirdMLSCore
import SwiftUI

// MARK: - Device Approval Card

/// Says, at the top of Messages, what stands between this device and encrypted chat, or
/// which of the account's devices wait for this one to approve them.
///
/// The list that hosts the card applies `DeviceApprovalTracking` with the same model, which
/// loads the state and presents the screens the card opens, so they outlive the card.
struct DeviceApprovalCard: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var catbirdTheme
  let model: DeviceApprovalModel

  var body: some View {
    VStack(spacing: Space.sm) {
      if let alert = model.securityAlert {
        securityAlertBanner(alert)
      }
      if !model.recoveryAddedDeviceIds.isEmpty {
        recoveryAddedNotice
      }
      if let copy = model.copy {
        card(copy)
      }
    }
  }

  /// Persistent, non-dismissible top-level security banner surfaced whenever any sibling device
  /// is unrecognized, `pds_only`, `witness_only`, or `pending_approval`.
  private func securityAlertBanner(_ alert: DeviceSecurityAlert) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.sm) {
        Image(
          systemName: alert.hasWitnessSplitViewAnomaly ? "exclamationmark.shield.fill" : "exclamationmark.triangle.fill"
        )
        .catbirdSymbol(.row, weight: .semibold)
        .foregroundStyle(catbirdTheme.semantic(.danger))
        .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(alert.title)
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)

          Text(alert.message)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      Button {
        model.presentedSheet = .devices
      } label: {
        Label(
          String(localized: "Review & Revoke", comment: "Primary action on persistent device security banner"),
          systemImage: "shield.slash.fill"
        )
      }
      .buttonStyle(.catbird(.destructive, size: .sm))
      .frame(minHeight: ControlHeight.minHitTarget)
      .accessibilityIdentifier("device-security-alert-review-revoke")
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(.danger))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("device-security-alert-banner")
  }

  /// Says that this device added a new device with the recovery code, until acknowledged.
  private var recoveryAddedNotice: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Label {
        Text(
          String(
            localized: "New Device Added",
            comment: "Title of the in-app notice for a device added with the recovery code."
          )
        )
        .appFont(AppTextRole.headline)
        .foregroundStyle(catbirdTheme.text(.primary))
      } icon: {
        Image(systemName: "key.horizontal")
          .foregroundStyle(catbirdTheme.semantic(.warning))
          .accessibilityHidden(true)
      }
      Text(
        String(
          localized:
            "A new device was added to your encrypted chats using your recovery code. If it isn’t yours, remove it in Devices.",
          comment: "Body of the in-app notice for a device added with the recovery code."
        )
      )
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: Space.sm) {
        Button("Review Devices") {
          model.acknowledgeRecoveryAddedDevices(accountDID: appState.userDID)
          model.presentedSheet = .devices
        }
        .buttonStyle(.catbird(.primary, size: .sm))
        .accessibilityIdentifier("recovery-device-notice-review")
        Button("Dismiss") {
          model.acknowledgeRecoveryAddedDevices(accountDID: appState.userDID)
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
        .accessibilityIdentifier("recovery-device-notice-dismiss")
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(.warning))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("recovery-device-notice")
  }

  private func card(_ copy: DeviceApprovalCopy) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Label {
        Text(copy.title)
          .appFont(AppTextRole.headline)
      } icon: {
        Image(systemName: copy.tone == .blocking ? "lock.shield" : "person.badge.shield.checkmark")
          .foregroundStyle(copy.tone == .blocking ? catbirdTheme.semantic(.warning) : catbirdTheme.accentChrome)
      }

      Text(copy.message)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      if let failure = model.failure {
        failureSection(failure)
      }

      HStack(spacing: Space.sm) {
        Button(Self.label(for: copy.primary)) { self.perform(copy.primary) }
          .buttonStyle(.catbird(.primary, size: .sm))
          .disabled(model.isWorking)
          .accessibilityIdentifier("device-approval-primary")
        if let secondary = copy.secondary,
          !(secondary == .reviewDevices && model.failure?.isDeviceLimitReached == true)
        {
          Button(Self.label(for: secondary)) { self.perform(secondary) }
            .buttonStyle(.catbird(.tonal, size: .sm))
            .disabled(model.isWorking)
            .accessibilityIdentifier("device-approval-secondary")
        }
        if model.isWorking {
          ProgressView()
            .controlSize(.small)
        }
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(copy.tone == .blocking ? .notice(.warning) : .embed)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("device-approval-card")
  }

  @ViewBuilder
  private func failureSection(_ failure: DeviceApprovalFailure) -> some View {
    Text(failure.message)
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.semantic(.danger))
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("device-approval-failure")
    if failure.isDeviceLimitReached {
      Button(Self.label(for: .reviewDevices)) {
        model.presentedSheet = .devices
      }
      .buttonStyle(.catbird(.primary, size: .sm))
      .disabled(model.isWorking)
      .accessibilityIdentifier("device-approval-failure-review-devices")
    }
    if let detail = failure.detail {
      DisclosureGroup("Details for Support") {
        Text(verbatim: detail)
          .appFont(AppTextRole.caption2.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .accessibilityIdentifier("device-approval-failure-details")
    }
  }

  static func label(for action: DeviceApprovalCopy.Action) -> String {
    switch action {
    case .restoreBackup: "Restore Backup"
    case .approve: "Approve"
    case .reviewDevices: "Review Devices"
    case .checkAgain: "Check Again"
    case .signOut: "Sign Out"
    case .openAccountSettings: "Account Settings"
    }
  }

  private func perform(_ action: DeviceApprovalCopy.Action) {
    switch action {
    case .restoreBackup:
      model.presentedSheet = .restore
    case .reviewDevices:
      model.presentedSheet = .devices
    case .approve(let peer):
      Task { @MainActor in await model.approve(peer, appState: appState) }
    case .checkAgain:
      Task { @MainActor in
        await model.refresh(appState: appState)
        await model.finishQueuedRestore(appState: appState, force: true)
      }
    case .signOut:
      model.signOutPreflight.beginSignOut(using: appState)
    case .openAccountSettings:
      sceneContext?.navigationManager.navigate(to: .settings(.account))
    }
  }
}

// MARK: - Tracking

/// Keeps a `DeviceApprovalModel` current for the view it modifies: loads it per account,
/// reloads when the app comes back, publishes a queued restore, and presents the restore
/// and Devices screens the card opens.
struct DeviceApprovalTracking: ViewModifier {
  private struct TrackingKey: Equatable {
    let accountDID: String
    let isActive: Bool
  }

  private struct DevicesRouteKey: Equatable {
    let accountDID: String
    let isActive: Bool
    let handlesDevicesRoute: Bool
    let pendingRouteID: UUID?
  }

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.scenePhase) private var scenePhase
  @Bindable var model: DeviceApprovalModel
  var isActive: Bool = true
  var handlesDevicesRoute: Bool = false

  private var activeTrackingKey: TrackingKey {
    TrackingKey(accountDID: appState.userDID, isActive: isActive)
  }

  private var devicesRouteKey: DevicesRouteKey {
    DevicesRouteKey(
      accountDID: appState.userDID,
      isActive: isActive,
      handlesDevicesRoute: handlesDevicesRoute,
      pendingRouteID: sceneContext?.pendingEncryptedChatDevicesRoute
    )
  }

  func body(content: Content) -> some View {
    let route = devicesRouteKey
    content
      .task(id: activeTrackingKey) {
        guard isActive else { return }
        await model.refresh(appState: appState)
      }
      .task(id: isActive ? model.selfApprovalKey(accountDID: appState.userDID) : "inactive") {
        guard isActive else { return }
        await model.waitForSelfApproval(appState: appState)
      }
      .onChange(of: scenePhase) { _, phase in
        guard phase == .active, isActive else { return }
        Task { @MainActor in
          await model.refresh(appState: appState)
          await model.finishQueuedRestore(appState: appState)
        }
      }
      .onChange(of: appState.mlsCoordinator?.securityEventRevision) { _, _ in
        guard isActive else { return }
        Task { @MainActor in
          await model.refresh(appState: appState)
        }
      }
      .task(id: route) {
        // A task started for a previous account or request must not consume a newer route.
        guard !Task.isCancelled, route.handlesDevicesRoute, route.isActive,
          let pendingID = route.pendingRouteID,
          let sceneContext,
          !sceneContext.isInvalidated,
          sceneContext.accountDID == route.accountDID,
          route.accountDID == appState.userDID,
          sceneContext.pendingEncryptedChatDevicesRoute == pendingID,
          sceneContext.consumePendingEncryptedChatDevicesRoute() == pendingID
        else { return }
        model.acknowledgeRecoveryAddedDevices(accountDID: route.accountDID)
        model.presentedSheet = .devices
      }
      .signOutPreflight(coordinator: model.signOutPreflight)
      .sheet(item: $model.presentedSheet, onDismiss: {
        Task { @MainActor in await model.refresh(appState: appState) }
      }) { sheet in
        NavigationStack {
          sheetContent(sheet)
        }
        .environment(appState)
      }
  }

  @ViewBuilder
  private func sheetContent(_ sheet: DeviceApprovalModel.Sheet) -> some View {
    switch sheet {
    case .restore:
      LabyrinthSettingsAndRestoreView(
        coordinator: appState.mlsCoordinator,
        currentDeviceId: appState.resolvedMLSDeviceID(),
        initialPresentation: .restore
      )
      .id(appState.mlsCoordinator?.accountDidHash)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            model.presentedSheet = nil
          }
        }
      }
    case .devices:
      DeviceManagementView(showsModalDoneButton: true)
    }
  }
}
