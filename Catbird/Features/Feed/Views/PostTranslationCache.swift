import Foundation
import Synchronization

/// Remembers what `PostTranslationGate` decided for a post, including "nothing to translate".
///
/// Language detection takes most of a millisecond, `Post` needs the answer several times per body
/// evaluation, and the feed needs the same answer to choose between a native and a hosted row.
/// Both ask here, so they cannot disagree, and the feed's background preparation has usually done
/// the detection before the main thread needs it.
final class PostTranslationCache: Sendable {
  typealias Detector =
    @Sendable (
      _ text: String, _ declaredLangs: [String], _ userReadableLangs: Set<String>
    ) -> String?

  static let shared = PostTranslationCache(capacity: 1024) { text, declaredLangs, userReadableLangs in
    PostTranslationGate.translatableSourceLanguage(
      text: text, declaredLangs: declaredLangs, userReadableLangs: userReadableLangs)
  }

  private struct Key: Hashable {
    let text: String
    let declaredLangs: [String]
    let userReadableLangs: Set<String>
  }

  private enum Answer {
    case translatable(from: String)
    case notTranslatable

    var sourceLanguage: String? {
      if case .translatable(let code) = self { code } else { nil }
    }
  }

  /// Two generations: when `recent` fills up it becomes `older`, and the previous `older` is
  /// dropped. An answer still in use moves back to `recent` when it is read.
  private struct Storage {
    var recent: [Key: Answer] = [:]
    var older: [Key: Answer] = [:]
  }

  private let generationCapacity: Int
  private let detect: Detector
  private let storage = Mutex(Storage())

  init(capacity: Int, detect: @escaping Detector) {
    generationCapacity = max(1, capacity / 2)
    self.detect = detect
  }

  var count: Int {
    storage.withLock { $0.recent.count + $0.older.count }
  }

  /// The base code of the language to translate the post from, or `nil` when Translate is not offered.
  func sourceLanguage(text: String, declaredLangs: [String], userReadableLangs: Set<String>) -> String? {
    let key = Key(text: text, declaredLangs: declaredLangs, userReadableLangs: userReadableLangs)
    let known: Answer? = storage.withLock { storage in
      if let answer = storage.recent[key] { return answer }
      guard let answer = storage.older.removeValue(forKey: key) else { return nil }
      insert(answer, for: key, into: &storage)
      return answer
    }
    if let known { return known.sourceLanguage }

    // Detection runs outside the lock. Two threads may both do it for a new post; they agree.
    let code = detect(text, declaredLangs, userReadableLangs)
    let answer: Answer = code.map { .translatable(from: $0) } ?? .notTranslatable
    storage.withLock { insert(answer, for: key, into: &$0) }
    return code
  }

  private func insert(_ answer: Answer, for key: Key, into storage: inout Storage) {
    if storage.recent.count >= generationCapacity, storage.recent[key] == nil {
      storage.older = storage.recent
      storage.recent = [:]
    }
    storage.recent[key] = answer
  }
}
