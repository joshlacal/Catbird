//
//  Post.swift
//  Catbird
//
//  Created by Josh LaCalamito on 6/29/24.
//

import BluemojiKit
import SwiftUI
import Petrel
import Translation
import NaturalLanguage
import OSLog
#if os(iOS)
import UIKit
#endif

struct Post: View, Equatable {
    static func == (lhs: Post, rhs: Post) -> Bool {
        lhs.post == rhs.post
    }
    
    private static let logger = Logger(subsystem: "blue.catbird", category: "Translation")

  /// Inset the text view keeps on every side of the post body. The native feed row
  /// mirrors it as `FeedRowMetrics.textHorizontal`. The translation row, the language
  /// label and the original text under a translation share it, so they start on the
  /// same leading edge as the body text.
  static let bodyTextInset: CGFloat = 3

    let post: AppBskyFeedPost
    let isSelectable: Bool
    let useUIKitSelectableText: Bool
  @Binding var path: CatbirdNavigationPath
    @State private var showTranslation = false
    @State private var translatedText: String?
    @State private var translationConfig: Any? // Use Any instead of specific type for cross-platform compatibility
    @State private var translationError: String?
    @State private var isTranslating = false
    @State private var shouldPrepareTranslation = false
    @State private var showTranslationPopover = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.locale) private var locale
    @Environment(AppState.self) private var appState
    @Environment(\.adultContentEnabled) private var adultContentEnabled
    @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight
    @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.allowsInlineBluemoji) private var allowsInlineBluemoji
  @Environment(\.bluemojiRendererOverride) private var rendererOverride
  @State private var bluemojiEnriched: (key: BluemojiTaskKey, text: AttributedString)?
    // Base styled text is cached in PostStyledTextCache.shared avoiding @State writes and re-renders
    @State private var showLanguageSelection = false
    private let textSize: CGFloat?
    private let textStyle: Font.TextStyle
    private let textDesign: Font.Design
    private let textWeight: Font.Weight
    private let fontWidth: CGFloat?
    private let lineSpacing: CGFloat
    private let letterSpacing: CGFloat

    // public initalizer
  init(
    post: AppBskyFeedPost,
    isSelectable: Bool,
    path: Binding<CatbirdNavigationPath>,
    textSize: CGFloat? = nil,
    textStyle: Font.TextStyle = .body,
    textDesign: Font.Design = .default,
    textWeight: Font.Weight = .regular,
    fontWidth: CGFloat? = nil,
    lineSpacing: CGFloat = 1.2,
    letterSpacing: CGFloat = 0.2,
    useUIKitSelectableText: Bool = false
    ) {
        self.post = post
        self.isSelectable = isSelectable
        self.useUIKitSelectableText = useUIKitSelectableText
        self._path = path
        self.textSize = textSize
        self.textStyle = textStyle
        self.textDesign = textDesign
        self.textWeight = textWeight
        self.fontWidth = fontWidth
        self.lineSpacing = lineSpacing
        self.letterSpacing = letterSpacing

    }
    
    private var sourceLanguages: [Locale.Language] {
        post.langs?.map { $0.lang } ?? []
    }
    
    private var targetLanguage: Locale.Language {
        locale.language
    }
    
  private var userReadableLanguageCodes: Set<String> {
    let preferences: [String] = appState.appSettings.contentLanguages
    var codes: Set<String> = [targetLanguage.baseLanguageCode?.lowercased() ?? "en"]
    for code in preferences { codes.insert(code.lowercased()) }
    return codes
  }

    private var resolvedTranslationSourceCode: String? {
    translationDecision.sourceLanguage
  }

  private var translationDecision: PostTranslationDecision {
    PostTranslationCache.shared.decision(
            text: post.text,
            declaredLangs: sourceLanguages.compactMap { $0.baseLanguageCode?.lowercased() },
            userReadableLangs: userReadableLanguageCodes
        )
    }

    private var resolvedTranslationSourceLanguage: Locale.Language? {
        resolvedTranslationSourceCode.map { Locale.Language(identifier: $0) }
    }

    private var shouldShowTranslationButton: Bool {
        resolvedTranslationSourceCode != nil
    }

    private var indicatorLanguage: Locale.Language? {
    PostLanguageIndicators.labelIndex(
      declaredLangs: sourceLanguages.map { $0.baseLanguageCode?.lowercased() },
      userReadableLangs: userReadableLanguageCodes,
            isEnabled: appState.appSettings.showLanguageIndicators,
      decision: translationDecision
    ).map { sourceLanguages[$0] }
    }
    
    var body: some View {
        let key = styledTextKey
        let baseForBody: AttributedString = {
            if let cached = PostStyledTextCache.shared.get(for: key) {
                return cached
            }
            let built = Self.buildBaseStyledString(post: post, key: key)
            PostStyledTextCache.shared.set(built, for: key)
            return built
        }()
    let mediaKey = BluemojiTaskKey(
      styledTextKey: key, adultContentEnabled: adultContentEnabled, allowsInline: allowsInlineBluemoji)
    let displayString = displayAttributedString(base: baseForBody, key: mediaKey)

        VStack(alignment: .leading, spacing: 6) {
            // Main post content with translation inline
            if !post.text.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    // Show translated text or original text
                    #if os(iOS)
                    if useUIKitSelectableText && isSelectable {
                        SelectableTextView(
                            attributedString: displayString,
                            textSize: textSize,
                            textStyle: textStyle,
                            textDesign: textDesign,
                            textWeight: textWeight,
                            fontWidth: fontWidth,
                            lineSpacing: lineSpacing,
                            letterSpacing: letterSpacing
                        )
                        .fixedSize(horizontal: false, vertical: true)
              .padding(Self.bodyTextInset)
                        .transition(.opacity)
                        .layoutPriority(1)
                    } else {
                        TappableTextView(
                            attributedString: displayString,
                            textSize: textSize,
                            textStyle: textStyle,
                        textDesign: textDesign,
                        textWeight: textWeight,
                        fontWidth: fontWidth,
                        lineSpacing: lineSpacing,
                        letterSpacing: letterSpacing
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(SelectableModifier(isSelectable: isSelectable))
              .padding(Self.bodyTextInset)
                    .transition(.opacity)
                    .layoutPriority(1)
                    .modifier(TranslationPresentationIfAvailable(isPresented: $showTranslationPopover, text: post.text))
                    }
                #else
                    TappableTextView(
                        attributedString: displayString,
                        textSize: textSize,
                        textStyle: textStyle,
                        textDesign: textDesign,
                        textWeight: textWeight,
                        fontWidth: fontWidth,
                        lineSpacing: lineSpacing,
                        letterSpacing: letterSpacing
                    )
                    .modifier(SelectableModifier(isSelectable: isSelectable))
            .padding(Self.bodyTextInset)
                    .transition(.opacity)
                    .layoutPriority(1)
                #endif
                }
                .id(showTranslation ? "translated" : "original")
                    
                    // Show original text below when translated
                    if showTranslation, let _ = translatedText {
                        Text(post.text)
                            .appFont(AppTextRole.caption2)
                            .foregroundStyle(catbirdTheme.text(.secondary))
                            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Self.bodyTextInset)
                            .postRevealFade(isEnabled: true)
                    }

                    if shouldShowTranslationButton {
                        inlineTranslationRow
                    } else if let indicatorLanguage {
                        Text(languageName(for: indicatorLanguage))
                            .appFont(AppTextRole.caption2)
                            .foregroundStyle(catbirdTheme.text(.secondary))
            .padding(.horizontal, Self.bodyTextInset)
                    }
                }
            }
        .onChange(of: post) { _, _ in
            showTranslation = false
            translatedText = nil
            translationConfig = nil
            translationError = nil
            isTranslating = false
            shouldPrepareTranslation = false
            showTranslationPopover = false
            showLanguageSelection = false
            bluemojiEnriched = nil
        }
    .task(id: mediaKey) {
      if bluemojiEnriched != nil { bluemojiEnriched = nil }
      guard mediaKey.allowsInline, !Task.isCancelled, !post.text.isEmpty,
        let facets = post.facets, !facets.isEmpty
      else { return }
      let renderer = rendererOverride ?? appState.bluemojiRenderer
      let enriched = await renderer.enrich(
        baseForBody, text: post.text, facets: facets, allowAdult: mediaKey.adultContentEnabled)
      guard !Task.isCancelled, enriched != baseForBody else { return }
      bluemojiEnriched = (mediaKey, enriched)
        }
        .modifier(TranslationTaskModifier(config: translationConfig) { session in
            if let translationSession = session as? TranslationSession {
                await performTranslation(session: translationSession)
            }
        })
        .deferredPresentations(when: showLanguageSelection) { anchor in
            anchor
                .confirmationDialog("Select Language", isPresented: $showLanguageSelection, titleVisibility: .visible) {
                    ForEach(sourceLanguages, id: \.languageCode) { language in
                        Button(languageName(for: language)) {
                            Task {
                                await setupTranslation(sourceLanguage: language)
                            }
                        }
                    }

                    Button("Cancel", role: .cancel) { }
                } message: {
                    Text("Choose the language to translate from")
                }
        }

            // Translation error with enhanced styling
            if let error = translationError {
                Text(error)
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(catbirdTheme.semantic(.danger))
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.red.opacity(0.1))
                    )
            }
    // Out-of-band `post.tags` stay hidden on public posts (used for search/mute indexing only).
        }
    
    private var sourceLanguageNames: String {
        sourceLanguages
            .map { languageName(for: $0) }
            .joined(separator: ", ")
    }

  private func displayAttributedString(
    base: AttributedString,
    key: BluemojiTaskKey
  ) -> AttributedString {
        if showTranslation, let translated = translatedText {
            return AttributedString(translated)
        }
    // The view can render before the new task clears an old row's result.
    if key.allowsInline, let enriched = bluemojiEnriched, enriched.key == key {
      return enriched.text
    }
        return base
    }

    /// Identity of the facet-styled base string: the inputs that feed
    /// `facetsAsAttributedString` plus the two link-accent settings.
    private var styledTextKey: PostStyledTextKey {
        PostStyledTextKey(
            text: post.text,
            facets: post.facets,
            highlightLinks: appState.appSettings.highlightLinks,
            linkStyle: appState.appSettings.linkStyle,
            fontGeneration: appState.fontManager.generation,
            dynamicTypeSize: dynamicTypeSize,
            colorScheme: colorScheme,
            darkThemeMode: String(describing: appState.themeManager.darkThemeMode),
            accentColor: appState.themeManager.currentAccentColor.rawValue,
            isBoldText: (legibilityWeight == .bold) || appState.fontManager.effectiveBoldText,
            textSize: textSize,
            textStyle: textStyle,
            textDesign: textDesign,
            textWeight: textWeight
        )
    }

    /// Builds the facet-styled base string. Called once per key by the enrichment
    /// task, and inline by `body` only until that task has populated the cache.
    private static func buildBaseStyledString(post: AppBskyFeedPost, key: PostStyledTextKey) -> AttributedString {
        let accentOption = AccentColorOption(rawValue: key.accentColor) ?? .catbird
        let darkMode: ThemeManager.DarkThemeMode = key.darkThemeMode == "black" ? .black : .dim
        let resolvedTheme = CatbirdThemeColors.resolve(
            colorScheme: key.colorScheme,
            darkThemeMode: darkMode,
            accent: accentOption
        )
        return post.facetsAsAttributedString.applyingPostBodyLinkAccent(
            highlightLinks: key.highlightLinks,
            linkStyle: key.linkStyle,
            accentColor: resolvedTheme.accentText
        )
    }

    // Extract language name formatting to prevent type checker explosion in ForEach
    private func languageName(for language: Locale.Language) -> String {
        let identifier = language.languageCode?.identifier ?? ""
        let localized = locale.localizedString(forLanguageCode: identifier)
        return localized ?? (identifier.isEmpty ? String(localized: "Unknown", comment: "Fallback label when a post language code is unknown") : identifier)
    }

    private var resolvedSourceLanguageName: String {
        if let resolved = resolvedTranslationSourceLanguage {
            return languageName(for: resolved)
        }
        return sourceLanguageNames
    }

    private var inlineTranslationRow: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "globe")
                .imageScale(.small)
                .foregroundStyle(showTranslation ? catbirdTheme.text(.secondary) : catbirdTheme.accentText)
            if isTranslating {
                Text("Translating…")
                    .foregroundStyle(catbirdTheme.text(.secondary))
            } else if showTranslation {
                Text("Translated from \(resolvedSourceLanguageName)")
                    .foregroundStyle(catbirdTheme.text(.secondary))
                Text("·")
                    .foregroundStyle(catbirdTheme.text(.tertiary))
                Button("Show original", action: toggleTranslation)
                    .buttonStyle(.plain)
                    .foregroundStyle(catbirdTheme.accentText)
            } else {
                Button("Translate from \(resolvedSourceLanguageName)", action: toggleTranslation)
                    .buttonStyle(.plain)
                    .foregroundStyle(catbirdTheme.accentText)
            }
        }
        .appFont(AppTextRole.footnote)
        .padding(.top, Space.xs)
    .padding(.horizontal, Self.bodyTextInset)
        .accessibilityLabel(
            isTranslating
                ? Text("Translating…")
                : (showTranslation ? Text("Show original") : Text("Translate from \(resolvedSourceLanguageName)"))
        )
    }

    private func toggleTranslation() {
#if os(iOS)
        PlatformHaptics.light()
#endif
        
#if targetEnvironment(simulator)
        // Translation models and downloads are not available in Simulator.
        withoutRevealAnimation {
            translationError = String(
                localized: "Translation isn’t available in the iOS Simulator. Please test on a physical device.",
                comment: "Message shown when tapping Translate in the iOS Simulator"
            )
            showTranslation = false
            translatedText = nil
            translationConfig = nil
            shouldPrepareTranslation = false
        }
        invalidateFeedRowHeight?()
        return
#endif
        
        if showTranslation {
            // Hide translation and reset state
            withoutRevealAnimation {
                showTranslation = false
                translatedText = nil
                translationConfig = nil
                shouldPrepareTranslation = false
                translationError = nil
            }
            invalidateFeedRowHeight?()
        } else {
            // Check language situation and handle accordingly
            Task {
                if let resolved = resolvedTranslationSourceLanguage {
                    await setupTranslation(sourceLanguage: resolved)
                } else if sourceLanguages.count == 1 {
                    // Case 1: Only one language - use it directly
                    await setupTranslation(sourceLanguage: sourceLanguages[0])
                } else if sourceLanguages.count > 1 {
                    // Case 2: Multiple languages - try to detect
                    if let detectedLanguage = detectTextLanguage() {
                        await setupTranslation(sourceLanguage: detectedLanguage)
                    } else {
                        // Case 3: Couldn't detect, let user choose
                        await MainActor.run {
                            showLanguageSelection = true
                        }
                    }
                } else {
                    // No languages specified
                    await MainActor.run {
                        withoutRevealAnimation {
                            translationConfig = nil
                            shouldPrepareTranslation = false
                            translationError = String(
                                localized: "Source language not identified.",
                                comment: "Error shown when a post's language cannot be determined for translation"
                            )
                        }
                        invalidateFeedRowHeight?()
                    }
                }
            }
        }
    }

    private func normalizedTranslationLanguage(_ language: Locale.Language) -> Locale.Language {
        guard let baseLanguageCode = language.baseLanguageCode else {
            return language
        }

        return Locale.Language(identifier: baseLanguageCode)
    }

    private func detectTextLanguage() -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(post.text)
        
        if let languageCode = recognizer.dominantLanguage?.rawValue {
            return Locale.Language(identifier: languageCode)
        }
        return nil
    }

    private func setupTranslation(sourceLanguage: Locale.Language) async {
        let normalizedSourceLanguage = normalizedTranslationLanguage(sourceLanguage)
        let normalizedTargetLanguage = normalizedTranslationLanguage(targetLanguage)
        let availability = LanguageAvailability()
        let status = await availability.status(from: normalizedSourceLanguage, to: normalizedTargetLanguage)
        
        Self.logger.debug("Translation status: \(String(describing: status)) for \(String(describing: normalizedSourceLanguage)) -> \(String(describing: normalizedTargetLanguage))")
        
        #if compiler(>=6.2)
        if case .installed = status, #available(iOS 26.0, macOS 26.0, macCatalyst 26.0, *) {
            // Models already downloaded — translate directly without triggering
            // the .translationTask() modifier (which shows the system download UI).
            Self.logger.debug("Models installed; translating directly via TranslationSession")
            let session = TranslationSession(installedSource: normalizedSourceLanguage, target: normalizedTargetLanguage)
            await performTranslation(session: session)
            return
        }
        #endif

        await MainActor.run {
            switch status {
            case .installed:
                // iOS 18–25 fallback: use .translationTask() modifier.
                let config = TranslationSession.Configuration(source: normalizedSourceLanguage, target: normalizedTargetLanguage)
                let hadError = translationError != nil
                withoutRevealAnimation {
                    translationConfig = config
                    shouldPrepareTranslation = false
                    translationError = nil
                }
                if hadError { invalidateFeedRowHeight?() }
                Self.logger.debug("Translation configuration set for installed languages (pre-iOS 26 path)")
            case .supported:
                let config = TranslationSession.Configuration(source: normalizedSourceLanguage, target: normalizedTargetLanguage)
                let hadError = translationError != nil
                withoutRevealAnimation {
                    translationConfig = config
                    shouldPrepareTranslation = true
                    translationError = nil
                }
                if hadError { invalidateFeedRowHeight?() }
                Self.logger.debug("Translation configuration set for supported languages requiring preparation")
            case .unsupported:
                // Handle unsupported language pairing
                withoutRevealAnimation {
                    shouldPrepareTranslation = false
                    translationConfig = nil
                    translationError = String(
                        localized: "Translation not supported for this language pair.",
                        comment: "Error shown when Apple Translation does not support the source and target language pair"
                    )
                }
                invalidateFeedRowHeight?()
                Self.logger.debug("Translation unsupported for language pair")
            @unknown default:
                withoutRevealAnimation {
                    shouldPrepareTranslation = false
                    translationConfig = nil
                    translationError = String(
                        localized: "Translation not supported for this language pair.",
                        comment: "Error shown when Apple Translation does not support the source and target language pair"
                    )
                }
                invalidateFeedRowHeight?()
                Self.logger.debug("Translation status unknown")
            }
        }
    }
    
    @MainActor
    private func performTranslation(session: TranslationSession) async {
        Self.logger.debug("Starting translation...")
        let hadError = translationError != nil
        withoutRevealAnimation {
            isTranslating = true
            translationError = nil
        }
        if hadError { invalidateFeedRowHeight?() }

        if shouldPrepareTranslation {
            do {
                try await session.prepareTranslation()
            } catch {
                Self.logger.debug("prepareTranslation failed: \(error.localizedDescription)")
                // Continue — we’ll handle errors from translate and retry if appropriate.
            }
        }

        func attemptTranslate() async throws -> String {
            let response = try await session.translate(post.text)
            return response.targetText
        }

        do {
            let target = try await attemptTranslate()
            withoutRevealAnimation {
                translatedText = target
                showTranslation = true
                translationError = nil
                isTranslating = false
            }
            invalidateFeedRowHeight?()
        } catch {
            #if compiler(>=6.2)
            // If models aren’t installed, prompt and retry once.
            if #available(iOS 26.0, macOS 26.0, macCatalyst 26.0, *), TranslationError.notInstalled ~= error {
                Self.logger.debug("Translate threw notInstalled; retrying after prepareTranslation prompt…")
                do {
                    try await session.prepareTranslation()
                    let target = try await attemptTranslate()
                    withoutRevealAnimation {
                        translatedText = target
                        showTranslation = true
                        translationError = nil
                        isTranslating = false
                    }
                    invalidateFeedRowHeight?()
                    return
                } catch {
                    // Fall through to unified error handling
                }
            }
            #endif

            Self.logger.debug("Translation error: \(error.localizedDescription)")
            withoutRevealAnimation {
                #if compiler(>=6.2)
                if #available(iOS 26.0, macOS 26.0, macCatalyst 26.0, *), TranslationError.notInstalled ~= error {
                    translationError = String(
                        localized: "On‑device translation languages aren’t installed. When prompted, allow the download and try again.",
                        comment: "Error shown when on-device translation language models need to be downloaded"
                    )
                } else {
                    let rawDescription = error.localizedDescription
                    let nsError = error as NSError
                    let failureReason = nsError.localizedFailureReason ?? ""
                    let fullErrorText = "\(rawDescription) \(failureReason)"

                    if fullErrorText.contains("Offline models not available") || fullErrorText.localizedCaseInsensitiveContains("models not available") {
                        translationError = String(
                            localized: "On‑device translation languages aren’t installed. Approve the download when prompted, then retry.",
                            comment: "Error shown when offline translation models are missing"
                        )
                    } else if fullErrorText.contains("network") || fullErrorText.contains("internet") {
                        translationError = String(
                            localized: "Internet connection required to download translation models.",
                            comment: "Error shown when translation models cannot be downloaded without internet"
                        )
                    } else {
                        translationError = String(
                            localized: "Translation isn’t available right now. Try again later.",
                            comment: "Fallback error shown when post translation fails"
                        )
                    }
                }
                #else
                let rawDescription = error.localizedDescription
                let nsError = error as NSError
                let failureReason = nsError.localizedFailureReason ?? ""
                let fullErrorText = "\(rawDescription) \(failureReason)"

                if fullErrorText.contains("Offline models not available") || fullErrorText.localizedCaseInsensitiveContains("models not available") {
                    translationError = String(
                        localized: "On‑device translation languages aren’t installed. Approve the download when prompted, then retry.",
                        comment: "Error shown when offline translation models are missing"
                    )
                } else if fullErrorText.contains("network") || fullErrorText.contains("internet") {
                    translationError = String(
                        localized: "Internet connection required to download translation models.",
                        comment: "Error shown when translation models cannot be downloaded without internet"
                    )
                } else {
                    translationError = String(
                        localized: "Translation isn’t available right now. Try again later.",
                        comment: "Fallback error shown when post translation fails"
                    )
                }
                #endif
                isTranslating = false
            }
            invalidateFeedRowHeight?()
        }
    }
}

