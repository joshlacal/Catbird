//
//  LabelerInfoTab.swift
//  Catbird
//
//  Created for labeler profile support
//

import Petrel
import SwiftUI

/// Tab view showing labeler information, policies, and label settings
struct LabelerInfoTab: View {
  let labelerDetails: AppBskyLabelerDefs.LabelerViewDetailed
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var loadRequest = UUID()
  /// The account this tab last confirmed its preferences for with the server.
  @State private var confirmedAccountDID: String?
  @State private var isSaving = false
  @State private var isSavingSubscription = false
  @State private var pending: PendingLabelChoice?
  @State private var pendingResetIdentifier: String?
  @State private var errorMessage: String?

  private var labelerDID: String { labelerDetails.creator.did.didString() }
  private var isDefaultService: Bool { labelerDID == ModerationPrefs.blueskyModerationDID }

  /// The moderation engine's preferences for this account, once confirmed by this tab.
  private var confirmedPrefs: ModerationPrefs? {
    let policy = appState.moderationPolicy
    guard confirmedAccountDID == appState.userDID, policy.isConfirmed,
      policy.accountDID == appState.userDID
    else { return nil }
    return policy.prefs
  }

  private var isSubscribed: Bool {
    guard let prefs = confirmedPrefs else { return isDefaultService }
    return LabelerLabelSettings.isSubscribed(labelerDID, prefs: prefs)
  }

  var body: some View {
    ScrollView {
      VStack(spacing: Space.xl) {
        // Labeler description
        if let description = labelerDetails.creator.description, !description.isEmpty {
          descriptionSection(description)
        }

        // Label settings
        labelSettingsSection

        if let errorMessage {
          CatbirdNotice(
            tone: .danger,
            message: Text(errorMessage),
            actionTitle: Text("Try Again"),
            action: { Task { await loadLabelPreferences() } }
          )
          .disabled(isSaving)
          .accessibilityIdentifier("profile.labeler.settings.retry")
        }
      }
      .padding(Space.screenMargin)
    }
    .task(id: appState.userDID) {
      await loadLabelPreferences()
    }
  }

  @ViewBuilder
  private func descriptionSection(_ description: String) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("About", comment: "Section heading for a moderation labeler's description.")
        .appFont(AppTextRole.headline.weight(.semibold))
        .foregroundStyle(theme.text(.primary))

