import AVFoundation
import AVKit
import NukeUI
import Petrel
import SwiftUI

// MARK: - GIF Picker View

struct GifPickerView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) var theme
  @State var searchText = ""
  @State var gifs: [TenorGif] = []
  @State var categories: [TenorCategory] = []
  @State var suggestions: [String] = []
  @State var isLoading = false
  @State var isLoadingMore = false
  @State var hasSearched = false
  @State var nextCursor: String?
  @State var currentQuery: String?
  @State private var selectedCategory: TenorCategory?
  @State var showingSearch = false
  @State var searchTask: Task<Void, Never>?
  @State private var suppressAutocompleteForText: String?
  @State var isLoadingCategories = false
  @State var categoriesFailed = false
  @State var searchFailed = false
  @State var inspectedGif: TenorGif?
  @State private var editedAltText = ""
  @State var holdScrubFraction: Double?

  let onGifSelected: (TenorGif) -> Void
  var onGifSelectedWithAltText: ((TenorGif, String) -> Void)?

  private var gridColumns: [GridItem] {
    [
      GridItem(.flexible(), spacing: Space.md),
      GridItem(.flexible(), spacing: Space.md)
    ]
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        // Search bar + attribution + horizontal refinement chips
        searchSection

        // Keep visual grid visible while refining queries
        if showingSearch || isLoading || hasSearched {
          searchResultsSection
        } else {
          categoriesSection
        }

        if let inspectedGif {
          GifLightTableDrawer(
            gif: inspectedGif,
            altText: $editedAltText,
            externalScrubFraction: $holdScrubFraction,
            onDismiss: clearInspectedGif,
            onAttach: {
              confirmAttach(gif: inspectedGif)
            }
          )
          .catbirdTransition(.move(edge: .bottom).combined(with: .opacity))
        }
      }
      .catbirdAnimation(MotionIntent.enter, value: inspectedGif?.id)
      .navigationTitle("Add GIF")
      .modifier(GifPickerInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
        }
      }
      .task {
        await loadCategories()
      }
      .onDisappear {
        searchTask?.cancel()
      }
    }
    .catbirdSheetChrome()
  }

  // MARK: - Search Section

  private var searchSection: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.sm) {
        if showingSearch {
          Button(action: returnToCategories) {
            Image(systemName: "chevron.backward")
              .catbirdSymbol(.compact, weight: .semibold)
              .foregroundStyle(theme.accentText)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Back to GIF categories")
        }

        HStack(spacing: Space.sm) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(theme.text(.secondary))

          TextField("Search GIFs…", text: $searchText)
            .textFieldStyle(PlainTextFieldStyle())
            .onSubmit {
              suggestions = []
              searchTask?.cancel()
              let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
              guard !query.isEmpty else { return }
              Task {
                await searchGifs(query: query)
              }
            }
            .onChange(of: searchText) { _, newValue in
              searchTask?.cancel()
              if suppressAutocompleteForText == newValue {
                suppressAutocompleteForText = nil
                return
              }
              let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
              if trimmed.isEmpty {
                returnToCategories()
              } else if trimmed.count >= 2 {
                // Start autocomplete after 2 characters with debounce; never flash empty search error before a search runs.
                searchTask = Task {
                  try? await Task.sleep(for: .milliseconds(350))
                  if !Task.isCancelled && !trimmed.isEmpty {
                    await loadSuggestions(query: trimmed)
                  }
                }
              } else {
                suggestions = []
              }
            }

          if !searchText.isEmpty || showingSearch {
            Button("Clear") {
              returnToCategories()
            }
            .appFont(AppTextRole.caption.weight(.medium))
            .foregroundStyle(theme.accentText)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.xs)
        .background(theme.surface(.elevated), in: Radius.md.shape)
      }
      .padding(.horizontal, Space.lg)
      .padding(.top, Space.sm)

      klipyAttributionRow
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.sm)

      if !suggestions.isEmpty {
        suggestionStrip
          .padding(.top, Space.sm)
      }

      CatbirdHairline()
        .padding(.top, Space.md)
    }
  }

  func inspectGif(_ gif: TenorGif, initialScrubFraction: Double?) {
    if inspectedGif?.id != gif.id {
      inspectedGif = gif
      editedAltText = gif.content_description
    }
    holdScrubFraction = initialScrubFraction
  }

  func clearInspectedGif() {
    inspectedGif = nil
    editedAltText = ""
    holdScrubFraction = nil
  }

  private func confirmAttach(gif: TenorGif) {
    let trimmedAlt = editedAltText.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedGif = gif.withContentDescription(trimmedAlt)
    if let onGifSelectedWithAltText {
      onGifSelectedWithAltText(resolvedGif, trimmedAlt)
    } else {
      onGifSelected(resolvedGif)
    }
    dismiss()
  }

  private func returnToCategories() {
    searchTask?.cancel()
    searchTask = nil
    suppressAutocompleteForText = nil
    searchText = ""
    showingSearch = false
    hasSearched = false
    isLoading = false
    isLoadingMore = false
    searchFailed = false
    selectedCategory = nil
    gifs = []
    suggestions = []
    nextCursor = nil
    currentQuery = nil
    clearInspectedGif()
  }

  // MARK: - Klipy Attribution
  // Required by Klipy partner terms — accompanies the search bar.

  private var klipyAttributionRow: some View {
    HStack(spacing: Space.xs) {
      Spacer()
      Text("GIFs by", comment: "Attribution prefix before KLIPY brand link")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(theme.text(.secondary))
      Link(destination: URL(string: "https://klipy.com")!) {
        Text(verbatim: "KLIPY")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
      }
      .accessibilityLabel("GIFs powered by Klipy. Opens klipy.com")
    }
  }

  // MARK: - Query Refinement Strip

  private var suggestionStrip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(suggestions, id: \.self) { (suggestion: String) in
          CatbirdChip(
            title: Text(verbatim: suggestion),
            size: .sm
          ) {
            suppressAutocompleteForText = suggestion
            searchText = suggestion
            suggestions = []
            Task {
              await searchGifs(query: suggestion)
            }
          }
        }
      }
      .padding(.horizontal, Space.lg)
    }
    .accessibilityIdentifier("gif-suggestion-strip")
  }

  // MARK: - Categories Section
}

