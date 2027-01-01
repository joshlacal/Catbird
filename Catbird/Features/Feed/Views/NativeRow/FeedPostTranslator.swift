#if os(iOS)
  import OSLog
  import SwiftUI
  import Translation

  private let translatorLogger = Logger(subsystem: "blue.catbird", category: "FeedPostTranslator")

  // MARK: - Feed Post Translator

  /// Translates posts for native feed rows, which show the result in place.
  ///
  /// On iOS 26 and later a language pair whose models are on the device is translated directly. Any
  /// other pair needs a session from SwiftUI's `translationTask`, which also offers the download, so
  /// `FeedPostTranslationHost` runs those from the feed's invisible presentation view.
  @MainActor
  @Observable
  final class FeedPostTranslator {
    /// One of the posts a feed row shows.
    struct Key: Hashable {
      let postID: String
      let section: FeedRowSection
    }

    enum Phase: Equatable {
      /// Waiting for a session, for example while the reader is asked about a download. The row still
      /// offers the translation, and another tap starts over.
      case waiting
      case translating
      case translated(String)
      case failed(String)
    }

    /// A translation that needs a session from `translationTask`.
    struct SessionRequest: Identifiable {
      let id: UUID
      let key: Key
      let configuration: TranslationSession.Configuration
      let needsPreparation: Bool
    }

    private struct Entry {
      let id: UUID
      let text: String
      let sourceLanguageCode: String
      var phase: Phase
    }

    typealias Translate =
      @MainActor (_ text: String, _ source: Locale.Language, _ target: Locale.Language) async throws -> String

    /// The translations that wait for a session.
    private(set) var sessionRequests: [SessionRequest] = []
    @ObservationIgnored private var entries: [Key: Entry] = [:]
    @ObservationIgnored private var tasks: [Key: Task<Void, Never>] = [:]
    /// Replaces the system's translation, which the simulator does not have.
    @ObservationIgnored private let translateOverride: Translate?
    /// Called with the feed item whose row shows something else now.
    @ObservationIgnored var onChange: ((String) -> Void)?

    init(translateOverride: Translate? = nil) {
      self.translateOverride = translateOverride
    }

    /// Where the translation of `text` stands, or `nil` if none was asked for. An edited post starts over.
    func phase(for key: Key, text: String) -> Phase? {
      guard let entry = entries[key], entry.text == text else { return nil }
      return entry.phase
    }

    /// The language the translation of `text` was asked for from, which the reader may have chosen.
    func sourceLanguageCode(for key: Key, text: String) -> String? {
      guard let entry = entries[key], entry.text == text else { return nil }
      return entry.sourceLanguageCode
    }

    /// Starts translating, or goes back to the original when the translation is showing. Trying again
    /// keeps the language the reader chose.
    func toggle(_ key: Key, text: String, sourceLanguageCode: String, target: Locale.Language) {
      if let phase = phase(for: key, text: text) {
        switch phase {
        case .translated:
          remove(key)
          onChange?(key.postID)
          return
        case .translating:
          return
        case .waiting, .failed:
          break
        }
      }
      let code = self.sourceLanguageCode(for: key, text: text) ?? sourceLanguageCode
      translate(key, text: text, from: code, target: target)
    }

    /// Translates from a language the reader chose.
    func translate(_ key: Key, text: String, from sourceLanguageCode: String, target: Locale.Language) {
      remove(key)
      let id = UUID()
      entries[key] = Entry(id: id, text: text, sourceLanguageCode: sourceLanguageCode, phase: .waiting)
      let source = Self.baseLanguage(Locale.Language(identifier: sourceLanguageCode))
      let target = Self.baseLanguage(target)
      tasks[key] = Task { [weak self] in
        await self?.start(key, id: id, text: text, source: source, target: target)
      }
    }

    /// Forgets the translations of items that left the feed.
    func keep(where isKept: (String) -> Bool) {
      for key in entries.keys where !isKept(key.postID) { remove(key) }
    }

    func removeAll() {
      for key in entries.keys { remove(key) }
    }

    private func remove(_ key: Key) {
      tasks.removeValue(forKey: key)?.cancel()
      entries[key] = nil
      if sessionRequests.contains(where: { $0.key == key }) { sessionRequests.removeAll { $0.key == key } }
    }

    private func set(_ phase: Phase, for key: Key, id: UUID) {
      guard let entry = entries[key], entry.id == id, entry.phase != phase else { return }
      entries[key]?.phase = phase
      onChange?(key.postID)
    }

    private static func baseLanguage(_ language: Locale.Language) -> Locale.Language {
      guard let code = language.baseLanguageCode else { return language }
      return Locale.Language(identifier: code)
    }

    // MARK: - Translating

    private func start(
      _ key: Key, id: UUID, text: String, source: Locale.Language, target: Locale.Language
    ) async {
      if let translateOverride {
        set(.translating, for: key, id: id)
        do {
          set(.translated(try await translateOverride(text, source, target)), for: key, id: id)
        } catch {
          set(.failed(Self.message(for: error)), for: key, id: id)
        }
        return
      }
      #if targetEnvironment(simulator)
        set(
          .failed(
            String(
              localized: "Translation isn’t available in the iOS Simulator. Please test on a physical device.",
              comment: "Message shown when tapping Translate in the iOS Simulator")),
          for: key, id: id)
      #else
        let status = await LanguageAvailability().status(from: source, to: target)
        guard entries[key]?.id == id else { return }
        switch status {
        case .installed:
          if #available(iOS 26.0, macOS 26.0, macCatalyst 26.0, *) {
            let session = TranslationSession(installedSource: source, target: target)
            await translate(key, id: id, session: session, needsPreparation: false)
          } else {
            requestSession(key, id: id, source: source, target: target, needsPreparation: false)
          }
        case .supported:
          requestSession(key, id: id, source: source, target: target, needsPreparation: true)
        case .unsupported:
          set(.failed(Self.unsupportedMessage), for: key, id: id)
        @unknown default:
          set(.failed(Self.unsupportedMessage), for: key, id: id)
        }
      #endif
    }

    // periphery:ignore - reached only on a device; the simulator cannot translate.
    private func requestSession(
      _ key: Key, id: UUID, source: Locale.Language, target: Locale.Language, needsPreparation: Bool
    ) {
      sessionRequests.append(
        SessionRequest(
          id: id, key: key, configuration: TranslationSession.Configuration(source: source, target: target),
          needsPreparation: needsPreparation))
    }

    /// Runs a request with the session `translationTask` made for it.
    func run(_ request: SessionRequest, session: TranslationSession) async {
      await translate(request.key, id: request.id, session: session, needsPreparation: request.needsPreparation)
      // A row that leaves the feed cancels the session's task and has removed its request already.
      sessionRequests.removeAll { $0.id == request.id }
    }

    private func translate(
      _ key: Key, id: UUID, session: TranslationSession, needsPreparation: Bool
    ) async {
      guard let entry = entries[key], entry.id == id else { return }
      set(.translating, for: key, id: id)
      if needsPreparation {
        do {
          try await session.prepareTranslation()
        } catch {
          // Translating reports what is still missing.
          translatorLogger.debug("Preparing a translation failed: \(error.localizedDescription)")
        }
      }
      do {
        let result: String
        do {
          result = try await session.translate(entry.text).targetText
        } catch {
          guard Self.isNotInstalled(error) else { throw error }
          try await session.prepareTranslation()
          result = try await session.translate(entry.text).targetText
        }
        set(.translated(result), for: key, id: id)
      } catch {
        translatorLogger.debug("Translating a post failed: \(error.localizedDescription)")
        set(.failed(Self.message(for: error)), for: key, id: id)
      }
    }

    // MARK: - Messages

    private static func isNotInstalled(_ error: any Error) -> Bool {
      if #available(iOS 26.0, macOS 26.0, macCatalyst 26.0, *) { return TranslationError.notInstalled ~= error }
      return false
    }

    // periphery:ignore - reached only on a device; the simulator cannot translate.
    private static var unsupportedMessage: String {
      String(
        localized: "Translation not supported for this language pair.",
        comment: "Error shown when Apple Translation does not support the source and target language pair")
    }

    /// The same words as the SwiftUI post's.
    static func message(for error: any Error) -> String {
      if isNotInstalled(error) {
        return String(
          localized:
            "On‑device translation languages aren’t installed. When prompted, allow the download and try again.",
          comment: "Error shown when on-device translation language models need to be downloaded")
      }
      let description = "\(error.localizedDescription) \((error as NSError).localizedFailureReason ?? "")"
      if description.localizedCaseInsensitiveContains("models not available") {
        return String(
          localized:
            "On‑device translation languages aren’t installed. Approve the download when prompted, then retry.",
          comment: "Error shown when offline translation models are missing")
      }
      if description.contains("network") || description.contains("internet") {
        return String(
          localized: "Internet connection required to download translation models.",
          comment: "Error shown when translation models cannot be downloaded without internet")
      }
      return String(
        localized: "Translation isn’t available right now. Try again later.",
        comment: "Fallback error shown when post translation fails")
    }
  }

  // MARK: - Feed Post Translation Host

  /// Gives a feed's translations the sessions only SwiftUI can make. It draws nothing.
  struct FeedPostTranslationHost: View {
    let translator: FeedPostTranslator

    var body: some View {
      ZStack {
        ForEach(translator.sessionRequests) { request in
          Color.clear
            .translationTask(request.configuration) { session in
              await translator.run(request, session: session)
            }
        }
      }
    }
  }
#endif
