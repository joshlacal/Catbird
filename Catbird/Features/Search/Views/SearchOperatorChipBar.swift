//
//  SearchOperatorChipBar.swift
//  Catbird
//
//  Horizontal tappable Search operator CatbirdChip bar shown below the Search field
//  when focused, with inline handle typeahead (+ from:me), compact YYYY-MM-DD date
//  picker for since:/until:, and ISO language code picker for lang:.
//

import Petrel
import SwiftUI

struct SearchOperatorChipBar: View {
  let searchText: String
  let isSignedIn: Bool
  let recentProfiles: [RecentProfileSearch]
  let client: ATProtoClient?
  let primaryLanguageSetting: String?
  @Binding var isPickerActive: Bool
  let onUpdateQuery: (String) -> Void
  let onDismissPicker: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  @State private var activePicker: SearchOperatorActivePicker
  @State private var selectedDate = Date()
  @State private var recentLanguageCodes: [String] = SearchOperatorRecentLanguages.load()
  @State private var handleSuggestions: [AppBskyActorDefs.ProfileViewBasic] = []
  @State private var isLoadingHandles = false

  init(
    searchText: String,
    isSignedIn: Bool,
    recentProfiles: [RecentProfileSearch],
    client: ATProtoClient?,
    primaryLanguageSetting: String?,
    isPickerActive: Binding<Bool> = .constant(false),
    onUpdateQuery: @escaping (String) -> Void,
    onDismissPicker: (() -> Void)? = nil
  ) {
    self.searchText = searchText
    self.isSignedIn = isSignedIn
    self.recentProfiles = recentProfiles
    self.client = client
    self.primaryLanguageSetting = primaryLanguageSetting
    self._isPickerActive = isPickerActive
    self.onUpdateQuery = onUpdateQuery
    self.onDismissPicker = onDismissPicker
    self._activePicker = State(initialValue: SearchOperatorActivePicker.initial(for: searchText))
  }

  private var languageOptions: [SearchOperatorLanguageOption] {
    SearchOperatorQueryEditor.suggestedLanguages(
      recentCodes: recentLanguageCodes,
      primarySetting: primaryLanguageSetting,
      locale: locale
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      operatorChipStrip

      switch activePicker {
      case .none:
        EmptyView()
      case .handle(let handleContext):
        SearchOperatorHandleSuggestionsRow(
          context: handleContext,
          searchText: searchText,
          isSignedIn: isSignedIn,
          isLoading: isLoadingHandles,
          suggestions: handleSuggestions,
          recentProfiles: recentProfiles,
          onUpdateQuery: { updated in
            setActivePicker(.none)
            onUpdateQuery(updated)
          }
        )
        .catbirdTransition(.opacity)
      case .date(let dateOperator):
        SearchOperatorDatePickerCard(
          token: dateOperator,
          selectedDate: $selectedDate,
          onApply: {
            let updated = SearchOperatorQueryEditor.applyDate(
              selectedDate,
              for: dateOperator,
              into: searchText
            )
            setActivePicker(.none)
            onUpdateQuery(updated)
          },
          onDismiss: {
            setActivePicker(.none)
            onDismissPicker?()
          }
        )
        .catbirdTransition(.opacity)
      case .language:
        SearchOperatorLanguagePickerRow(
          options: languageOptions,
          onSelect: { code in
            SearchOperatorRecentLanguages.record(code)
            recentLanguageCodes = SearchOperatorRecentLanguages.load()
            setActivePicker(.none)
            onUpdateQuery(SearchOperatorQueryEditor.applyLanguageCode(code, into: searchText))
          },
          onDismiss: {
            setActivePicker(.none)
            onDismissPicker?()
          }
        )
        .catbirdTransition(.opacity)
      }
    }
    .padding(.vertical, Space.xs)
    .background(theme.surface(.canvas))
    .overlay(alignment: .bottom) {
      CatbirdHairline(extent: .fullWidth)
    }
    .catbirdAnimation(Motion.enter, value: activePicker)
    .onAppear {
      setActivePicker(activePicker.syncing(withQuery: searchText))
    }
    .onDisappear {
      isPickerActive = false
    }
    .onChange(of: searchText) { _, newText in
      setActivePicker(activePicker.syncing(withQuery: newText))
    }
    .task(id: activePicker.handleContext) {
      await loadHandleSuggestions(for: activePicker.handleContext)
    }
    .accessibilityIdentifier("search.operatorChipBar")
  }

  private var operatorChipStrip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(SearchOperatorToken.allCases) { token in
          CatbirdChip(
            title: Text(verbatim: token.displayLabel),
            systemImage: token.systemImage,
            hue: token.hue,
            isSelected: isTokenSelected(token),
            size: .md
          ) {
            handleOperatorTap(token)
          }
          .accessibilityIdentifier("search.operatorChip.\(token.rawValue)")
          .accessibilityLabel(Self.accessibilityLabel(for: token))
        }
      }
      .padding(.horizontal, Space.screenMargin)
    }
  }

  private func setActivePicker(_ next: SearchOperatorActivePicker) {
    activePicker = next
    isPickerActive = next.isActive
  }

  private func isTokenSelected(_ token: SearchOperatorToken) -> Bool {
    SearchOperatorQueryEditor.isTokenSelected(
      token,
      activePicker: activePicker,
      in: searchText
    )
  }

  private func handleOperatorTap(_ token: SearchOperatorToken) {
    let previous = activePicker
    let transition = activePicker.transitioningOnTap(of: token, query: searchText)
    setActivePicker(transition.activePicker)
    if let updatedQuery = transition.updatedQuery {
      onUpdateQuery(updatedQuery)
    } else if previous.isActive && !transition.activePicker.isActive {
      onDismissPicker?()
    }
  }

  private func loadHandleSuggestions(for context: SearchOperatorHandleContext?) async {
    guard let context else {
      handleSuggestions = []
      isLoadingHandles = false
      return
    }
    let query = context.partialHandle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty, let client else {
      handleSuggestions = []
      isLoadingHandles = false
      return
    }

    isLoadingHandles = true
    defer { isLoadingHandles = false }

    try? await Task.sleep(for: .milliseconds(150))
    guard !Task.isCancelled else { return }

    do {
      let params = AppBskyActorSearchActorsTypeahead.Parameters(q: query, limit: 6)
      let (code, response) = try await client.app.bsky.actor.searchActorsTypeahead(input: params)
      guard !Task.isCancelled else { return }
      handleSuggestions = (200..<300).contains(code) ? (response?.actors ?? []) : []
    } catch {
      guard !Task.isCancelled else { return }
      handleSuggestions = []
    }
  }

  private static func accessibilityLabel(for token: SearchOperatorToken) -> Text {
    switch token {
    case .from:
      Text("Filter by author, from:", comment: "Accessibility label for search operator chip from:")
    case .mentions:
      Text("Filter by mention, mentions:", comment: "Accessibility label for search operator chip mentions:")
    case .since:
      Text("Filter by start date, since:", comment: "Accessibility label for search operator chip since:")
    case .until:
      Text("Filter by end date, until:", comment: "Accessibility label for search operator chip until:")
    case .lang:
      Text("Filter by language, lang:", comment: "Accessibility label for search operator chip lang:")
    case .domain:
      Text("Filter by domain, domain:", comment: "Accessibility label for search operator chip domain:")
    case .hasMedia:
      Text("Filter posts with media, has:media", comment: "Accessibility label for search operator chip has:media")
    case .hasLinks:
      Text("Filter posts with links, has:links", comment: "Accessibility label for search operator chip has:links")
    }
  }
}
