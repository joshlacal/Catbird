import SwiftUI

/// Inline `Search in Chat` bar displayed directly beneath the conversation header on iOS and macOS.
///
/// Mirrors the approved Stitch layout: capsule query field with clear button, tabular match counter
/// (`2 of 7`), up/down step chevrons, plain `Done` action, and optional Bluesky `Load older messages`
/// extension row when searching loaded DM history.
struct ChatInlineSearchBar: View {
  @Environment(\.catbirdTheme) private var theme
  @Bindable var state: ChatInConversationSearchState
  let onQueryChanged: (String) -> Void
  let onStepPrevious: () -> Void
  let onStepNext: () -> Void
  let onLoadOlderHistory: (() -> Void)?
  let onDone: () -> Void

  @FocusState private var isFieldFocused: Bool

  init(
    state: ChatInConversationSearchState,
    onQueryChanged: @escaping (String) -> Void,
    onStepPrevious: @escaping () -> Void,
    onStepNext: @escaping () -> Void,
    onLoadOlderHistory: (() -> Void)? = nil,
    onDone: @escaping () -> Void
  ) {
    self.state = state
    self.onQueryChanged = onQueryChanged
    self.onStepPrevious = onStepPrevious
    self.onStepNext = onStepNext
    self.onLoadOlderHistory = onLoadOlderHistory
    self.onDone = onDone
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.sm) {
        searchField
        matchNavigationControls
        doneButton
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.sm)

      if let onLoadOlderHistory, state.canLoadOlderHistory, state.hasActiveQuery {
        CatbirdHairline(extent: .fullWidth)
        olderHistoryRow(action: onLoadOlderHistory)
      }

      CatbirdHairline(extent: .fullWidth)
    }
    .background(theme.surface(.canvas))
    .onAppear {
      isFieldFocused = true
    }
    .onChange(of: state.query) { _, newValue in
      onQueryChanged(newValue)
    }
  }

  private var searchField: some View {
    HStack(spacing: Space.xs) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)

      TextField(
        String(localized: "Search in chat", comment: "Placeholder in inline chat search bar"),
        text: $state.query
      )
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.primary))
      .textFieldStyle(.plain)
      .focused($isFieldFocused)
      .submitLabel(.search)
      .onSubmit {
        onQueryChanged(state.query)
      }
      .accessibilityIdentifier("chatSearch.input")

      if !state.query.isEmpty {
        Button {
          state.clearQuery()
          isFieldFocused = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(theme.text(.tertiary))
            .frame(minWidth: ControlHeight.sm, minHeight: ControlHeight.sm)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Clear search", comment: "Clears in-chat search text"))
        .accessibilityIdentifier("chatSearch.clear")
      }
    }
    .padding(.horizontal, Space.md)
    .frame(minHeight: ControlHeight.sm)
    .background(theme.surface(.grouped), in: Radius.capsule)
    .overlay(
      Radius.capsule
        .strokeBorder(theme.border(.subtle))
    )
  }

  private var matchNavigationControls: some View {
    HStack(spacing: Space.xs) {
      if !state.matchCounterLabel.isEmpty {
        Text(state.matchCounterLabel)
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(theme.text(.secondary))
          .accessibilityIdentifier("chatSearch.counter")
      }

      Button(action: onStepPrevious) {
        Image(systemName: "chevron.up")
          .foregroundStyle(state.canStep ? theme.accentText : theme.text(.disabled))
          .frame(minWidth: ControlHeight.sm, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!state.canStep)
      .accessibilityLabel(String(localized: "Previous match", comment: "Step to older chat search match"))
      .accessibilityIdentifier("chatSearch.previous")

      Button(action: onStepNext) {
        Image(systemName: "chevron.down")
          .foregroundStyle(state.canStep ? theme.accentText : theme.text(.disabled))
          .frame(minWidth: ControlHeight.sm, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!state.canStep)
      .accessibilityLabel(String(localized: "Next match", comment: "Step to newer chat search match"))
      .accessibilityIdentifier("chatSearch.next")
    }
  }

  private var doneButton: some View {
    Button(action: onDone) {
      Text("Done", comment: "Closes inline chat search bar")
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.accentText)
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("chatSearch.done")
  }

  private func olderHistoryRow(action: @escaping () -> Void) -> some View {
    HStack(spacing: Space.sm) {
      Text("Searching loaded messages", comment: "Notice that Bluesky DM search covers loaded pages")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
      Spacer(minLength: Space.sm)
      if state.isLoadingOlderHistory {
        ProgressView()
          .controlSize(.small)
      } else {
        Button(action: action) {
          Text("Load older messages", comment: "Loads one older page of Bluesky DM history for search")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.accentText)
            .frame(minHeight: ControlHeight.sm)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chatSearch.loadOlder")
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.xs)
  }
}