enum PostLanguageIndicators {
    static func shouldShow(isEnabled: Bool, languageCount: Int) -> Bool {
        isEnabled && languageCount > 0
    }

  /// The declared language to name under a post, or `nil` for no label.
  ///
  /// Authors often post in one language with another one's tag, so text the reader can read gets
  /// no label, and neither does a post with no words. `decision` is only evaluated when a declared
  /// language is foreign.
  static func labelIndex(
    declaredLangs: [String?],
    userReadableLangs: Set<String>,
    isEnabled: Bool,
    decision: @autoclosure () -> PostTranslationDecision
  ) -> Int? {
    guard shouldShow(isEnabled: isEnabled, languageCount: declaredLangs.count),
      let index = declaredLangs.firstIndex(where: { code in
        code.map { !userReadableLangs.contains($0) } ?? false
      })
    else { return nil }
    switch decision() {
    case .readable, .wordless: return nil
    case .translate, .undetermined: return index
    }
  }
}

/// Cache key for `Post`'s facet-styled base string. Changing any field changes
/// the output of `facetsAsAttributedString.applyingPostBodyLinkAccent`.
private struct PostStyledTextKey: Hashable, Sendable {
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let text: String
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let facets: [AppBskyRichtextFacet]?
  let highlightLinks: Bool
  let linkStyle: String
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let fontGeneration: Int
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let dynamicTypeSize: DynamicTypeSize
  let colorScheme: ColorScheme
  let darkThemeMode: String
  let accentColor: String
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let isBoldText: Bool
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let textSize: CGFloat?
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let textStyle: Font.TextStyle
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let textDesign: Font.Design
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let textWeight: Font.Weight
}

