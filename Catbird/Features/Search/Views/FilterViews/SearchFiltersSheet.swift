import SwiftUI

/// Structured sheet for the API-supported post search filters (G02). The choices people change
/// most come first, so the half-height sheet shows them; the filters that need typing follow.
public struct SearchFiltersSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.locale) private var locale

  public let initialState: SearchFilterState
  public let onApply: (SearchFilterState) -> Void
  @State private var draft: SearchFilterState

  public init(initialState: SearchFilterState, onApply: @escaping (SearchFilterState) -> Void) {
    self.initialState = initialState
    self.onApply = onApply
    _draft = State(initialValue: initialState)
  }

  private var sortedLanguages: [LanguageOption] {
    LanguageOption.supportedLanguages.sorted {
      if $0.isPreferred != $1.isPreferred { return $0.isPreferred }
      return $0.localizedName(in: locale).localizedStandardCompare($1.localizedName(in: locale)) == .orderedAscending
    }
  }

  public var body: some View {
    NavigationStack {
      Form {
        Group {
          choicesSection
          contentSection
          Group {
            peopleSection
            linksSection
            hashtagsSection
          }
          .platformTextInputCapitalization(.never)
          topicSection
          resetSection
        }
        .listRowBackground(Color.dynamicGroupedRowBackground(appState.themeManager, currentScheme: colorScheme))
      }
      .scrollContentBackground(.hidden)
      .background(Color.dynamicGroupedBackground(appState.themeManager, currentScheme: colorScheme))
      .navigationTitle("Filters")
      .modifier(SearchFiltersTitleStyle())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Apply") {
            guard draft.isValid else { return }
            onApply(draft)
            dismiss()
          }
          .disabled(!draft.isValid)
        }
      }
    }
    .modifier(SearchFiltersSheetHeight())
  }
}

// MARK: - Choices

extension SearchFiltersSheet {
  private var choicesSection: some View {
    Section {
      Picker("Date range", selection: $draft.dateRange) {
        ForEach(SearchDateRange.allCases) { range in
          Text(range.localizedDisplayName).tag(range)
        }
      }
      .onChange(of: draft.dateRange) { _, range in
        draft.selectDateRange(range)
      }

      if draft.dateRange == .custom {
        DatePicker(
          "Start date",
          selection: Binding(
            get: { draft.customStartDate ?? Date() },
            set: { draft.customStartDate = $0 }
          ), displayedComponents: .date)
        DatePicker(
          "End date",
          selection: Binding(
            get: { draft.customEndDate ?? Date() },
            set: { draft.customEndDate = $0 }
          ), displayedComponents: .date)
      }

      Picker("Language", selection: $draft.language) {
        Text("Any language", comment: "Search filter option to include posts in any language").tag(String?.none)
        ForEach(sortedLanguages) { language in
          Text(language.localizedName(in: locale)).tag(String?.some(language.code))
        }
      }

      Picker("Replies", selection: $draft.replyMode) {
        ForEach(SearchReplyMode.allCases) { mode in
          Text(mode.localizedDisplayName).tag(mode)
        }
      }
    } footer: {
      Text(
        "Post filters narrow Top and Latest post results. People, Feeds, and Packs remain available in the search scope bar."
      )
    }
  }

  private var contentSection: some View {
    Section("Content & Audience") {
      Toggle("Media only", isOn: $draft.hasMedia)
      Toggle("Video only", isOn: $draft.hasVideo)
      Toggle("From following only", isOn: $draft.following)
    }
  }

  private var resetSection: some View {
    Section {
      Button("Reset Filters") {
        draft.reset()
      }
      .disabled(draft.activeFilterCount == 0)
      .frame(maxWidth: .infinity)
    }
  }
}

// MARK: - Typed Filters

extension SearchFiltersSheet {
  private static let exampleHandle = "alice.bsky.social"
  private static let exampleDomain = "nytimes.com"
  private static let exampleURL = "https://example.com/page"
  private static let exampleHashtag = "swift"

  private var peopleSection: some View {
    Section("People & Accounts") {
      SearchFilterField(
        title: "Author", example: Self.exampleHandle,
        value: $draft.author, error: draft.authorValidationError)
      SearchFilterField(
        title: "Mentions", example: Self.exampleHandle,
        value: $draft.mentions, error: draft.mentionsValidationError)
      SearchFilterField(
        title: "Exclude Author", example: Self.exampleHandle,
        value: $draft.excludeAuthor, error: draft.excludeAuthorValidationError)
      SearchFilterField(
        title: "Exclude Mentions", example: Self.exampleHandle,
        value: $draft.excludeMentions, error: draft.excludeMentionsValidationError)
    }
  }

  private var linksSection: some View {
    Section("Domain & Links") {
      SearchFilterField(
        title: "Domain", example: Self.exampleDomain,
        value: $draft.domain, error: draft.domainValidationError)
      SearchFilterField(
        title: "URL", example: Self.exampleURL,
        value: $draft.url, error: draft.urlValidationError)
      SearchFilterField(
        title: "Exclude Domain", example: Self.exampleDomain,
        value: $draft.excludeDomain, error: draft.excludeDomainValidationError)
      SearchFilterField(
        title: "Exclude URL", example: Self.exampleURL,
        value: $draft.excludeURL, error: draft.excludeURLValidationError)
    }
  }

  private var hashtagsSection: some View {
    Section {
      SearchFilterField(title: "Hashtags", example: Self.exampleHashtag, value: $draft.hashtag)
      SearchFilterField(title: "Exclude Hashtag", example: Self.exampleHashtag, value: $draft.excludeHashtag)
    }
  }

  private var topicSection: some View {
    Section {
      SearchFilterField(title: "Topic", example: "science", value: $draft.topic)
      if !draft.isValidTopic {
        CatbirdNotice(tone: .warning, message: "Choose a shorter topic. Topics can have up to 100 characters.")
      }
    } footer: {
      Text("Only show posts whose author selected this topic.")
    }
  }
}

/// A filter's text field with its name above it, so a filled-in field still says what it filters.
private struct SearchFilterField: View {
  let title: LocalizedStringKey
  var example = ""
  @Binding var value: String?
  var error: String?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(title)
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)

      TextField(text: text, prompt: Text(verbatim: example)) {
        Text(title)
      }
      .labelsHidden()
      .appFont(AppTextRole.body)
      .autocorrectionDisabled()

      if let error {
        Text(error)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.semantic(.danger))
      }
    }
    .padding(.vertical, Space.xs)
  }

  /// An empty field stores no filter.
  private var text: Binding<String> {
    Binding(
      get: { value ?? "" },
      set: { value = $0.isEmpty ? nil : $0 }
    )
  }
}

// MARK: - Platform

private struct SearchFiltersTitleStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

private struct SearchFiltersSheetHeight: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    #else
      content
    #endif
  }
}
