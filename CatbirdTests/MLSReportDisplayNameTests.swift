import Testing

@testable import Catbird

@Suite("Chat report identity")
struct MLSReportDisplayNameTests {
  @Test("A message report identifies the participant without requiring a loaded profile")
  func reportDisplayName() {
    let did = "did:plc:participant"
    let cases: [(String?, String?, String)] = [
      (" Lee ", "lee.example", "Lee"),
      (nil, "lee.example", "@lee.example"),
      (" \n", "@lee.example", "@lee.example"),
      (nil, nil, did),
      ("", "  ", did)
    ]
    for (name, handle, expected) in cases {
      let target = MLSConversationModerationTarget(
        did: did, handle: handle, displayName: name, messageId: "message-1"
      )
      #expect(target.reportDisplayName == expected)
      #expect(target.did == did)
      #expect(target.messageId == "message-1")
    }
  }
}