extension GifPickerView {
  @ViewBuilder
  var categoriesSection: some View {
    if categories.isEmpty && categoriesFailed {
      loadErrorView {
        await loadCategories()
      }
    } else if categories.isEmpty && isLoadingCategories {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      categoriesGrid
    }
  }

  var categoriesGrid: some View {
    ScrollView {
      LazyVGrid(
        columns: gridColumns,
        spacing: Space.lg
      ) {
        ForEach(categories, id: \.id) { (category: TenorCategory) in
          CategoryCardView(category: category) {
            selectedCategory = category
            suppressAutocompleteForText = category.searchterm
            searchText = category.searchterm
            suggestions = []
            showingSearch = true
            Task {
              await searchGifs(query: category.searchterm)
            }
          }
        }
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
    }
  }

  func loadErrorView(retry: @escaping @MainActor () async -> Void) -> some View {
    ErrorStateView(
      message: String(
        localized: "Check your connection and try again.",
        comment: "Error state message when GIFs fail to load."
      ),
      title: String(
        localized: "Couldn’t Load GIFs",
        comment: "Error state title when GIFs fail to load."
      ),
      systemImage: "wifi.exclamationmark",
      style: .overlay,
      retryAction: { Task { await retry() } }
    )
  }
}

// MARK: - Platform Chrome

private struct GifPickerInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

#Preview("GIF Picker") {
  NavigationStack {
    GifPickerView(onGifSelected: { _ in })
  }
}
