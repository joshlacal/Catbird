import Foundation

/// Local composer state. Bluesky has no published poll Lexicon or draft field yet.
/// An absent deadline means one day from publication, including for a reopened draft.
struct CatbirdPollDraft: Codable, Hashable, Sendable {
  struct Option: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var text: String

    init(id: UUID = UUID(), text: String = "") {
      self.id = id
      self.text = text
    }

    var isValid: Bool {
      text.count <= CatbirdPollDraft.maxGraphemes && CatbirdPollDraft.hasVisibleText(text)
    }
  }

  static let isFeatureEnabled = false
  static let minOptions = 2
  static let maxOptions = 6
  static let maxGraphemes = 25

  var options: [Option] = [Option(), Option()]
  var endsAt: Date?

  static func hasVisibleText(_ value: String) -> Bool {
    value.unicodeScalars.contains {
      !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
    }
  }

  var hasContent: Bool {
    endsAt != nil || options.contains { Self.hasVisibleText($0.text) }
  }

  var canAddOption: Bool {
    options.count < Self.maxOptions && options.allSatisfy(\.isValid)
  }

  mutating func addOption() {
    guard canAddOption else { return }
    options.append(Option())
  }

  mutating func removeOption(id: UUID) {
    guard options.count > Self.minOptions, let index = options.firstIndex(where: { $0.id == id }) else { return }
    options.remove(at: index)
  }

  var isValid: Bool {
    (Self.minOptions...Self.maxOptions).contains(options.count)
      && Set(options.map(\.id)).count == options.count
      && options.allSatisfy(\.isValid)
  }

  // periphery:ignore - covered by CatbirdPollTests; no composer path calls it while polls are disabled.
  func isReady(question: String, now: Date = Date()) -> Bool {
    isValid && Self.hasVisibleText(question) && (endsAt.map { $0 > now } ?? true)
  }

  enum PublicationError: LocalizedError {
    case draftOnly

    var errorDescription: String? {
      String(localized: "Polls are saved on this device. Remove the poll to publish this post.")
    }
  }
}
