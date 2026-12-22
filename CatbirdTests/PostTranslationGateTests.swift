import Synchronization
import Testing

@testable import Catbird

@Suite("PostTranslationGate")
struct PostTranslationGateTests {
  @Test("Suppresses English slang mis-tagged as Russian")
  func suppressesBogusRussianTagOnEnglish() {
    let result = PostTranslationGate.decision(
      text: "space is kinda fucked up imo",
      declaredLangs: ["ru"],
      userReadableLangs: ["en"]
    ).sourceLanguage
    #expect(result == nil)
  }

  @Test("Shows Russian for actual Russian text")
  func showsRussianForCyrillicPost() {
    let result = PostTranslationGate.decision(
      text: "Привет, как дела сегодня? Погода отличная.",
      declaredLangs: ["ru"],
      userReadableLangs: ["en"]
    ).sourceLanguage
    #expect(result == "ru")
  }

  @Test("Overrides bogus Russian tag when text is clearly Spanish")
  func overridesBogusTagWithDetectedLanguage() {
    let result = PostTranslationGate.decision(
      text: "Hola amigos, ¿cómo están hoy? El clima está muy bonito por aquí.",
      declaredLangs: ["ru"],
      userReadableLangs: ["en"]
    ).sourceLanguage
    #expect(result == "es")
  }

  @Test("Suppresses posts with fewer than 4 letters after stripping noise")
  func suppressesNoiseOnlyPosts() {
    let result = PostTranslationGate.decision(
      text: "@josh.uno https://catbird.blue #catbird 😂🔥",
      declaredLangs: ["ja"],
      userReadableLangs: ["en"]
    ).sourceLanguage
    #expect(result == nil)
  }

  @Test("Tells readable text apart from text it cannot judge")
  func decidesReadableOnlyWhenConfirmed() {
    func decide(_ text: String, _ declared: String) -> PostTranslationDecision {
      PostTranslationGate.decision(text: text, declaredLangs: [declared], userReadableLangs: ["en"])
    }
    let english = "Good morning everyone, I am very happy to see you all again today."
    #expect(decide(english, "de") == .readable)
    #expect(decide("space is kinda fucked up imo", "ru") == .readable)
    #expect(decide("ok", "de") == .undetermined)
    for wordless in ["", " \n", "👏👏👏😭😭", "#mawile", "@josh.uno https://catbird.blue 2026"] {
      #expect(decide(wordless, "ja") == .wordless)
    }
    #expect(decide("Привет, как дела сегодня? Погода отличная.", "ru") == .translate(from: "ru"))
  }
}

@Suite("PostLanguageIndicators")
struct PostLanguageIndicatorsTests {
  private func label(
    _ declared: [String?], isEnabled: Bool = true, decision: PostTranslationDecision
  ) -> Int? {
    PostLanguageIndicators.labelIndex(
      declaredLangs: declared, userReadableLangs: ["en"], isEnabled: isEnabled, decision: decision)
  }

  @Test("Names the first foreign language unless the text is readable or has no words")
  func namesForeignLanguage() {
    #expect(label(["en", nil, "fr", "de"], decision: .undetermined) == 2)
    #expect(label(["fr"], decision: .readable) == nil)
    #expect(label(["fr"], decision: .wordless) == nil)
    #expect(label(["en"], decision: .undetermined) == nil)
    #expect(label([], decision: .undetermined) == nil)
    #expect(label(["fr"], isEnabled: false, decision: .undetermined) == nil)
  }

  @Test("Detects nothing when no label could show")
  func skipsDetection() {
    func label(_ declared: [String?], isEnabled: Bool) -> Int? {
      PostLanguageIndicators.labelIndex(
        declaredLangs: declared, userReadableLangs: ["en"], isEnabled: isEnabled,
        decision: {
          Issue.record("asked for a decision it did not need")
          return .undetermined
        }())
    }
    #expect(label(["fr"], isEnabled: false) == nil)
    #expect(label(["en"], isEnabled: true) == nil)
  }
}

@Suite("PostTranslationCache")
struct PostTranslationCacheTests {
  private final class Calls: Sendable {
    let count = Mutex(0)
  }

  private func makeCache(capacity: Int = 8, calls: Calls, result: PostTranslationDecision) -> PostTranslationCache {
    PostTranslationCache(capacity: capacity) { _, _, _ in
      calls.count.withLock { $0 += 1 }
      return result
    }
  }

  @Test(
    "Asks once for the same post, including when there is nothing to translate",
    arguments: [PostTranslationDecision.translate(from: "fr"), .readable, .wordless, .undetermined])
  func detectsOnce(result: PostTranslationDecision) {
    let calls = Calls()
    let cache = makeCache(calls: calls, result: result)
    for _ in 0..<3 {
      #expect(cache.decision(text: "a", declaredLangs: ["fr"], userReadableLangs: ["en"]) == result)
    }
    #expect(calls.count.withLock { $0 } == 1)
  }

  @Test("Text, declared languages and readable languages each get their own answer")
  func keysOnEveryInput() {
    let calls = Calls()
    let cache = makeCache(calls: calls, result: .undetermined)
    _ = cache.decision(text: "a", declaredLangs: ["fr"], userReadableLangs: ["en"])
    _ = cache.decision(text: "b", declaredLangs: ["fr"], userReadableLangs: ["en"])
    _ = cache.decision(text: "a", declaredLangs: ["de"], userReadableLangs: ["en"])
    _ = cache.decision(text: "a", declaredLangs: ["fr"], userReadableLangs: ["en", "fr"])
    #expect(calls.count.withLock { $0 } == 4)
  }

  @Test("Stays within its capacity")
  func isBounded() {
    let calls = Calls()
    let cache = makeCache(capacity: 4, calls: calls, result: .undetermined)
    for index in 0..<50 {
      _ = cache.decision(text: "\(index)", declaredLangs: [], userReadableLangs: ["en"])
      #expect(cache.count <= 4)
    }
  }
}