/// A rendered glyph belongs to one styled post and one set of media permissions.
private struct BluemojiTaskKey: Hashable, Sendable {
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let styledTextKey: PostStyledTextKey
  let adultContentEnabled: Bool
  let allowsInline: Bool
}
/// Thread-safe in-memory cache for facet-styled post text (P074 / P278).
private final class PostStyledTextCache: @unchecked Sendable {
    static let shared = PostStyledTextCache()
    private var cache: [PostStyledTextKey: AttributedString] = [:]
    private var keys: [PostStyledTextKey] = []
    private let lock = NSLock()
    private let maxEntries = 1000
    private var memoryWarningObserver: (any NSObjectProtocol)?

    init() {
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.removeAll()
        }
        #endif
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    func get(for key: PostStyledTextKey) -> AttributedString? {
        lock.withLock {
            guard let value = cache[key] else { return nil }
            if let idx = keys.firstIndex(of: key) {
                keys.remove(at: idx)
                keys.append(key)
            }
            return value
        }
    }

    func set(_ string: AttributedString, for key: PostStyledTextKey) {
        lock.withLock {
            if cache[key] == nil {
                if keys.count >= maxEntries {
                    let oldest = keys.removeFirst()
                    cache.removeValue(forKey: oldest)
                }
                keys.append(key)
            } else {
                if let idx = keys.firstIndex(of: key) {
                    keys.remove(at: idx)
                    keys.append(key)
                }
            }
            cache[key] = string
        }
    }

