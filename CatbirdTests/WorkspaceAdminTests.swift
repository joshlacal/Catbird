import CatbirdMLSCore
import CryptoKit
import Foundation
import Testing

@testable import Catbird

@Suite("Workspace administration")
struct WorkspaceAdminTests {
  private let group = "did:plc:z3rwldqwosuekdwpn45d6uly"
  private let member = "did:plc:oq3qa6f332ergklpj2dvd3up"
  private let host = URL(string: "https://groups.example.test")!

  private func decoded(_ segment: Substring) throws -> [String: Any] {
    var text = segment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while text.count % 4 != 0 { text += "=" }
    let data = try #require(Data(base64Encoded: text))
    let object = try JSONSerialization.jsonObject(with: data)
    return try #require(object as? [String: Any])
  }

  @Test("A proof names the request, carries the nonce and token hash, and verifies with its own key")
  func proofIsWellFormed() throws {
    let signingKey = P256.Signing.PrivateKey()
    let key = WorkspaceDPoPKey(key: signingKey)
    let url = try #require(URL(string: "https://groups.example.test/xrpc/com.atproto.space.putRecord?x=1#f"))
    let proof = try key.proof(url: url, nonce: "n-1", accessToken: "token", now: Date(timeIntervalSince1970: 1000))
    let parts = proof.split(separator: ".")
    #expect(parts.count == 3)

    let header = try decoded(parts[0])
    #expect(header["typ"] as? String == "dpop+jwt")
    #expect(header["alg"] as? String == "ES256")
    let jwk = try #require(header["jwk"] as? [String: String])
    #expect(jwk["kty"] == "EC" && jwk["crv"] == "P-256" && jwk["d"] == nil)

    let claims = try decoded(parts[1])
    #expect(claims["htm"] as? String == "POST")
    #expect(claims["htu"] as? String == "https://groups.example.test/xrpc/com.atproto.space.putRecord")
    #expect(claims["iat"] as? Int == 1000)
    #expect(claims["nonce"] as? String == "n-1")
    #expect(
      claims["ath"] as? String == WorkspaceDPoPKey.base64URL(Data(SHA256.hash(data: Data("token".utf8)))))

    var signatureText = parts[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while signatureText.count % 4 != 0 { signatureText += "=" }
    let signatureData = try #require(Data(base64Encoded: signatureText))
    let signature = try P256.Signing.ECDSASignature(rawRepresentation: signatureData)
    #expect(signingKey.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
  }

  @Test("A proof without a token or nonce leaves both out")
  func proofOmitsAbsentClaims() throws {
    let proof = try WorkspaceDPoPKey().proof(url: host, nonce: nil, accessToken: nil)
    let claims = try decoded(proof.split(separator: ".")[1])
    #expect(claims["ath"] == nil && claims["nonce"] == nil)
  }

