import OSLog
import Petrel
import SwiftUI

/// Lists, toggles, edits, and deletes Smart Filter rules for the active account.
struct SmartFiltersManagementView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  @State private var rules: [FeedFilterRule] = []
  @State private var actorNamesByDID: [String: String] = [:]
  @State private var editingRule: FeedFilterRule?
  @State private var isCreatingFilter = false
  @State private var errorMessage: String?
  @State private var undoToast: SmartFilterUndoToast?
  @State private var undoDismissTask: Task<Void, Never>?

  init() {}

  private var activeRuleCount: Int {
    rules.filter(\.isEnabled).count
  }

  var body: some View {
    Group {
      if rules.isEmpty {
        CatbirdEmptyState(
          "No Smart Filters Yet",
          message: "Smart Filters run locally on this device to hide or collapse matching posts (replies, reposts, quotes, topics, or tones) in your Home feed."
        ) {
          Button {
            isCreatingFilter = true
          } label: {
            Label("Create Smart Filter", systemImage: "plus")
          }
          .buttonStyle(.catbird(.primary, size: .md))
          .accessibilityIdentifier("smartFilters.empty.createButton")
        }
        .settingsPageBackground()
      } else {
        List {
          Section {
            VStack(alignment: .leading, spacing: Space.xs) {
              HStack(spacing: Space.sm) {
                Text("Home Feed Filtering")
                  .appFont(AppTextRole.subheadline.weight(.semibold))
                  .foregroundStyle(theme.text(.primary))
                Spacer(minLength: Space.xs)
                if !IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled {
                  CatbirdBadge(Text("Disabled"), tone: .warning)
                } else if activeRuleCount > 0 {
                  CatbirdBadge(
                    Text("Active · \(activeRuleCount) of \(rules.count)", comment: "Badge showing how many Smart Filters are active in Home"),
                    systemImage: "checkmark.circle.fill",
                    tone: .success
                  )
                } else {
                  CatbirdBadge(Text("All Paused"), tone: .neutral)
                }
              }
              Text("Enabled rules run locally on this device and hide or collapse matching posts in your Home feed. Tap any rule to edit or toggle it on and off.")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, Space.xs)
          }

          if let errorMessage {
            Section {
              CatbirdNotice(tone: .error, message: Text(verbatim: errorMessage))
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
          }

          Section {
            ForEach(rules) { rule in
              SmartFilterRuleRow(
                rule: rule,
                actorName: displayName(for: rule.targetActorDID),
                onToggle: { isEnabled in
                  Task { await toggleRule(rule, isEnabled: isEnabled) }
                },
                onEdit: {
                  editingRule = rule
                }
              )
              .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                  Task { await deleteRule(rule) }
                } label: {
                  Label("Delete", systemImage: "trash")
                }
              }
              .contextMenu {
                Button {
                  editingRule = rule
                } label: {
                  Label("Edit Filter", systemImage: "pencil")
                }
                Button {
                  Task { await toggleRule(rule, isEnabled: !rule.isEnabled) }
                } label: {
                  Label(
                    rule.isEnabled ? "Pause Filter" : "Enable Filter",
                    systemImage: rule.isEnabled ? "pause.circle" : "play.circle"
                  )
                }
                Button(role: .destructive) {
                  Task { await deleteRule(rule) }
                } label: {
                  Label("Delete", systemImage: "trash")
                }
              }
            }
          } footer: {
            Text("Smart Filters run locally and apply to your Home feed. You can also create account-specific filters from any profile or through Ask Catbird.")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.tertiary))
          }
        }
        .modifier(SmartFiltersListStyleModifier())
      }
    }
    .navigationTitle("Smart Filters")
    .modifier(SmartFiltersInlineTitleModifier())
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          isCreatingFilter = true
        } label: {
          Label("Create Smart Filter", systemImage: "plus")
        }
        .accessibilityIdentifier("smartFilters.toolbar.createButton")
      }
    }
    .overlay(alignment: .bottom) {
      if let toast = undoToast {
        HStack(spacing: Space.md) {
          Image(systemName: "checkmark.circle.fill")
            .catbirdSymbol(.compact)
            .foregroundStyle(theme.semantic(.success))
            .accessibilityHidden(true)
          Text(verbatim: toast.message)
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
          Spacer(minLength: 0)
          Button("Undo") {
            Task { await performUndo(toast) }
          }
          .buttonStyle(.catbird(.tonal, size: .sm))
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .catbirdGlass(.prominent, in: Radius.lg.shape)
        .padding(.horizontal, Space.screenMargin)
        .padding(.bottom, Space.lg)
      }
    }
    .sheet(item: $editingRule) { rule in
      SmartFilterEditorSheet(
        targetActorDID: rule.targetActorDID,
        actorName: displayName(for: rule.targetActorDID),
        existingRule: rule,
        onSaved: { updated in
          showUndoToast(
            message: String(localized: "Smart Filter updated.", comment: "Toast shown after editing a Smart Filter"),
            kind: .saved(updated: updated, previous: rule)
          )
          Task { await reloadRules() }
        }
      )
      .environment(appState)
    }
    .sheet(isPresented: $isCreatingFilter) {
      SmartFilterEditorSheet(
        targetActorDID: appState.userDID,
        actorName: String(localized: "All accounts in Home", comment: "Scope label when creating a Home-wide Smart Filter from Settings"),
        allowsTargetSelection: true,
        onSaved: { created in
          showUndoToast(
            message: String(localized: "Smart Filter active in Home.", comment: "Toast shown after creating a Smart Filter from Settings"),
            kind: .saved(updated: created, previous: nil)
          )
          Task { await reloadRules() }
        }
      )
      .environment(appState)
    }
    .task(id: appState.userDID) {
      await reloadRules()
    }
    .onReceive(NotificationCenter.default.publisher(for: .smartFiltersDidChange)) { notification in
      if let changedDID = notification.object as? String, changedDID != appState.userDID {
        return
      }
      Task { await reloadRules() }
    }
    .onDisappear {
      undoDismissTask?.cancel()
    }
  }

  private func displayName(for actorDID: String) -> String {
    if let resolved = actorNamesByDID[actorDID] {
      return resolved
    }
    if actorDID == appState.userDID || actorDID == FeedFilterRule.legacyEveryoneTarget {
      return String(localized: "All accounts in Home", comment: "Scope label when a Smart Filter targets all accounts in the Home feed")
    }
    return actorDID
  }

  @MainActor
  private func reloadRules() async {
    let loaded = await SmartFilterRuleStore.shared.rules(for: appState.userDID)
    rules = loaded.sorted { $0.createdAt > $1.createdAt }
    await resolveActorNames(for: rules)
  }

  @MainActor
  private func resolveActorNames(for rules: [FeedFilterRule]) async {
    guard let client = appState.atProtoClient else { return }
    let unresolvedDIDs = Array(
      Set(rules.map(\.targetActorDID))
        .filter {
          $0 != appState.userDID
            && $0 != FeedFilterRule.legacyEveryoneTarget
            && actorNamesByDID[$0] == nil
        }
    )
    guard !unresolvedDIDs.isEmpty else { return }
    let actors = unresolvedDIDs.prefix(25).compactMap { try? ATIdentifier(string: $0) }
    guard !actors.isEmpty else { return }

    do {
      let params = AppBskyActorGetProfiles.Parameters(actors: actors)
      let (code, output) = try await client.app.bsky.actor.getProfiles(input: params)
      guard (200..<300).contains(code), let profiles = output?.profiles else { return }
      for profile in profiles {
        let label = "@\(profile.handle.description)"
        actorNamesByDID[profile.did.didString()] = label
      }
    } catch {
      // Fall back gracefully to DIDs if offline or unavailable.
    }
  }

  @MainActor
  private func toggleRule(_ rule: FeedFilterRule, isEnabled: Bool) async {
    var updated = rule
    updated.isEnabled = isEnabled
    do {
      try await SmartFilterRuleStore.shared.save(updated)
      errorMessage = nil
      await reloadRules()
    } catch {
      Logger(subsystem: "blue.catbird", category: "SmartFiltersManagement")
        .error("Failed to update Smart Filter rule: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "update this filter", comment: "Action phrase when toggling a Smart Filter rule fails")
      )
    }
  }

  @MainActor
  private func deleteRule(_ rule: FeedFilterRule) async {
    do {
      try await SmartFilterRuleStore.shared.remove(id: rule.id, accountDID: rule.accountDID)
      errorMessage = nil
      await reloadRules()
      showUndoToast(
        message: String(localized: "Smart Filter deleted.", comment: "Toast shown after deleting a Smart Filter"),
        kind: .deleted(rule)
      )
    } catch {
      Logger(subsystem: "blue.catbird", category: "SmartFiltersManagement")
        .error("Failed to delete Smart Filter rule: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "delete this filter", comment: "Action phrase when deleting a Smart Filter rule fails")
      )
    }
  }

  @MainActor
  private func showUndoToast(message: String, kind: SmartFilterUndoKind) {
    let toast = SmartFilterUndoToast(message: message, kind: kind)
    undoToast = toast
    undoDismissTask?.cancel()
    undoDismissTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(4))
      guard !Task.isCancelled, undoToast?.id == toast.id else { return }
      undoToast = nil
    }
  }

  @MainActor
  private func performUndo(_ toast: SmartFilterUndoToast) async {
    undoDismissTask?.cancel()
    do {
      switch toast.kind {
      case .deleted(let rule):
        try await SmartFilterRuleStore.shared.save(rule)
      case .saved(let updated, let previous):
        if let previous {
          try await SmartFilterRuleStore.shared.save(previous)
        } else {
          try await SmartFilterRuleStore.shared.remove(id: updated.id, accountDID: updated.accountDID)
        }
      }
      undoToast = nil
      errorMessage = nil
      await reloadRules()
    } catch {
      Logger(subsystem: "blue.catbird", category: "SmartFiltersManagement")
        .error("Failed to undo Smart Filter change: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "undo this change", comment: "Action phrase when undoing a Smart Filter change fails")
      )
    }
  }
}