    func removeAll() {
        lock.withLock {
            cache.removeAll(keepingCapacity: true)
            keys.removeAll(keepingCapacity: true)
        }
    }
}

// MARK: - Modifiers

struct TranslationTaskModifier: ViewModifier {
    let config: Any?
    let action: (Any) async -> Void
    
    func body(content: Content) -> some View {
        if let config = config as? TranslationSession.Configuration {
            content.translationTask(config) { session in
                await action(session)
            }
        } else {
            content
        }
    }
}

// Presents the system translation popover as a fallback when downloads can’t be prompted programmatically (e.g., policy or transient issues).
private struct TranslationPresentationIfAvailable: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        // Anchored to a background sharing the text's frame, installed only while shown.
        content.deferredPresentations(when: isPresented) { anchor in
            anchor.translationPresentation(isPresented: $isPresented, text: text)
        }
        #endif
    }
}

struct SelectableModifier: ViewModifier {
    let isSelectable: Bool
    
    func body(content: Content) -> some View {
        if isSelectable {
            content.textSelection(.enabled)
        } else {
            content.textSelection(.disabled)
        }
    }
}

// Extension to extract base language code
extension Locale.Language {
    /// Returns the base language code (e.g., "en" from "en-US")
    var baseLanguageCode: String? {
        return self.languageCode?.identifier
    }
}