  /// A host that wants a nonce first, then answers each call. Records what it was sent.
  private actor FakeHost {
    private(set) var requests: [URLRequest] = []
    private var challenged = false

    func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
      requests.append(request)
      let url = request.url ?? URL(fileURLWithPath: "/")
      func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) ?? HTTPURLResponse()
      }
      if !challenged {
        challenged = true
        return (Data(#"{"error":"use_dpop_nonce"}"#.utf8), response(401, ["DPoP-Nonce": "fresh"]))
      }
      if url.lastPathComponent == WorkspaceGroupWriter.getGroupAuth {
        return (Data(#"{"accessJwt":"group-token"}"#.utf8), response(200, ["DPoP-Nonce": "fresh"]))
      }
      return (Data("{}".utf8), response(200))
    }
  }

  @Test("Approving asks for a group token, retries with the host's nonce, then writes the membership")
  func approveWritesMembershipAsGroup() async throws {
    let fake = FakeHost()
    let writer = WorkspaceGroupWriter(
      hostOrigin: host,
      serviceToken: { "service-token" },
      transport: { await fake.answer($0) }
    )
    let space = WorkspaceGroupWriter.membersSpace(groupDID: group)
    try await writer.put(
      groupDID: group,
      space: space,
      collection: "org.atgrp.membership",
      rkey: member,
      record: ["$type": "org.atgrp.membership", "roles": ["member"], "createdAt": "2027-01-01T00:00:00Z"]
    )

    let requests = await fake.requests
    #expect(requests.count == 3)
    #expect(requests[0].url?.lastPathComponent == WorkspaceGroupWriter.getGroupAuth)
    #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer service-token")
    let retryProof = try #require(requests[1].value(forHTTPHeaderField: "DPoP"))
    let retryClaims = try decoded(retryProof.split(separator: ".")[1])
    #expect(retryClaims["nonce"] as? String == "fresh")

    let write = requests[2]
    #expect(write.url?.lastPathComponent == WorkspaceGroupWriter.putRecord)
    #expect(write.value(forHTTPHeaderField: "Authorization") == "DPoP group-token")
    let writeProof = try #require(write.value(forHTTPHeaderField: "DPoP"))
    let writeClaims = try decoded(writeProof.split(separator: ".")[1])
    #expect(writeClaims["ath"] != nil)
    let sent = try #require(write.httpBody)
    let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
    #expect(body["repo"] as? String == group)
    #expect(body["space"] as? String == space)
    #expect(body["rkey"] as? String == member)
    #expect((body["record"] as? [String: Any])?["roles"] as? [String] == ["member"])
  }

  @Test("A refusal for lack of permission says so in plain words")
  func refusalIsReadable() {
    #expect(WorkspaceGroupWriter.refusal(status: 403, data: Data()) == .notAllowed)
    let refused = WorkspaceGroupWriter.refusal(
      status: 400, data: Data(#"{"error":"InvalidRequest","message":"No such member"}"#.utf8))
    #expect(refused == .hostRefused(status: 400, name: "InvalidRequest", message: "No such member"))
    #expect(refused.errorDescription == "No such member")
  }

  @Test("A channel the person is already out of doesn't block leaving the workspace")
  func alreadyOutCountsAsLeft() {
    let outside = MlsError.InvalidState(message: "Invalid state: AccessOutsideMembershipInterval")
    #expect(WorkspaceOperations.isAlreadyOutOfConversation(outside))
    #expect(WorkspaceOperations.isAlreadyOutOfConversation(MlsError.MemberNotFound(message: "gone")))
    #expect(!WorkspaceOperations.isAlreadyOutOfConversation(MlsError.StorageError(message: "disk full")))
    #expect(!WorkspaceOperations.isAlreadyOutOfConversation(URLError(.notConnectedToInternet)))
  }

  @Test("The members space is the group's own")
  func membersSpaceAddress() {
    #expect(WorkspaceGroupWriter.membersSpace(groupDID: group).hasSuffix("\(group)/org.atgrp.members/self"))
  }

  @Test("Admins come first, then by handle, and search matches handle or DID")
  func memberFilter() {
    let members = [
      WorkspaceMemberItem(did: "did:plc:c", handle: "zed.test", roles: ["member"]),
      WorkspaceMemberItem(did: "did:plc:b", handle: "amy.test", roles: ["member"]),
      WorkspaceMemberItem(did: "did:plc:a", handle: "owner.test", roles: ["admin"])
    ]
    #expect(WorkspaceMembersModel.filter(members, query: "").map(\.did) == ["did:plc:a", "did:plc:b", "did:plc:c"])
    #expect(WorkspaceMembersModel.filter(members, query: " AMY ").map(\.did) == ["did:plc:b"])
    #expect(WorkspaceMembersModel.filter(members, query: "plc:c").map(\.did) == ["did:plc:c"])
  }

  @Test("People outside the workspace are named before being added to a channel")
  func outsidersAreFound() {
    #expect(MLSAddGroupMembersSheet.outsiders([member, group], workspaceMemberDIDs: [group]) == [member])
    #expect(MLSAddGroupMembersSheet.outsiders([member], workspaceMemberDIDs: [member]).isEmpty)
  }

  @Test("Pending joins are kept per account and forgotten once done")
  @MainActor
  func pendingJoinsPersist() throws {
    let defaults = try #require(UserDefaults(suiteName: "WorkspaceAdminTests.\(UUID().uuidString)"))
    let store = WorkspaceStore(operations: .live)
    store.rememberPendingJoin(" Design.groups.catbird.blue ", accountDID: group, defaults: defaults)
    store.rememberPendingJoin("design.groups.catbird.blue", accountDID: group, defaults: defaults)
    #expect(store.pendingJoinIdentifiers == ["design.groups.catbird.blue"])

    let reopened = WorkspaceStore(operations: .live)
    reopened.loadPendingJoins(accountDID: group, defaults: defaults)
    #expect(reopened.pendingJoinIdentifiers == ["design.groups.catbird.blue"])
    reopened.loadPendingJoins(accountDID: member, defaults: defaults)
    #expect(reopened.pendingJoinIdentifiers.isEmpty)

    store.forgetPendingJoin("design.groups.catbird.blue", accountDID: group, defaults: defaults)
    #expect(defaults.stringArray(forKey: WorkspaceStore.pendingJoinsKey(accountDID: group)) == [])
  }

  @Test("Channel unread counts come from the conversation list and clear when opened")
  @MainActor
  func channelUnreadCounts() {
    let store = WorkspaceStore(operations: .live)
    store.applyChannelUnreadCounts(from: [("a", 3), ("b", 0), ("a", 1)])
    #expect(store.channelUnreadCounts == ["a": 3])
    store.clearChannelUnread(conversationID: "a")
    #expect(store.channelUnreadCounts.isEmpty)
  }
}
