import CatbirdShared
import Petrel
import SwiftUI

/// One moderation service's labels, configured with the keys the moderation engine reads.
struct ModerationServiceSettingsView: View {
  let labeler: AppBskyLabelerDefs.LabelerViewDetailed
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  /// The account this screen last confirmed its preferences for with the server.
  @State private var confirmedAccountDID: String?
  @State private var isLoading = true
  @State private var isSaving = false
  @State private var pending: PendingLabelChoice?
  @State private var errorMessage: String?
  @State private var request = UUID()

  private var serviceDID: DID { labeler.creator.did }
  private var isDefaultService: Bool { serviceDID.didString() == ModerationPrefs.blueskyModerationDID }
  private var isCatbirdAntiSpam: Bool {
    serviceDID.didString() == AutomatedFunnelLabelPolicy.primaryLabelerDID
  }

  /// The moderation engine's preferences for this account, once confirmed by this screen.
  private var confirmedPrefs: ModerationPrefs? {
    let policy = appState.moderationPolicy
    guard confirmedAccountDID == appState.userDID, policy.isConfirmed,
      policy.accountDID == appState.userDID
    else { return nil }
    return policy.prefs
  }

  private var isCatbirdSubscribed: Bool {
    confirmedPrefs.map {
      LabelerLabelSettings.isSubscribed(AutomatedFunnelLabelPolicy.primaryLabelerDID, prefs: $0)
    } ?? false
  }

  private var isCatbirdToggleEnabled: Bool {
    let notifMatches = appState.notificationManager.notificationAccountDID == appState.userDID
    let filterSpam = notifMatches && appState.notificationManager.preferences.filterSuspectedSpam
    let prefsMatches = appState.preferencesManager.accountDID == appState.userDID
    let includeInHeader = prefsMatches && appState.preferencesManager.includeCatbirdSpamLabelerInHeader
    return filterSpam || includeInHeader || isCatbirdSubscribed
  }

  private var canToggleCatbirdAntiSpam: Bool {
    appState.notificationManager.notificationAccountDID == appState.userDID
      && appState.notificationManager.canEditNotificationPreferences
      && !isSaving
  }

  var body: some View {
    let prefs = confirmedPrefs
    Form {
      headerSection(prefs: prefs)
      if isLoading && prefs == nil { Section { ProgressView("Loading content settings…") } }
      if let prefs { labelSections(prefs: prefs) }
      if isSaving { Section { ProgressView("Saving…") } }
      if let errorMessage {
        Section {
          Text(errorMessage).foregroundStyle(.secondary)
          Button("Reload Settings") { Task { await load() } }
            .disabled(isLoading || isSaving)
            .accessibilityIdentifier("moderation.service.retry")
        }
      }
    }
    .navigationTitle(labeler.creator.displayName ?? labeler.creator.handle.description)
    .platformInlineNavigationTitle()
    .task(id: appState.userDID) { await load() }
  }

  @ViewBuilder
  private func headerSection(prefs: ModerationPrefs?) -> some View {
    Section {
      if let description = labeler.creator.description, !description.isEmpty {
        Text(description).foregroundStyle(.secondary)
      }
      if isDefaultService {
        Text("Always active").foregroundStyle(.secondary)
      } else if isCatbirdAntiSpam {
        Toggle(
          "Catbird Anti-Spam",
          isOn: Binding(
            get: { isCatbirdToggleEnabled },
            set: { setCatbirdAntiSpam($0) }
          )
        )
        .disabled(!canToggleCatbirdAntiSpam)
      } else {
        Toggle(
          "Subscribed",
          isOn: Binding(
            get: {
              prefs.map { LabelerLabelSettings.isSubscribed(serviceDID.didString(), prefs: $0) } ?? false
            },
            set: { setSubscribed($0) }
          )
        )
        .disabled(prefs == nil || isSaving)
      }
    } footer: {
      if isCatbirdAntiSpam {
        Text("Synced with Filter Suspected Spam in Notification Settings.")
      }
    }
  }

