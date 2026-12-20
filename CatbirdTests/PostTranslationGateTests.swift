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
