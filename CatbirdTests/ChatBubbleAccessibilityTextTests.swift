import Testing
@testable import Catbird

@Suite("Chat bubble VoiceOver text")
struct ChatBubbleAccessibilityTextTests {
  @Test("A plain bubble is one element that ends with the time")
  func plainBubbleCombines() {
    let text = ChatBubbleAccessibilityText(sender: "Ana", text: "Hi", time: "Today 4:26 PM", hasEmbed: false)
    #expect(text.combinesChildren)
    #expect(text.combinedLabel == "Ana, Hi, Today 4:26 PM")
    #expect(text.separateTimeLabel == nil)
  }

  @Test("A bubble with an embed keeps its children and still exposes the time")
  func embedBubbleKeepsTime() {
    let text = ChatBubbleAccessibilityText(sender: "Ana", text: "", time: "Today 4:26 PM", hasEmbed: true)
    #expect(!text.combinesChildren)
    #expect(text.separateTimeLabel == "Today 4:26 PM")
  }
}
