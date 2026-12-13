import OSLog
import Petrel
import SwiftUI

struct SmartFilterEditorSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  let targetActorDID: String
  let actorName: String
  let existingRule: FeedFilterRule?
  let allowsTargetSelection: Bool
  let onSaved: ((FeedFilterRule) -> Void)?

  private enum TargetScope: String, CaseIterable {
    case homeWide
    case specificAccount
  }

  @State private var ruleText: String
  @State private var selectedAction: FeedFilterAction
  @State private var targetScope: TargetScope
  @State private var selectedActorDID: String
  @State private var selectedActorName: String
  @State private var accountSearchQuery: String = ""
  @State private var accountSearchResults: [AppBskyActorDefs.ProfileViewBasic] = []
  @State private var isSearchingAccounts = false
  @State private var accountSearchTask: Task<Void, Never>?
  @State private var proposal: FeedFilterRule?
  @State private var errorMessage: String?
  @State private var isSaving = false
  @State private var savedToastRule: FeedFilterRule?
  @State private var autoDismissTask: Task<Void, Never>?

  private struct PresetOption: Identifiable {
    let id: String
    let label: LocalizedStringResource
    let accountPrompt: String
    let homePrompt: String
    let action: FeedFilterAction
  }

  private static let presets: [PresetOption] = [
    PresetOption(id: "replies", label: "Hide replies", accountPrompt: "Hide replies from this person", homePrompt: "Hide replies", action: .hide),
    PresetOption(id: "reposts", label: "Hide reposts", accountPrompt: "Hide reposts from this person", homePrompt: "Hide reposts", action: .hide),
    PresetOption(id: "quotes", label: "Hide quote posts", accountPrompt: "Hide quote posts from this person", homePrompt: "Hide quote posts", action: .hide),
    PresetOption(id: "angry", label: "Collapse angry posts", accountPrompt: "Collapse angry posts from this person", homePrompt: "Collapse angry posts", action: .collapse),
    PresetOption(id: "conflict", label: "Collapse arguments", accountPrompt: "Collapse arguments from this person", homePrompt: "Collapse arguments", action: .collapse)
  ]

  init(
    targetActorDID: String,
    actorName: String,
    existingRule: FeedFilterRule? = nil,
    allowsTargetSelection: Bool = false,
    onSaved: ((FeedFilterRule) -> Void)? = nil
  ) {
    self.targetActorDID = targetActorDID
    self.actorName = actorName
    self.existingRule = existingRule
    self.allowsTargetSelection = allowsTargetSelection
    self.onSaved = onSaved
    _ruleText = State(initialValue: existingRule?.rawText ?? "")
    _selectedAction = State(initialValue: existingRule?.action ?? .hide)
    _targetScope = State(initialValue: allowsTargetSelection ? .homeWide : .specificAccount)
    _selectedActorDID = State(initialValue: targetActorDID)
    _selectedActorName = State(initialValue: actorName)
    _proposal = State(initialValue: existingRule)
  }

  private var effectiveTargetDID: String {
    if allowsTargetSelection && targetScope == .homeWide {
      return appState.userDID
    }
    return selectedActorDID
  }

  private var effectiveTargetName: String {
    if allowsTargetSelection && targetScope == .homeWide {
      return String(localized: "all accounts in Home", comment: "Target description for a Home-wide Smart Filter")
    }
    return selectedActorName
  }

  private var isSpecificAccountUnchosen: Bool {
    allowsTargetSelection && targetScope == .specificAccount && selectedActorDID == appState.userDID
  }

  var body: some View {
    NavigationStack {
      Form {
        if allowsTargetSelection {
          Section {
            Picker("Applies to", selection: $targetScope) {
              Text("All accounts in Home").tag(TargetScope.homeWide)
              Text("Specific account").tag(TargetScope.specificAccount)
            }
            .pickerStyle(.segmented)
            .onChange(of: targetScope) { _, newScope in
              if newScope == .homeWide {
                selectedActorDID = appState.userDID
                selectedActorName = String(localized: "All accounts in Home", comment: "Scope label for Home-wide Smart Filter")
                accountSearchQuery = ""
                accountSearchResults = []
              }
              if proposal != nil {
                proposal = nil
              }
            }

            if targetScope == .specificAccount {
              if selectedActorDID != appState.userDID {
                HStack(spacing: Space.sm) {
                  CatbirdBadge(Text(verbatim: selectedActorName), systemImage: "person.fill", tone: .accent)
                  Spacer(minLength: Space.xs)
                  Button("Change") {
                    selectedActorDID = appState.userDID
                    selectedActorName = String(localized: "All accounts in Home", comment: "Scope label when resetting target account")
                    proposal = nil
                  }
                  .buttonStyle(.catbird(.quiet, size: .sm))
                }
              } else {
                CatbirdTextField(
                  text: $accountSearchQuery,
                  prompt: String(localized: "Search handle or name (e.g. @alice.bsky.social)", comment: "Search prompt for selecting a Smart Filter target account"),
                  leadingSystemImage: "magnifyingglass",
                  autocorrectionDisabled: true,
                  submitLabel: .search
                )
                .onChange(of: accountSearchQuery) { _, newValue in
                  scheduleAccountSearch(query: newValue)
                }

                if isSearchingAccounts {
                  HStack(spacing: Space.sm) {
                    ProgressView()
                      .controlSize(.small)
                    Text("Searching accounts…")
                      .appFont(AppTextRole.caption)
                      .foregroundStyle(theme.text(.secondary))
                  }
                } else {
                  ForEach(accountSearchResults, id: \.did) { profile in
                    Button {
                      selectedActorDID = profile.did.didString()
                      selectedActorName = "@\(profile.handle.description)"
                      accountSearchQuery = ""
                      accountSearchResults = []
                      if proposal != nil { compile() }
                    } label: {
                      HStack(spacing: Space.md) {
                        CatbirdAvatar(
                          url: profile.avatar.flatMap { URL(string: $0.uriString()) },
                          displayName: profile.displayName ?? profile.handle.description,
                          handle: profile.handle.description,
                          size: AvatarSize.sm,
                          did: profile.did.didString()
                        )
                        VStack(alignment: .leading, spacing: Space.hairline) {
                          Text(profile.displayName ?? profile.handle.description)
                            .appFont(AppTextRole.subheadline.weight(.semibold))
                            .foregroundStyle(theme.text(.primary))
                            .lineLimit(1)
                          Text(verbatim: "@\(profile.handle.description)")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.secondary))
                            .lineLimit(1)
                        }
                        Spacer(minLength: Space.xs)
                      }
                      .frame(minHeight: ControlHeight.minHitTarget)
                      .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                  }
                }
              }
            }
          } header: {
            Text("Who to filter")
          } footer: {
            Text(
              targetScope == .homeWide
                ? "Applies to posts from other accounts in your Home feed (your own posts are never hidden)."
                : "Applies only to posts or reposts from the chosen account in your Home feed."
            )
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
          }
        }

        Section {
          TextField(
            allowsTargetSelection && targetScope == .homeWide
              ? "e.g. Hide reposts or Collapse angry posts"
              : "e.g. Collapse angry posts from this person",
            text: $ruleText,
            axis: .vertical
          )
            .appFont(AppTextRole.body)
            .lineLimit(2...5)
            .onChange(of: ruleText) { _, newValue in
              let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
              if proposal?.rawText != trimmed {
                proposal = nil
              }
              errorMessage = nil
            }

          Picker("When matched", selection: $selectedAction) {
            Text("Hide").tag(FeedFilterAction.hide)
            Text("Collapse").tag(FeedFilterAction.collapse)
          }
          .pickerStyle(.segmented)
          .onChange(of: selectedAction) { _, _ in
            if proposal != nil {
              compile()
            }
          }

          Text(
            selectedAction == .hide
              ? "Hide removes matching posts from Home. Rules about how a post is written (arguing, insults, sarcasm, asking for things) always collapse, so you can still tap to read it."
              : "Collapse folds matching posts behind a tap-to-reveal notice in Home instead of removing them."
          )
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)

          VStack(alignment: .leading, spacing: Space.sm) {
            Text("Quick presets")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))

            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: Space.sm) {
                ForEach(Self.presets) { preset in
                  CatbirdChip(title: Text(preset.label), size: .sm) {
                    ruleText = (allowsTargetSelection && targetScope == .homeWide)
                      ? preset.homePrompt
                      : preset.accountPrompt
                    selectedAction = preset.action
                    compile()
                  }
                }
              }
              .padding(.vertical, Space.hairline)
            }
          }

          Text("You can filter replies, reposts, quote posts, topics (like “posts about sports”), tone (like angry or sad), arguments, insults, sarcasm and posts asking for things. Smart Filters run on this device and apply only to Home.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        } header: {
          Text("Filter posts from \(effectiveTargetName)")
        }

        if let proposal {
          Section("Catbird understood") {
            Text(SmartFilterRuleCompiler.confirmationSummary(for: proposal, actorName: effectiveTargetName))
              .appFont(AppTextRole.subheadline.weight(.medium))
              .foregroundStyle(theme.text(.primary))
              .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: Space.xs) {
              ForEach(SmartFilterRuleCompiler.predicateDescriptions(for: proposal), id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                  Image(systemName: "checkmark.circle.fill")
                    .catbirdSymbol(.inline)
                    .foregroundStyle(theme.accentChrome)
                    .accessibilityHidden(true)
                  Text(verbatim: line)
                    .appFont(AppTextRole.footnote)
                    .foregroundStyle(theme.text(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                }
              }
            }
            .padding(.vertical, Space.xs)

            Text("Turns on immediately in your Home feed on this device once saved. You can pause or delete it anytime in Settings → Feeds → Smart Filters.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)

            Button {
              Task { await saveProposal(proposal) }
            } label: {
              Text(existingRule == nil ? "Save Filter" : "Update Filter")
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.catbird(.primary, size: .md, isLoading: isSaving))
            .disabled(isSaving || isSpecificAccountUnchosen)
            .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.lg, bottom: Space.sm, trailing: Space.lg))
          }
        }

        if let errorMessage {
          Section {
            CatbirdNotice(tone: .error, message: Text(verbatim: errorMessage))
              .listRowInsets(EdgeInsets())
              .listRowBackground(Color.clear)
          }
        }
      }
      .navigationTitle(existingRule == nil ? "Smart Filter" : "Edit Smart Filter")
      .modifier(SmartFilterInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            autoDismissTask?.cancel()
            accountSearchTask?.cancel()
            dismiss()
          }
        }
        ToolbarItem(placement: .primaryAction) {
          Button("Interpret") { compile() }
            .disabled(ruleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving || isSpecificAccountUnchosen)
        }
      }
      .overlay(alignment: .bottom) {
        if let savedRule = savedToastRule {
          HStack(spacing: Space.md) {
            Image(systemName: "checkmark.circle.fill")
              .catbirdSymbol(.compact)
              .foregroundStyle(theme.semantic(.success))
              .accessibilityHidden(true)
            Text("Smart Filter saved.")
              .appFont(AppTextRole.subheadline.weight(.medium))
              .foregroundStyle(theme.text(.primary))
            Spacer(minLength: 0)
            Button("Undo") {
              Task { await undoSavedRule(savedRule) }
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
      .onDisappear {
        autoDismissTask?.cancel()
        accountSearchTask?.cancel()
      }
    }
  }

  private func scheduleAccountSearch(query: String) {
    accountSearchTask?.cancel()
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2 else {
      accountSearchResults = []
      isSearchingAccounts = false
      return
    }
    accountSearchTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled, let client = appState.atProtoClient else { return }
      isSearchingAccounts = true
      defer { isSearchingAccounts = false }
      do {
        let (code, output) = try await client.app.bsky.actor.searchActorsTypeahead(
          input: .init(q: trimmed, limit: 8)
        )
        guard !Task.isCancelled else { return }
        if (200..<300).contains(code), let actors = output?.actors {
          accountSearchResults = actors
        }
      } catch {
        // Leave existing results cleared on transient search failure.
      }
    }
  }

  private func compile() {
    guard !isSpecificAccountUnchosen else {
      proposal = nil
      errorMessage = String(localized: "Choose a specific account above, or switch to All accounts in Home.", comment: "Validation error when Specific account is selected without picking an account")
      return
    }
    do {
      proposal = try SmartFilterRuleCompiler.compileDeterministically(
        ruleText,
        accountDID: appState.userDID,
        targetActorDID: effectiveTargetDID,
        preferredAction: selectedAction,
        existingID: existingRule?.id
      )
      errorMessage = nil
    } catch {
      Logger(subsystem: "blue.catbird", category: "SmartFilterEditor")
        .error("Failed to compile Smart Filter rule: \(error.localizedDescription, privacy: .public)")
      proposal = nil
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "create this filter rule", comment: "Action phrase when compiling a Smart Filter rule fails")
      )
    }
  }

  @MainActor
  private func saveProposal(_ rule: FeedFilterRule) async {
    guard !isSaving else { return }
    isSaving = true
    errorMessage = nil
    defer { isSaving = false }

    do {
      var ruleToSave = rule
      if let existingRule {
        ruleToSave.isEnabled = existingRule.isEnabled
      }
      try await SmartFilterRuleStore.shared.save(ruleToSave)
      if let onSaved {
        onSaved(ruleToSave)
        dismiss()
      } else {
        savedToastRule = ruleToSave
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor in
          try? await Task.sleep(for: .seconds(3.5))
          guard !Task.isCancelled, savedToastRule?.id == ruleToSave.id else { return }
          dismiss()
        }
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "SmartFilterEditor")
        .error("Failed to save Smart Filter rule: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "save this filter", comment: "Action phrase when saving a Smart Filter rule fails")
      )
    }
  }

  @MainActor
  private func undoSavedRule(_ rule: FeedFilterRule) async {
    autoDismissTask?.cancel()
    do {
      if let existingRule {
        try await SmartFilterRuleStore.shared.save(existingRule)
      } else {
        try await SmartFilterRuleStore.shared.remove(id: rule.id, accountDID: rule.accountDID)
      }
      savedToastRule = nil
    } catch {
      Logger(subsystem: "blue.catbird", category: "SmartFilterEditor")
        .error("Failed to undo Smart Filter rule save: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "undo that change", comment: "Action phrase when undoing a Smart Filter save fails")
      )
    }
  }
}

private struct SmartFilterInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
