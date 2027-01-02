import Foundation
import Testing

@testable import Catbird

@Suite("Workspace profile edit")
struct WorkspaceProfileEditTests {
  private let record: [String: Any] = [
    "$type": "org.atgrp.about", "displayName": "Riders", "description": "Bikes",
    "avatar": ["$type": "blob", "size": 12], "website": "https://a.test", "future": 7
  ]

  @Test("Renaming keeps the picture, website and unknown fields")
  func renameKeepsOtherFields() throws {
    let updated = try WorkspaceProfileEdit(displayName: "  Riders United ").applied(to: record)
    #expect(updated["displayName"] as? String == "Riders United")
    #expect(updated["description"] as? String == "Bikes")
    #expect(updated["website"] as? String == "https://a.test")
    #expect(updated["future"] as? Int == 7)
    #expect(updated["avatar"] != nil)
  }

  @Test("An empty description removes it and leaves the name")
  func emptyDescriptionRemoved() throws {
    let updated = try WorkspaceProfileEdit(description: "   ").applied(to: record)
    #expect(updated["description"] == nil)
    #expect(updated["displayName"] as? String == "Riders")
  }

  @Test("A missing record gets its type")
  func missingRecord() throws {
    let updated = try WorkspaceProfileEdit(displayName: "New").applied(to: [:])
    #expect(updated["$type"] as? String == "org.atgrp.about")
    #expect(updated["displayName"] as? String == "New")
  }

  @Test("Empty and too long names are refused")
  func badNames() {
    #expect(throws: WorkspaceProfileEditError.badName) {
      try WorkspaceProfileEdit(displayName: " ").applied(to: record)
    }
    #expect(throws: WorkspaceProfileEditError.badName) {
      try WorkspaceProfileEdit(displayName: String(repeating: "a", count: 65)).applied(to: record)
    }
    #expect(throws: WorkspaceProfileEditError.descriptionTooLong) {
      try WorkspaceProfileEdit(description: String(repeating: "a", count: 2001)).applied(to: record)
    }
  }

  @Test("The profile lives in the group's own space")
  func profileSpace() {
    #expect(
      WorkspaceGroupWriter.profileSpace(groupDID: "did:plc:riders").hasSuffix("did:plc:riders/org.atgrp.meta/self"))
  }
}
