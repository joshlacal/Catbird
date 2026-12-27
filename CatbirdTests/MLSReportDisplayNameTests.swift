import Testing

@testable import Catbird

@Suite("Chat report identity")
struct MLSReportDisplayNameTests {
  @Test("A message report identifies the participant without requiring a loaded profile")
  func reportDisplayName() {
    let did = "did:plc:participant"
    func check(_ name: String?, _ handle: String?, _ expected: String) {
      let target = MLSConversationModerationTarget(
        did: did, handle: handle, displayName: name, messageId: "message-1"
      )
      #expect(target.reportDisplayName == expected)
      #expect(target.did == did)
      #expect(target.messageId == "message-1")
    }

    check(" Lee ", "lee.example", "Lee")
    check(nil, "lee.example", "@lee.example")
    check(" \n", "@lee.example", "@lee.example")
    check(nil, nil, did)
    check("", "  ", did)
  }
}
