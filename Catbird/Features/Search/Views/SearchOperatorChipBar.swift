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
  let onUpdateQuery: (String) -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  @State private var activeDateOperator: SearchOperatorToken?
  @State private var selectedDate = Date()
  @State private var isShowingLanguagePicker = false
  @State private var recentLanguageCodes: [String] = SearchOperatorRecentLanguages.load()
  @State private var handleSuggestions: [AppBskyActorDefs.ProfileViewBasic] = []
  @State private var isLoadingHandles = false

  private var activeHandleContext: SearchOperatorHandleContext? {
    SearchOperatorQueryEditor.activeHandleContext(in: searchText)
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

      if let handleContext = activeHandleContext {
        SearchOperatorHandleSuggestionsRow(
          context: handleContext,
          searchText: searchText,
          isSignedIn: isSignedIn,
          isLoading: isLoadingHandles,
          suggestions: handleSuggestions,
          recentProfiles: recentProfiles,
          onUpdateQuery: onUpdateQuery
        )
        .catbirdTransition(.opacity)
      } else if let dateOperator = activeDateOperator {
        SearchOperatorDatePickerCard(
          token: dateOperator,
          selectedDate: $selectedDate,
          onApply: {
            let updated = SearchOperatorQueryEditor.applyDate(
              selectedDate,
              for: dateOperator,
              into: searchText
            )
            activeDateOperator = nil
            onUpdateQuery(updated)
          },
          onDismiss: { activeDateOperator = nil }
        )
        .catbirdTransition(.opacity)
      } else if isShowingLanguagePicker {
        SearchOperatorLanguagePickerRow(
          options: languageOptions,
          onSelect: { code in
            SearchOperatorRecentLanguages.record(code)
            recentLanguageCodes = SearchOperatorRecentLanguages.load()
            isShowingLanguagePicker = false
            onUpdateQuery(SearchOperatorQueryEditor.applyLanguageCode(code, into: searchText))
          },
          onDismiss: { isShowingLanguagePicker = false }
        )
        .catbirdTransition(.opacity)
      }
    }
    .padding(.vertical, Space.xs)
    .background(theme.surface(.canvas))
    .overlay(alignment: .bottom) {
      CatbirdHairline(extent: .fullWidth)
    }
    .catbirdAnimation(Motion.enter, value: activeHandleContext)
    .catbirdAnimation(Motion.enter, value: activeDateOperator)
    .catbirdAnimation(Motion.enter, value: isShowingLanguagePicker)
    .task(id: activeHandleContext) {
      await loadHandleSuggestions(for: activeHandleContext)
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

  private func isTokenSelected(_ token: SearchOperatorToken) -> Bool {
    if token.isDateOperator && activeDateOperator == token { return true }
    if token.isLanguageOperator && isShowingLanguagePicker { return true }
    if token.isHandleOperator && activeHandleContext?.operatorToken == token { return true }
    return SearchOperatorQueryEditor.containsOperator(token, in: searchText)
  }

  private func handleOperatorTap(_ token: SearchOperatorToken) {
    switch token {
    case .since, .until:
      isShowingLanguagePicker = false
      activeDateOperator = (activeDateOperator == token) ? nil : token
    case .lang:
      activeDateOperator = nil
      isShowingLanguagePicker.toggle()
    case .from, .mentions, .domain, .hasMedia, .hasLinks:
      activeDateOperator = nil
      isShowingLanguagePicker = false
      onUpdateQuery(SearchOperatorQueryEditor.insertOperator(token, into: searchText))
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
