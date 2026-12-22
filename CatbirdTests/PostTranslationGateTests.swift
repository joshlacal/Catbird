import Synchronization
import Testing

@testable import Catbird

@Suite("PostTranslationGate")
struct PostTranslationGateTests {
  @Test("Suppresses English slang mis-tagged as Russian")
  func suppressesBogusRussianTagOnEnglish() {
    let result = PostTranslationGate.translatableSourceLanguage(
      text: "space is kinda fucked up imo",
      declaredLangs: ["ru"],
      userReadableLangs: ["en"]
    )
    #expect(result == nil)
  }

  @Test("Shows Russian for actual Russian text")
  func showsRussianForCyrillicPost() {
    let result = PostTranslationGate.translatableSourceLanguage(
      text: "Привет, как дела сегодня? Погода отличная.",
      declaredLangs: ["ru"],
      userReadableLangs: ["en"]
    )
    #expect(result == "ru")
  }

  @Test("Overrides bogus Russian tag when text is clearly Spanish")
  func overridesBogusTagWithDetectedLanguage() {
    let result = PostTranslationGate.translatableSourceLanguage(
      text: "Hola amigos, ¿cómo están hoy? El clima está muy bonito por aquí.",
      declaredLangs: ["ru"],
      userReadableLangs: ["en"]
    )
    #expect(result == "es")
  }

  @Test("Suppresses posts with fewer than 4 letters after stripping noise")
  func suppressesNoiseOnlyPosts() {
    let result = PostTranslationGate.translatableSourceLanguage(
      text: "@josh.uno https://catbird.blue #catbird 😂🔥",
      declaredLangs: ["ja"],
      userReadableLangs: ["en"]
    )
    #expect(result == nil)
  }
}

@Suite("PostTranslationCache")
struct PostTranslationCacheTests {
  private final class Calls: Sendable {
    let count = Mutex(0)
  }

  private func makeCache(capacity: Int = 8, calls: Calls, result: String?) -> PostTranslationCache {
    PostTranslationCache(capacity: capacity) { _, _, _ in
      calls.count.withLock { $0 += 1 }
      return result
    }
  }

  @Test("Asks once for the same post, including when there is nothing to translate", arguments: ["fr", nil])
  func detectsOnce(result: String?) {
    let calls = Calls()
    let cache = makeCache(calls: calls, result: result)
    for _ in 0..<3 {
      #expect(cache.sourceLanguage(text: "a", declaredLangs: ["fr"], userReadableLangs: ["en"]) == result)
    }
    #expect(calls.count.withLock { $0 } == 1)
  }

  @Test("Text, declared languages and readable languages each get their own answer")
  func keysOnEveryInput() {
    let calls = Calls()
    let cache = makeCache(calls: calls, result: nil)
    _ = cache.sourceLanguage(text: "a", declaredLangs: ["fr"], userReadableLangs: ["en"])
    _ = cache.sourceLanguage(text: "b", declaredLangs: ["fr"], userReadableLangs: ["en"])
    _ = cache.sourceLanguage(text: "a", declaredLangs: ["de"], userReadableLangs: ["en"])
    _ = cache.sourceLanguage(text: "a", declaredLangs: ["fr"], userReadableLangs: ["en", "fr"])
    #expect(calls.count.withLock { $0 } == 4)
  }

  @Test("Stays within its capacity")
  func isBounded() {
    let calls = Calls()
    let cache = makeCache(capacity: 4, calls: calls, result: nil)
    for index in 0..<50 {
      _ = cache.sourceLanguage(text: "\(index)", declaredLangs: [], userReadableLangs: ["en"])
      #expect(cache.count <= 4)
    }
  }
}
