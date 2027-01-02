import Foundation
import Testing

@testable import Catbird

@Suite("Workspace roles")
struct WorkspaceRoleTests {
  private let group = "did:plc:group000000000000000000"
  private let admin = WorkspaceMemberItem(did: "did:plc:admin", handle: nil, roles: ["member", "admin"])
  private let other = WorkspaceMemberItem(did: "did:plc:other", handle: nil, roles: ["member"])

  @Test("A new role replaces the old one, keeping member and the group's own roles")
  func replacesRole() {
    let current = ["member", "moderator", "engineering"]
    #expect(WorkspaceAssignableRole.admin.roles(replacing: current) == ["member", "admin", "engineering"])
    #expect(WorkspaceAssignableRole.moderator.roles(replacing: ["admin"]) == ["member", "moderator"])
    #expect(WorkspaceAssignableRole.member.roles(replacing: current) == ["member", "engineering"])
  }

  private func choices(
    _ target: WorkspaceMemberItem,
    members: [WorkspaceMemberItem],
    viewer: String = "did:plc:admin",
    isAdmin: Bool = true,
    defined: Set<String> = ["member", "admin", "moderator"]
  ) -> [WorkspaceAssignableRole] {
    WorkspaceRoleRules.choices(
      for: target, members: members, viewerDID: viewer, viewerIsAdmin: isAdmin, definedRoles: defined)
  }

  @Test("Only admins change roles, the owner is left alone, and the last admin can't step down")
  func rules() {
    let owner = WorkspaceMemberItem(did: "did:plc:owner", handle: nil, roles: ["owner"])
    #expect(choices(other, members: [admin, other]) == [.admin, .moderator])
    #expect(choices(other, members: [admin, other], defined: []) == [.admin])
    #expect(choices(other, members: [admin, other], isAdmin: false).isEmpty)
    #expect(choices(owner, members: [admin, owner]).isEmpty)
    #expect(choices(admin, members: [admin, other]).isEmpty)
    let second = WorkspaceMemberItem(did: "did:plc:second", handle: nil, roles: ["admin"])
    #expect(choices(admin, members: [admin, second]) == [.moderator, .member])
    #expect(choices(second, members: [admin, second]) == [.moderator, .member])
  }

  @Test("Changing a role rewrites the membership record with only its roles changed")
  func writesRoleRecord() async throws {
    let page = """
      {"records":[{"uri":"at://\(group)/org.atgrp.membership/\(other.did)","cid":"a","repo":"\(group)",
        "value":{"$type":"org.atgrp.membership","roles":["member","engineering"],
          "createdAt":"2026-01-01T00:00:00Z","note":"keep"}}]}
      """
    let host = WorkspaceRecordHost(pages: [page])
    let writer = WorkspaceGroupWriter(
      hostOrigin: try #require(URL(string: "https://groups.example.test")),
      serviceToken: { "auth-token" },
      transport: { await host.answer($0) },
      readToken: { _ in "read-token" }
    )
    try await writer.setRole(groupDID: group, memberDID: other.did, role: .moderator)

    let written = try #require(try await host.writtenRecord())
    #expect(written["roles"] as? [String] == ["member", "moderator", "engineering"])
    #expect(written["createdAt"] as? String == "2026-01-01T00:00:00Z")
    #expect(written["note"] as? String == "keep")
    #expect(written["$type"] as? String == "org.atgrp.membership")

    await #expect(throws: WorkspaceRecordError.memberNotFound) {
      try await writer.setRole(groupDID: group, memberDID: "did:plc:gone", role: .admin)
    }
  }
}
