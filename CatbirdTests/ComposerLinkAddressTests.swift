import Testing

@testable import Catbird

@Suite("The address typed for a link in a post")
struct ComposerLinkAddressTests {
  @Test(
    "A site's name is enough",
    arguments: [
      ("example.com", "https://example.com"),
      ("  https://example.com/birds?page=2 ", "https://example.com/birds?page=2"),
      ("http://example.com", "http://example.com"),
      ("example.com/@name", "https://example.com/@name"),
      ("ftp://files.example.com", "ftp://files.example.com")
    ])
  func acceptsWebAddresses(text: String, address: String) {
    #expect(ComposerLinkAddress(text).url?.absoluteString == address)
  }

  @Test(
    "Anything else can't be added yet",
    arguments: ["e", "example", "example.", "https://", "https://example", "not a link", "someone@example.com"])
  func refusesTheRest(text: String) {
    #expect(ComposerLinkAddress(text) == .invalid)
    #expect(ComposerLinkAddress(text).url == nil)
  }

  @Test("An empty field is not a mistake", arguments: ["", "  ", "\n"])
  func emptyField(text: String) {
    #expect(ComposerLinkAddress(text) == .empty)
  }
}