      Text(description)
        .appBody()
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  @ViewBuilder
  private var labelSettingsSection: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Label Settings")
          .appFont(AppTextRole.headline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))

        Text("Choose how content labeled by this service appears to you.")
          .appCaption()
          .foregroundStyle(theme.text(.secondary))
      }

      CatbirdHairline(extent: .fullWidth)

      LabelerSubscriptionControlRow(
        isDefaultService: isDefaultService,
        isSubscribed: isSubscribed,
        isSavingSubscription: isSavingSubscription,
        isDisabled: confirmedPrefs == nil || isSaving,
        onToggle: { setSubscribed($0) }
      )

      if let prefs = confirmedPrefs {
        CatbirdHairline(extent: .fullWidth)
        labelRows(prefs)
      } else if errorMessage == nil {
        ProgressView()
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, Space.sm)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  @ViewBuilder
  private func labelRows(_ prefs: ModerationPrefs) -> some View {
    let definitions = labelerDetails.policies.labelValueDefinitions ?? []
    let rows = LabelerLabelSettings.rows(
      labelValues: labelerDetails.policies.labelValues.map(\.rawValue),
      definitions: definitions,
      labelerDID: labelerDID,
      prefs: prefs
    )
    if rows.isEmpty {
      Text("This service doesn’t publish any labels you can configure.")
        .appCaption()
        .foregroundStyle(theme.text(.secondary))
    } else {
      VStack(alignment: .leading, spacing: Space.md) {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          if index > 0 {
            CatbirdHairline(extent: .fullWidth)
          }
          let rowPending = pending?.preference(for: row.identifier)
          LabelerLabelRowView(
            row: row,
            pending: rowPending,
            isSaving: isSaving,
            accessibilityID: "profile.labeler.setting.\(row.identifier)",
            outcome: previewOutcome(
              for: row, definitions: definitions, prefs: prefs, rowPending: rowPending),
            isSavingRow: rowPending != nil || pendingResetIdentifier == row.identifier,
            onSelect: { save(identifier: row.identifier, preference: $0) },
            onReset: { reset(identifier: row.identifier) }
          )
        }
      }
    }
  }

  private func previewOutcome(
    for row: LabelerLabelRow,
    definitions: [ComAtprotoLabelDefs.LabelValueDefinition],
    prefs: ModerationPrefs,
    rowPending: LabelPreference?
  ) -> ContentFilterPreview.Outcome? {
    guard case .selectable = row.control else { return nil }
    return ContentFilterPreview.outcome(
      for: row.identifier,
      labelerDID: labelerDID,
      definitions: definitions,
      prefs: prefs,
      pendingPreference: rowPending
    )
  }

  // MARK: - Loading and saving

  private func loadLabelPreferences() async {
    let request = UUID()
    loadRequest = request
    let account = appState.userDID
    let manager = appState.preferencesManager
    if confirmedAccountDID != account { confirmedAccountDID = nil }
    errorMessage = nil
    isSaving = false
    isSavingSubscription = false
    pending = nil
    pendingResetIdentifier = nil
    do {
      // A confirmed fetch rebuilds `appState.moderationPolicy` before it returns.
      _ = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
      guard loadRequest == request, !Task.isCancelled, manager.accountDID == account,
        appState.userDID == account
      else { return }
      confirmedAccountDID = account
    } catch {
      guard loadRequest == request, manager.accountDID == account, appState.userDID == account else { return }
      confirmedAccountDID = nil
      errorMessage = String(
        localized: "Couldn’t load your label settings.",
        comment: "Error message when loading labeler moderation preferences fails."
      )
    }
  }

  /// Subscribes or unsubscribes from this non-default moderation service inline.
  private func setSubscribed(_ enabled: Bool) {
    guard !isDefaultService, let prefs = confirmedPrefs,
      enabled != LabelerLabelSettings.isSubscribed(labelerDID, prefs: prefs)
    else { return }
    let did = labelerDetails.creator.did
    edit(savingSubscription: true) { manager, account in
      if enabled {
        try await manager.addLabeler(did, expectedAccountDID: account)
      } else {
        try await manager.removeLabeler(did, expectedAccountDID: account)
      }
    }
  }

  /// Saves one choice for this service under the label's own identifier.
  private func save(identifier: String, preference: LabelPreference) {
    let write = LabelerLabelSettings.serviceWrite(
      identifier: identifier, preference: preference, labelerDID: labelerDetails.creator.did)
    edit(pending: PendingLabelChoice(identifier: identifier, preference: preference)) { manager, account in
      try await manager.updateContentLabelPreferences([write], expectedAccountDID: account)
    }
  }

  /// Removes this service's own choice for a label.
  private func reset(identifier: String) {
    let did = labelerDetails.creator.did
    edit(resettingIdentifier: identifier) { manager, account in
      try await manager.removeContentLabelOverride(label: identifier, labelerDid: did, expectedAccountDID: account)
    }
  }

  /// Runs one confirmed write. A confirmed write rebuilds `appState.moderationPolicy` before it returns.
  private func edit(
    pending choice: PendingLabelChoice? = nil,
    resettingIdentifier: String? = nil,
    savingSubscription: Bool = false,
    _ operation: @escaping @MainActor (PreferencesManager, String) async throws -> Void
  ) {
    guard confirmedPrefs != nil, !isSaving else { return }
    let account = appState.userDID
    let manager = appState.preferencesManager
    let request = loadRequest
    isSaving = true
    isSavingSubscription = savingSubscription
    pending = choice
    pendingResetIdentifier = resettingIdentifier
    errorMessage = nil
    Task { @MainActor in
      defer {
        if loadRequest == request, manager.accountDID == account, appState.userDID == account {
          isSaving = false
          isSavingSubscription = false
          pending = nil
          pendingResetIdentifier = nil
        }
      }
      do {
        try await operation(manager, account)
      } catch {
        guard loadRequest == request, manager.accountDID == account, appState.userDID == account else { return }
        confirmedAccountDID = nil
        errorMessage = String(
          localized: "Couldn’t save that setting. Try again.",
          comment: "Error message when saving a labeler moderation preference fails."
        )
      }
    }
  }
}

private struct LabelerSubscriptionControlRow: View {
  let isDefaultService: Bool
  let isSubscribed: Bool
  let isSavingSubscription: Bool
  let isDisabled: Bool
  let onToggle: (Bool) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if isDefaultService {
      HStack(alignment: .center, spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(
            "Bluesky Moderation",
            comment: "Title for the default Bluesky moderation service status row."
          )
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          Text(
            "Always active for your account.",
            comment: "Subtitle explaining that Bluesky moderation cannot be unsubscribed."
          )
          .appCaption()
          .foregroundStyle(theme.text(.secondary))
        }
        Spacer(minLength: Space.sm)
        CatbirdBadge("Always active", systemImage: "checkmark.shield.fill", tone: .accent)
      }
      .accessibilityElement(children: .combine)
    } else {
      HStack(alignment: .center, spacing: Space.sm) {
        Toggle(
          isOn: Binding(
            get: { isSubscribed },
            set: { onToggle($0) }
          )
        ) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(
              "Subscribed",
              comment: "Toggle label for subscribing to a moderation labeler service."
            )
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            Text(
              isSubscribed
                ? String(
                  localized: "Labels from this service apply to your feeds.",
                  comment: "Subtitle when subscribed to a moderation labeler."
                )
                : String(
                  localized: "Subscribe to configure and apply this service’s labels.",
                  comment: "Subtitle when not subscribed to a moderation labeler."
                )
            )
            .appCaption()
            .foregroundStyle(theme.text(.secondary))
          }
        }
        .tint(theme.accentChrome)
        .disabled(isDisabled)
        .accessibilityIdentifier("profile.labeler.subscription.toggle")

        if isSavingSubscription {
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel(
              Text(
                "Saving subscription",
                comment: "Accessibility label for inline subscription saving spinner."
              )
            )
        }
      }
      .frame(minHeight: ControlHeight.minHitTarget)
    }
  }
}
