import SwiftUI

struct SmartFilterEditorSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  let targetActorDID: String
  let actorName: String
  let existingRule: FeedFilterRule?
  let onSaved: ((FeedFilterRule) -> Void)?

  @State private var ruleText: String
  @State private var selectedAction: FeedFilterAction
  @State private var proposal: FeedFilterRule?
  @State private var errorMessage: String?
  @State private var isSaving = false
  @State private var savedToastRule: FeedFilterRule?
  @State private var autoDismissTask: Task<Void, Never>?

  private struct PresetOption: Identifiable {
    let id: String
    let label: LocalizedStringResource
    let prompt: String
    let action: FeedFilterAction
  }

  private static let presets: [PresetOption] = [
    PresetOption(id: "replies", label: "Hide replies", prompt: "Hide replies from this person", action: .hide),
    PresetOption(id: "reposts", label: "Hide reposts", prompt: "Hide reposts from this person", action: .hide),
    PresetOption(id: "quotes", label: "Hide quote posts", prompt: "Hide quote posts from this person", action: .hide),
    PresetOption(id: "angry", label: "Collapse angry posts", prompt: "Collapse angry posts from this person", action: .collapse),
    PresetOption(id: "conflict", label: "Collapse conflict", prompt: "Collapse posts with active conflict from this person", action: .collapse)
  ]

  init(
    targetActorDID: String,
    actorName: String,
    existingRule: FeedFilterRule? = nil,
    onSaved: ((FeedFilterRule) -> Void)? = nil
  ) {
    self.targetActorDID = targetActorDID
    self.actorName = actorName
    self.existingRule = existingRule
    self.onSaved = onSaved
    _ruleText = State(initialValue: existingRule?.rawText ?? "")
    _selectedAction = State(initialValue: existingRule?.action ?? .hide)
    _proposal = State(initialValue: existingRule)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("e.g. Collapse angry posts from this person", text: $ruleText, axis: .vertical)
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

          VStack(alignment: .leading, spacing: Space.sm) {
            Text("Quick presets")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))

            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: Space.sm) {
                ForEach(Self.presets) { preset in
                  CatbirdChip(title: Text(preset.label), size: .sm) {
                    ruleText = preset.prompt
                    selectedAction = preset.action
                    compile()
                  }
                }
              }
              .padding(.vertical, Space.hairline)
            }
          }

          Text("Supported: replies, reposts, quote posts, topics, expressed tones, insults, conflict, sarcasm, and solicitation. Smart Filters apply only to Home.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        } header: {
          Text("Filter posts from \(actorName)")
        }

        if let proposal {
          Section("Catbird understood") {
            Text(SmartFilterRuleCompiler.confirmationSummary(for: proposal, actorName: actorName))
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

            Button {
              Task { await saveProposal(proposal) }
            } label: {
              Text(existingRule == nil ? "Save Filter" : "Update Filter")
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.catbird(.primary, size: .md, isLoading: isSaving))
            .disabled(isSaving)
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
            dismiss()
          }
        }
        ToolbarItem(placement: .primaryAction) {
          Button("Interpret") { compile() }
            .disabled(ruleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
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
      }
    }
  }

  private func compile() {
    do {
      proposal = try SmartFilterRuleCompiler.compileDeterministically(
        ruleText,
        accountDID: appState.userDID,
        targetActorDID: targetActorDID,
        preferredAction: selectedAction,
        existingID: existingRule?.id
      )
      errorMessage = nil
    } catch {
      proposal = nil
      errorMessage = error.localizedDescription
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
      errorMessage = error.localizedDescription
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
      errorMessage = error.localizedDescription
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
