import Foundation
import Testing

@testable import Catbird

@Suite("Workspace invite link")
struct WorkspaceInviteLinkTests {
  @Test(
    "A built link parses back to the same identifier",
    arguments: [
      "design.groups.catbird.blue",
      "did:plc:ewvi7nxzyoun6zhxrhs64oiz",
      "did:web:groups.example.com%3A3000"
    ])
  func roundTrip(identifier: String) throws {
    let url = try #require(WorkspaceInviteLink.url(for: identifier))
    #expect(url.scheme == "blue.catbird")
    #expect(url.host == "workspace")
    #expect(WorkspaceInviteLink.identifier(from: url) == identifier)
    #expect(WorkspaceInviteLink.identifier(fromText: "  \(url.absoluteString)\n") == identifier)
  }

  @Test("Handles are lowercased and the catbird scheme is accepted")
  func alternateForms() {
    let text = "catbird://workspace?handle=Design.Groups.Catbird.Blue"
    #expect(WorkspaceInviteLink.identifier(fromText: text) == "design.groups.catbird.blue")
  }

  @Test("Percent-encoded query values are decoded once, then validated")
  func percentEncoding() {
    #expect(
      WorkspaceInviteLink.identifier(
        fromText: "blue.catbird://workspace?handle=design%2Egroups%2Ecatbird%2Eblue")
        == "design.groups.catbird.blue")
    #expect(
      WorkspaceInviteLink.identifier(
        fromText: "blue.catbird://workspace?handle=did%3Aweb%3Aexample.com%253A3000")
        == "did:web:example.com%3A3000")
    #expect(
      WorkspaceInviteLink.identifier(
        fromText: "blue.catbird://workspace?handle=a.example.com%26x%3D1") == nil)
  }

  @Test(
    "Anything else is rejected",
    arguments: [
      "",
      "design.groups.catbird.blue",
      "https://workspace?handle=design.groups.catbird.blue",
      "blue.catbird://notifications?handle=design.groups.catbird.blue",
      "blue.catbird://workspace",
      "blue.catbird://workspace?handle=",
      "blue.catbird://workspace?name=design.groups.catbird.blue",
      "blue.catbird://workspace/join?handle=design.groups.catbird.blue",
      "blue.catbird://user@workspace?handle=design.groups.catbird.blue",
      "blue.catbird://workspace?handle=a.example.com&handle=b.example.com",
      "blue.catbird://workspace?handle=a.example.com&code=secret",
      "blue.catbird://workspace?handle=localhost",
      "blue.catbird://workspace?handle=-a.example.com",
      "blue.catbird://workspace?handle=a..example.com",
      "blue.catbird://workspace?handle=10.0.0.1",
      "blue.catbird://workspace?handle=https://example.com",
      "blue.catbird://workspace?handle=a%20b.example.com",
      "blue.catbird://workspace?handle=did:",
      "blue.catbird://workspace?handle=did:plc:"
    ])
  func rejects(text: String) {
    #expect(WorkspaceInviteLink.identifier(fromText: text) == nil)
  }

  @Test("No link is built for something that is not a handle or DID")
  func refusesToBuild() {
    #expect(WorkspaceInviteLink.url(for: "not a handle") == nil)
    #expect(WorkspaceInviteLink.url(for: "at://did:plc:abc/x") == nil)
  }
}
