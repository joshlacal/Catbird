import Foundation
import SwiftUI

// MARK: - GIF API Models
// JSON shape is the Tenor v2 schema; Klipy mirrors it as a drop-in replacement.
// The catbird.blue Caddy proxy routes /klipy/v2/* to api.klipy.com with the API key injected server-side.

struct TenorSearchResponse: Codable {
  let results: [TenorGif]
  let next: String?
}

struct TenorCategoriesResponse: Codable {
  let tags: [TenorCategory]
}

struct TenorCategory: Codable, Identifiable {
  let searchterm: String
  let path: String
  let image: String
  let name: String

  var id: String { searchterm }
}

extension TenorGif {
  /// Returns a copy of this GIF with an updated accessibility description.
  func withContentDescription(_ description: String) -> TenorGif {
    TenorGif(
      id: id,
      title: title,
      content_description: description,
      itemurl: itemurl,
      url: url,
      tags: tags,
      media_formats: media_formats,
      created: created,
      flags: flags,
      hasaudio: hasaudio,
      content_description_source: content_description_source
    )
  }

  /// Best known loop duration in seconds from Tenor/Klipy media metadata.
  var estimatedLoopDuration: Double {
    let candidates = [
      media_formats.mp4?.duration,
      media_formats.tinymp4?.duration,
      media_formats.nanomp4?.duration,
      media_formats.loopedmp4?.duration
    ]
    for candidate in candidates {
      if let value = candidate, value.isFinite, value > 0 {
        return value
      }
    }
    return 0
  }
}

/// Formats loop timestamps for the light-table frame scrubber using quiet tabular seconds.
enum GifScrubberFormatter {
  static func format(currentSeconds: Double, totalSeconds: Double) -> String {
    let safeTotal = (totalSeconds.isFinite && totalSeconds > 0) ? totalSeconds : 0
    let safeCurrent =
      (currentSeconds.isFinite && currentSeconds >= 0)
      ? (safeTotal > 0 ? min(currentSeconds, safeTotal) : currentSeconds)
      : 0
    if safeTotal > 0 {
      return String(format: "%.1fs / %.1fs", safeCurrent, safeTotal)
    }
    return String(format: "%.1fs", safeCurrent)
  }

  static func clampedFraction(_ fraction: Double) -> Double {
    guard fraction.isFinite else { return 0 }
    return min(max(fraction, 0), 1)
  }
}

// MARK: - Klipy GIF API

extension GifPickerView {
  /// Builds a GIF proxy URL with properly escaped query values (so "&", "+" and "=" survive).
  func klipyURL(_ path: String, query: [URLQueryItem] = []) -> URL? {
    guard var components = URLComponents(string: "https://catbird.blue/klipy/v2/\(path)") else {
      return nil
    }
    if !query.isEmpty {
      components.queryItems = query
      let encodedQuery = components.percentEncodedQuery?
        .replacingOccurrences(of: "+", with: "%2B")
      components.percentEncodedQuery = encodedQuery
    }
    return components.url
  }

  func loadCategories() async {
    await MainActor.run {
      isLoadingCategories = true
      categoriesFailed = false
    }
    do {
      guard let url = klipyURL("categories") else { throw URLError(.badURL) }
      let (data, _) = try await URLSession.shared.data(from: url)
      let response = try JSONDecoder().decode(TenorCategoriesResponse.self, from: data)

      await MainActor.run {
        self.categories = response.tags
        self.isLoadingCategories = false
      }
    } catch {
      logger.debug("Failed to load categories: \(error)")
      await MainActor.run {
        self.isLoadingCategories = false
        self.categoriesFailed = true
      }
    }
  }

  func loadSuggestions(query: String) async {
    guard !query.isEmpty else { return }

    do {
      guard
        let url = klipyURL(
          "autocomplete",
          query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "8")
          ]
        )
      else { throw URLError(.badURL) }
      let (data, response) = try await URLSession.shared.data(from: url)

