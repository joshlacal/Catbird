import Foundation
import Synchronization

/// What language detection concluded about a post's text.
enum PostTranslationDecision: Sendable, Equatable {
  /// The reader cannot read the text. Translate is offered from this base language code.
  case translate(from: String)
  /// The text is in a language the reader can read, whatever the post declares.
  case readable
  /// There are no words to read: the text is blank, or only emoji, hashtags, mentions or links.
  case wordless
  /// The text is too short, or its language too uncertain, to say either way.
  case undetermined

  var sourceLanguage: String? {
    if case .translate(let code) = self { code } else { nil }
  }
}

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
    ) -> PostTranslationDecision

  static let shared = PostTranslationCache(capacity: 1024) { text, declaredLangs, userReadableLangs in
    PostTranslationGate.decision(
      text: text, declaredLangs: declaredLangs, userReadableLangs: userReadableLangs)
  }

  private struct Key: Hashable {
    let text: String
    let declaredLangs: [String]
    let userReadableLangs: Set<String>

    static func == (lhs: Key, rhs: Key) -> Bool {
      lhs.text == rhs.text
        && lhs.declaredLangs == rhs.declaredLangs
        && lhs.userReadableLangs == rhs.userReadableLangs
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(text)
      hasher.combine(declaredLangs)
      hasher.combine(userReadableLangs)
    }
  }

  /// Two generations: when `recent` fills up it becomes `older`, and the previous `older` is
  /// dropped. An answer still in use moves back to `recent` when it is read.
  private struct Storage {
    var recent: [Key: PostTranslationDecision] = [:]
    var older: [Key: PostTranslationDecision] = [:]
  }

  private let generationCapacity: Int
  private let detect: Detector
  private let storage = Mutex(Storage())

  init(capacity: Int, detect: @escaping Detector) {
    generationCapacity = max(1, capacity / 2)
    self.detect = detect
  }

  // periphery:ignore - read by PostTranslationCacheTests.isBounded.
  var count: Int {
    storage.withLock { $0.recent.count + $0.older.count }
  }

  func decision(
    text: String, declaredLangs: [String], userReadableLangs: Set<String>
  ) -> PostTranslationDecision {
    let key = Key(text: text, declaredLangs: declaredLangs, userReadableLangs: userReadableLangs)
    let known: PostTranslationDecision? = storage.withLock { storage in
      if let answer = storage.recent[key] { return answer }
      guard let answer = storage.older.removeValue(forKey: key) else { return nil }
      insert(answer, for: key, into: &storage)
      return answer
    }
    if let known { return known }

    // Detection runs outside the lock. Two threads may both do it for a new post; they agree.
    let answer = detect(text, declaredLangs, userReadableLangs)
    storage.withLock { insert(answer, for: key, into: &$0) }
    return answer
  }

  private func insert(_ answer: PostTranslationDecision, for key: Key, into storage: inout Storage) {
    if storage.recent.count >= generationCapacity, storage.recent[key] == nil {
      storage.older = storage.recent
      storage.recent = [:]
    }
    storage.recent[key] = answer
  }
}
