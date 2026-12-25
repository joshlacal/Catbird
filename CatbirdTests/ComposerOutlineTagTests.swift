import Testing

@testable import Catbird

@Suite("Hashtags that travel with a post")
struct ComposerOutlineTagTests {
  @Test(
    "The # and spaces are dropped",
    arguments: [("birds", "birds"), ("#Gray Catbird ", "graycatbird"), ("##Birds", "birds"), ("＃野鳥", "野鳥")])
  func readyToAdd(text: String, tag: String) {
    #expect(ComposerOutlineTag.entry(text, in: ["gardens"]) == .ready(tag))
  }

  @Test("Nothing visible is no hashtag", arguments: ["", "  ", "#", "# \u{200B}"])
  func empty(text: String) {
    #expect(ComposerOutlineTag.entry(text, in: []) == .empty)
  }

  @Test("The same hashtag is added once, however it is written", arguments: ["birds", "#Birds", "BIRDS "])
  func alreadyAdded(text: String) {
    #expect(ComposerOutlineTag.entry(text, in: ["birds"]) == .alreadyAdded)
    #expect(ComposerOutlineTag.entry(text, in: ["Birds"]) == .alreadyAdded)
  }

  @Test("A hashtag is no longer than the post record allows")
  func length() {
    let longest = String(repeating: "a", count: 64)
    #expect(ComposerOutlineTag.entry("#" + longest, in: []) == .ready(longest))
    #expect(ComposerOutlineTag.entry(longest + "a", in: []) == .tooLong)
    // Few characters, but 25 bytes each.
    #expect(ComposerOutlineTag.entry(String(repeating: "👨‍👩‍👧‍👦", count: 26), in: []) == .tooLong)
  }
}