//// MARK: - Preview
// #Preview {
//    @Previewable @Environment(AppState.self) var appState
//    let mockPost = AppBskyFeedPost(
//        text: "This is a sample post with some #hashtags and @mentions that might need to be displayed properly in the UI.",
//        entities: [],
//        facets: [],
//        reply: nil,
//        embed: nil,
//        langs: [LanguageCodeContainer(languageCode: "en-US")],
//        labels: nil,
//        tags: ["swiftui", "typography", "design"],
//        createdAt: ATProtocolDate(date: Date())
//    )
//
//    VStack {
//        Post(post: mockPost, isSelectable: true, path: .constant(NavigationPath()))
//            .padding()
//            .background(Color(.systemBackground))
//            .cornerRadius(12)
//            .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
//            .padding()
//
//        Post(post: mockPost, isSelectable: true, path: .constant(NavigationPath()))
//            .postTypography(design: .serif, weight: .medium)
//            .padding()
//            .background(Color(.systemBackground))
//            .cornerRadius(12)
//            .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
//            .padding()
//    }
//    .background(Color(.systemGroupedBackground))
// }

enum PostTranslationGate {
    /// Scripts that shouldn't appear as pure ASCII/Latin unless the author forgot to switch `post.langs`.
    private static let nonLatinLangs: Set<String> = [
        "ru", "uk", "bg", "sr", "be", "mk",
        "ja", "zh", "ko", "ar", "fa", "he",
        "el", "th", "hi", "bn", "ta", "hy", "ka"
    ]

