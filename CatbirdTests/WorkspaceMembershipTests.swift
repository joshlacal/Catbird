import Foundation
import Testing

@testable import Catbird

@Suite("Workspace membership")
struct WorkspaceMembershipTests {
  private let host = "https://groups.catbird.blue"

  @Test("A short name gets the host's domain", arguments: ["design-team", " Design-Team "])
  func shortNameGetsHostDomain(typed: String) throws {
    #expect(
      try WorkspaceOperations.fullWorkspaceHandle(typed, hostOrigin: host) == "design-team.groups.catbird.blue")
  }

  @Test("A full handle is kept")
  func fullHandleIsKept() throws {
    #expect(
      try WorkspaceOperations.fullWorkspaceHandle("team.example.com", hostOrigin: host) == "team.example.com")
  }

  @Test("An unusable name is refused before admission", arguments: ["", "design team", "-team", "team_one"])
  func unusableNameIsRefused(typed: String) {
    #expect(throws: WorkspaceMembershipError.invalidHandle) {
      try WorkspaceOperations.fullWorkspaceHandle(typed, hostOrigin: host)
    }
  }

  @Test("The keyboard's capital is undone and the rest is kept")
  func joinIdentifierUndoesCapital() {
    #expect(WorkspaceOperations.joinIdentifier(" Did:plc:abc ") == "did:plc:abc")
    #expect(WorkspaceOperations.joinIdentifier("Https://x.test/i#aBc") == "https://x.test/i#aBc")
    #expect(WorkspaceOperations.joinIdentifier("").isEmpty)
  }

  @Test("Someone removed isn't treated as still in the channel, but an empty list proves nothing")
  func removedAccountIsNotJoined() {
    let viewerDID = "did:plc:z3rwldqwosuekdwpn45d6uly"
    let other = "did:plc:oq3qa6f332ergklpj2dvd3up"
    #expect(WorkspaceOperations.isRemoved(viewerDID, from: [other]))
    #expect(!WorkspaceOperations.isRemoved(viewerDID, from: [other, viewerDID]))
    #expect(!WorkspaceOperations.isRemoved(viewerDID, from: []))
  }

  @Test("A pending request is not reported as a failed join")
  func pendingRequestSaysSo() {
    let message = UserFacingError.message(
      for: WorkspaceMembershipError.awaitingApproval as Error, action: "join this workspace")
    #expect(message == "Join request sent. Waiting for a workspace admin to approve.")
  }
}