      if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
        logger.debug("Autocomplete API returned status code: \(httpResponse.statusCode)")
        await MainActor.run {
          self.suggestions = []
        }
        return
      }

      struct AutocompleteResponse: Codable {
        let results: [String]
      }

      let autocompleteResponse = try JSONDecoder().decode(AutocompleteResponse.self, from: data)

      await MainActor.run {
        if !autocompleteResponse.results.isEmpty
          && query == self.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        {
          self.suggestions = autocompleteResponse.results
        } else {
          self.suggestions = []
        }
      }
    } catch {
      await MainActor.run {
        self.suggestions = []
      }
      logger.debug("Failed to load suggestions for '\(query)': \(error)")
    }
  }

  func searchGifs(query: String) async {
    guard !query.isEmpty else { return }

    await MainActor.run {
      searchTask?.cancel()
      isLoading = true
      hasSearched = false
      searchFailed = false
      showingSearch = true
      isLoadingMore = false
      nextCursor = nil
      currentQuery = query
      clearInspectedGif()
    }

    do {
      guard
        let url = klipyURL(
          "search",
          query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "20")
          ]
        )
      else { throw URLError(.badURL) }
      let (data, _) = try await URLSession.shared.data(from: url)
      let response = try JSONDecoder().decode(TenorSearchResponse.self, from: data)

      await MainActor.run {
        guard self.currentQuery == query else { return }
        self.gifs = response.results
        self.nextCursor = response.next
        self.isLoading = false
        self.hasSearched = true
        self.showingSearch = true
      }
    } catch {
      await MainActor.run {
        guard self.currentQuery == query else { return }
        self.isLoading = false
        self.hasSearched = true
        self.searchFailed = true
        self.showingSearch = true
      }
      logger.debug("Failed to search GIFs: \(error)")
    }
  }

  func loadMoreGifs() async {
    guard let cursor = nextCursor, !isLoadingMore, let query = currentQuery else {
      return
    }

    await MainActor.run {
      isLoadingMore = true
    }

    do {
      guard
        let url = klipyURL(
          "search",
          query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "pos", value: cursor)
          ]
        )
      else { throw URLError(.badURL) }
      let (data, _) = try await URLSession.shared.data(from: url)
      let response = try JSONDecoder().decode(TenorSearchResponse.self, from: data)

      await MainActor.run {
        let existingIDs = Set(self.gifs.map { $0.id })
        let newGifs = response.results.filter { !existingIDs.contains($0.id) }

        self.gifs.append(contentsOf: newGifs)
        self.nextCursor = response.next
        self.isLoadingMore = false
      }
    } catch {
      await MainActor.run {
        self.isLoadingMore = false
      }
      logger.debug("Failed to load more GIFs: \(error)")
    }
  }

  // MARK: - Search Results Section

  var searchResultsSection: some View {
    Group {
      if isLoading {
        VStack {
          ProgressView()
          Text("Searching GIFs…")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .padding(.top, Space.sm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if searchFailed {
        loadErrorView {
          if let query = currentQuery {
            await searchGifs(query: query)
          }
        }
      } else if hasSearched && !isLoading && gifs.isEmpty {
        VStack(spacing: Space.sm) {
          Image(systemName: "magnifyingglass")
            .catbirdSymbol(.hero)
            .foregroundStyle(theme.text(.secondary))
          Text("No GIFs Found")
            .appFont(AppTextRole.headline)
          Text("Try a different search.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        gifGridSection
      }
    }
  }

  @ViewBuilder
  var gifGridSection: some View {
    #if os(iOS)
      GifWaterfallCollectionView(
        gifs: gifs,
        isLoadingMore: isLoadingMore,
        selectedGifID: inspectedGif?.id,
        onInspectGif: { gif, scrubFraction in
          inspectGif(gif, initialScrubFraction: scrubFraction)
        },
        onScrubFractionChanged: { fraction in
          holdScrubFraction = fraction
        },
        onLoadMore: {
          if nextCursor != nil && !isLoadingMore {
            Task {
              await loadMoreGifs()
            }
          }
        }
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    #else
      ScrollView {
        LazyVGrid(
          columns: [
            GridItem(.flexible(), spacing: Space.sm),
            GridItem(.flexible(), spacing: Space.sm)
          ],
          spacing: Space.sm
        ) {
          ForEach(gifs) { gif in
            GifVideoView(
              gif: gif,
              onTap: {
                inspectGif(gif, initialScrubFraction: nil)
              },
              rendition: .tile(pixelWidth: 240),
              showsBadge: false
            )
            .catbirdClip(.sm)
            .overlay {
              if inspectedGif?.id == gif.id {
                Radius.sm.shape
                  .strokeBorder(theme.accentChrome, lineWidth: Space.hairline)
              }
            }
            .simultaneousGesture(
              LongPressGesture(minimumDuration: 0.25)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                .onChanged { value in
                  switch value {
                  case .second(true, let drag):
                    let fraction =
                      drag.map {
                        GifScrubberFormatter.clampedFraction(Double($0.location.x / 180))
                      } ?? 0
                    inspectGif(gif, initialScrubFraction: fraction)
                  default:
                    break
                  }
                }
            )
          }
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    #endif
  }
}