  @ViewBuilder
  private func labelSections(prefs: ModerationPrefs) -> some View {
    let rows = LabelerLabelSettings.rows(
      labelValues: labeler.policies.labelValues.map(\.rawValue),
      definitions: labeler.policies.labelValueDefinitions ?? [],
      labelerDID: serviceDID.didString(),
      prefs: prefs
    )
    if rows.isEmpty {
      Section {
        Text("This service doesn’t publish any labels you can configure.").foregroundStyle(.secondary)
      }
    }
    ForEach(rows) { row in
      Section {
        LabelerLabelRowView(
          row: row,
          pending: pending?.preference(for: row.identifier),
          isSaving: isSaving,
          accessibilityID: "moderation.service.\(row.identifier)",
          onSelect: { save(identifier: row.identifier, preference: $0) },
          onReset: { reset(identifier: row.identifier) }
        )
      }
    }
  }
}

// MARK: - Loading & Mutations

extension ModerationServiceSettingsView {
  private func load() async {
    let token = UUID()
    request = token
    let account = appState.userDID
    let manager = appState.preferencesManager
    if confirmedAccountDID != account { confirmedAccountDID = nil }
    isLoading = true
    isSaving = false
    pending = nil
    errorMessage = nil
    defer { if request == token { isLoading = false } }
    do {
      if isCatbirdAntiSpam {
        await appState.notificationManager.refreshNotificationPreferences(expectedAccountDID: account)
      }
      // A confirmed fetch rebuilds `appState.moderationPolicy` before it returns.
      _ = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
      guard request == token, manager.accountDID == account, appState.userDID == account else { return }
      confirmedAccountDID = account
    } catch {
      guard request == token, manager.accountDID == account else { return }
      confirmedAccountDID = nil
      errorMessage = UserFacingError.message(for: error, action: "load this service’s settings")
    }
  }

  private func save(identifier: String, preference: LabelPreference) {
    let write = LabelerLabelSettings.serviceWrite(
      identifier: identifier, preference: preference, labelerDID: serviceDID
    )
    edit(pending: PendingLabelChoice(identifier: identifier, preference: preference)) { manager, account in
      try await manager.updateContentLabelPreferences([write], expectedAccountDID: account)
    }
  }

  private func reset(identifier: String) {
    let did = serviceDID
    edit { manager, account in
      try await manager.removeContentLabelOverride(
        label: identifier, labelerDid: did, expectedAccountDID: account
      )
    }
  }

  private func setCatbirdAntiSpam(_ enabled: Bool) {
    guard isCatbirdAntiSpam, !isLoading, !isSaving else { return }
    let account = appState.userDID
    guard appState.notificationManager.notificationAccountDID == account,
      appState.notificationManager.canEditNotificationPreferences
    else { return }
    if enabled {
      let subscribed = (confirmedPrefs?.labelers.map { $0.did.didString() } ?? []).filter {
        $0 != ModerationPrefs.blueskyModerationDID
      }
      let canEnable = ModerationServicesHub.canEnableCatbirdAntiSpam(
        subscribedDIDs: subscribed, currentlyEnabled: isCatbirdToggleEnabled
      )
      guard canEnable else {
        errorMessage = PreferencesManagerError.labelerLimitExceeded.errorDescription
        return
      }
    }
    let editRequest = request
    isSaving = true
    errorMessage = nil
    Task { @MainActor in
      defer { if request == editRequest, appState.userDID == account { isSaving = false } }
      await performCatbirdAntiSpamUpdate(enabled, account: account, editRequest: editRequest)
    }
  }

  private func performCatbirdAntiSpamUpdate(
    _ enabled: Bool,
    account: String,
    editRequest: UUID
  ) async {
    let notifManager = appState.notificationManager
    let prefsManager = appState.preferencesManager
    do {
      _ = try await notifManager.updatePreferences(
        { $0.filterSuspectedSpam = enabled }, expectedAccountDID: account
      )
      guard request == editRequest, appState.userDID == account else { return }
      await prefsManager.setIncludeCatbirdSpamLabeler(enabled)
      guard request == editRequest, prefsManager.accountDID == account, appState.userDID == account else { return }
      if !enabled, isCatbirdSubscribed {
        try await prefsManager.removeLabelers(
          [AutomatedFunnelLabelPolicy.primaryLabelerDID],
          expectedAccountDID: account
        )
        guard request == editRequest, prefsManager.accountDID == account, appState.userDID == account else { return }
      }
    } catch is CancellationError {
      return
    } catch {
      guard request == editRequest, appState.userDID == account else { return }
      errorMessage = UserFacingError.message(for: error, action: "update Catbird Anti-Spam")
    }
  }

