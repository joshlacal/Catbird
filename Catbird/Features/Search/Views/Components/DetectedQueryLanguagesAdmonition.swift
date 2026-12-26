//
//  DetectedQueryLanguagesAdmonition.swift
//  Catbird
//
//  Admonition tip banner for detected query languages in search (G08).
//

import SwiftUI

/// Admonition tip banner displaying detected query languages returned by searchPostsV2 (G08).
/// Allows the user to tap a detected language to filter post search results.
public struct DetectedQueryLanguagesAdmonition: View {
  public let detectedLanguages: [String]
  public let onSelectLanguage: (String) -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  public init(
    detectedLanguages: [String],
    onSelectLanguage: @escaping (String) -> Void
  ) {
    self.detectedLanguages = detectedLanguages
    self.onSelectLanguage = onSelectLanguage
  }

  /// Converts a BCP-47 or ISO language code to a localized display name using the specified or current Locale.
  public static func localizedLanguageName(for code: String, locale: Locale = .current) -> String {
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    if let name = locale.localizedString(forLanguageCode: trimmed) {
      return name
    }
    if let name = locale.localizedString(forIdentifier: trimmed) {
      return name
    }
    return trimmed.uppercased()
  }

  /// Returns unselected detected languages, filtering out any currently selected language.
  public static func unselectedLanguages(
    from detectedLanguages: [String],
    selectedLanguage: String?
  ) -> [String] {
    guard let selected = selectedLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
          !selected.isEmpty else {
      return detectedLanguages
    }
    return detectedLanguages.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != selected }
  }

  /// Languages worth offering for a query: ones it seems to be written in that the reader has
  /// neither chosen as a filter nor already reads.
  static func languagesToOffer(
    from detectedLanguages: [String], selectedLanguage: String?, contentLanguages: [String], locale: Locale
  ) -> [String] {
    let known = Set(
      (contentLanguages + [locale.language.languageCode?.identifier ?? ""])
        .map(baseLanguageCode)
        .filter { !$0.isEmpty }
    )
    return unselectedLanguages(from: detectedLanguages, selectedLanguage: selectedLanguage)
      .filter { !known.contains(baseLanguageCode($0)) }
  }

  private static func baseLanguageCode(_ code: String) -> String {
    let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return String(normalized.prefix { $0 != "-" && $0 != "_" })
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "character.bubble")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)

        Text(
          "Filter by detected language",
          comment: "Banner heading offering language filter pills for detected search query languages"
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.primary))
      }

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(detectedLanguages, id: \.self) { langCode in
            let langName = Self.localizedLanguageName(for: langCode, locale: locale)
            CatbirdChip(title: Text(langName), systemImage: "globe", size: .sm) {
              onSelectLanguage(langCode)
            }
            .accessibilityLabel(
              Text(
                "Filter by \(langName)",
                comment: "Accessibility label for button that filters search results by a language — variable is the localized language name"
              )
            )
          }
        }
        .padding(.vertical, Space.hairline)
      }
    }
    .padding(Space.md)
    .catbirdCard(.embed)
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.sm)
  }
}

extension RefinedSearchViewModel {
  func languagesToOffer(contentLanguages: [String], locale: Locale) -> [String] {
    DetectedQueryLanguagesAdmonition.languagesToOffer(
      from: detectedQueryLanguages, selectedLanguage: filterState.language,
      contentLanguages: contentLanguages, locale: locale)
  }
}