  /// Decides from the text itself, falling back to the declared language when detection is unsure.
  static func decision(
    text: String,
    declaredLangs: [String]?,
    userReadableLangs: Set<String>
  ) -> PostTranslationDecision {
        let cleaned = stripNoise(from: text)
        let letterCount = cleaned.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
    guard letterCount > 0 else { return .wordless }
    guard letterCount >= 4 else { return .undetermined }

        let declaredPrimary = declaredLangs?
            .compactMap { Locale(identifier: $0).language.languageCode?.identifier.lowercased() }
            .first

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(cleaned)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)

        let readableScore = hypotheses.reduce(0.0) { best, pair in
            let code = pair.key.rawValue.components(separatedBy: "-").first?.lowercased() ?? pair.key.rawValue
            return userReadableLangs.contains(code) ? max(best, pair.value) : best
        }

        let isPureLatinOrASCII = cleaned.unicodeScalars.allSatisfy {
            !$0.properties.isAlphabetic || $0.isASCII || ($0.value >= 0x00C0 && $0.value <= 0x024F)
        }
        let declaredExpectsNonLatin = declaredPrimary.map { nonLatinLangs.contains($0) } ?? false

        // Lower threshold when declared tag is Cyrillic/CJK/etc. but actual characters are Latin.
        let suppressionThreshold = (declaredExpectsNonLatin && isPureLatinOrASCII) ? 0.45 : 0.72
        if readableScore >= suppressionThreshold {
      return .readable
        }

        if let (topLang, topConfidence) = hypotheses.max(by: { $0.value < $1.value }) {
            let detectedCode = topLang.rawValue.components(separatedBy: "-").first?.lowercased() ?? topLang.rawValue
            if userReadableLangs.contains(detectedCode) && topConfidence >= 0.55 {
        return .readable
            }
            if topConfidence >= 0.85 && detectedCode != "und" {
        return .translate(from: detectedCode)
            }
        }

        if let declared = declaredPrimary, !userReadableLangs.contains(declared) {
            if declaredExpectsNonLatin && isPureLatinOrASCII {
        return .undetermined
            }
      return .translate(from: declared)
        }

    return .undetermined
    }

    private static func stripNoise(from text: String) -> String {
        text
            .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"@[A-Za-z0-9._-]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"#\S+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