private enum SmartFilterUndoKind: Equatable {
  case deleted(FeedFilterRule)
  case saved(updated: FeedFilterRule, previous: FeedFilterRule?)
}

private struct SmartFilterUndoToast: Identifiable, Equatable {
  let id = UUID()
  let message: String
  let kind: SmartFilterUndoKind
}

private struct SmartFilterRuleRow: View {
  @Environment(\.catbirdTheme) private var theme
  let rule: FeedFilterRule
  let actorName: String
  let onToggle: (Bool) -> Void
  let onEdit: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      Button(action: onEdit) {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(verbatim: rule.displayText)
            .appFont(AppTextRole.body.weight(.medium))
            .foregroundStyle(rule.isEnabled ? theme.text(.primary) : theme.text(.secondary))
            .multilineTextAlignment(.leading)

          Text(SmartFilterRuleCompiler.confirmationSummary(for: rule, actorName: actorName))
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)

          FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
            CatbirdBadge(
              rule.isEnabled
                ? Text(LocalizedStringResource("Active", comment: "Badge showing a Smart Filter is currently active in Home"))
                : Text(LocalizedStringResource("Paused", comment: "Badge showing a Smart Filter is currently disabled")),
              tone: rule.isEnabled ? .success : .neutral
            )
            CatbirdBadge(
              Text(
                rule.effectiveAction == .hide
                  ? LocalizedStringResource("Hide", comment: "Badge showing a Smart Filter hides posts")
                  : LocalizedStringResource("Collapse", comment: "Badge showing a Smart Filter collapses posts")
              ),
              tone: rule.effectiveAction == .hide ? .warning : .info
            )
            CatbirdBadge(Text(verbatim: actorName), tone: .neutral)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      Toggle(
        isOn: Binding(
          get: { rule.isEnabled },
          set: { onToggle($0) }
        )
      ) {
        Text("Enable Smart Filter")
      }
      .labelsHidden()
      .accessibilityLabel(Text("Enable filter \(rule.displayText)", comment: "Accessibility label for Smart Filter toggle; variable is rule text"))
    }
    .padding(.vertical, Space.xs)
  }
}

private struct SmartFiltersInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

private struct SmartFiltersListStyleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.listStyle(.insetGrouped)
    #else
      content.listStyle(.inset)
    #endif
  }
}