  private func setSubscribed(_ enabled: Bool) {
    guard !isDefaultService, !isCatbirdAntiSpam, let prefs = confirmedPrefs,
      enabled != LabelerLabelSettings.isSubscribed(serviceDID.didString(), prefs: prefs)
    else { return }
    let did = serviceDID
    edit { manager, account in
      if enabled {
        try await manager.addLabeler(did, expectedAccountDID: account)
      } else {
        try await manager.removeLabeler(did, expectedAccountDID: account)
        // The service is gone from the list; return to it instead of showing a dead screen.
        dismiss()
      }
    }
  }

  /// Runs one confirmed write. A confirmed write rebuilds `appState.moderationPolicy` before it returns.
  private func edit(
    pending choice: PendingLabelChoice? = nil,
    _ operation: @escaping @MainActor (PreferencesManager, String) async throws -> Void
  ) {
    guard confirmedPrefs != nil, !isLoading, !isSaving else { return }
    let account = appState.userDID
    let manager = appState.preferencesManager
    let editRequest = request
    isSaving = true
    pending = choice
    errorMessage = nil
    Task { @MainActor in
      defer {
        if request == editRequest, manager.accountDID == account, appState.userDID == account {
          isSaving = false
          pending = nil
        }
      }
      do {
        try await operation(manager, account)
      } catch {
        guard request == editRequest, manager.accountDID == account, appState.userDID == account else { return }
        confirmedAccountDID = nil
        errorMessage = UserFacingError.message(for: error, action: "save this setting")
      }
    }
  }
}

/// One label a moderation service publishes: a choice for a label the service defines, or the value in
/// effect and the reason it can't be changed here.
struct LabelerLabelRowView: View {
  let row: LabelerLabelRow
  /// A choice being saved for this row.
  let pending: LabelPreference?
  let isSaving: Bool
  let accessibilityID: String
  /// Live moderation engine preview for this row's active choice. `nil` omits the line.
  var outcome: ContentFilterPreview.Outcome?
  /// Whether this specific row is currently saving a preference or reset write.
  var isSavingRow = false
  let onSelect: (LabelPreference) -> Void
  /// Removes this service's saved choice. `nil` hides the button.
  var onReset: (() -> Void)?

  var body: some View {
    switch row.control {
    case .selectable(let value, let canWarn, let source):
      VStack(alignment: .leading, spacing: Space.xs) {
        LabelPreferenceSelector(
          title: row.name,
          description: row.description,
          canWarn: canWarn,
          outcome: outcome,
          isSavingRow: isSavingRow || pending != nil,
          selection: Binding(get: { pending ?? value }, set: { onSelect($0) })
        )
        .disabled(isSaving)
        .accessibilityIdentifier(accessibilityID)
        // Only a choice saved for this service needs calling out; the others follow the defaults.
        if source == .service {
          HStack {
            CatbirdBadge("Custom for this service", systemImage: "slider.horizontal.3", tone: .accent)
            Spacer()
            if let onReset {
              Button("Reset") { onReset() }
                .buttonStyle(.catbird(.quiet, size: .sm))
                .disabled(isSaving)
                .accessibilityIdentifier("\(accessibilityID).reset")
            }
          }
        }
      }
    case .configuredGlobally(let value, let hasServiceOverride):
      VStack(alignment: .leading, spacing: Space.xs) {
        LabelPreferenceStatusRow(
          title: row.name,
          description: row.description,
          value: value,
          note: hasServiceOverride
            ? "This service has its own setting for this label."
            : "Set in Moderation settings for every service.",
          systemImage: "slider.horizontal.3"
        )
        if hasServiceOverride, let onReset {
          Button("Reset") { onReset() }
            .buttonStyle(.catbird(.quiet, size: .sm))
            .disabled(isSaving)
            .accessibilityIdentifier("\(accessibilityID).reset")
        }
      }
    case .hiddenWhileAdultContentOff:
      LabelPreferenceStatusRow(
        title: row.name,
        description: row.description,
        value: .hide,
        note: "Hidden while adult content is off.",
        systemImage: "lock.fill"
      )
    case .requiresSubscription:
      LabelPreferenceStatusRow(
        title: row.name,
        description: row.description,
        value: nil,
        note: "Subscribe to this service to use its labels.",
        systemImage: "info.circle"
      )
    }
  }
}
