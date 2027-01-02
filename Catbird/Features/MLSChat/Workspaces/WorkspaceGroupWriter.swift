import CryptoKit
import Foundation
import Petrel

/// A proof that a request comes from the holder of a key (DPoP, RFC 9449), signed with a key that
/// lives only for one group write.
struct WorkspaceDPoPKey: Sendable {
  private let key: P256.Signing.PrivateKey

  init(key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) {
    self.key = key
  }

  /// The proof for one POST to `url`. `accessToken` is named when the request carries one.
  func proof(
    url: URL,
    nonce: String?,
    accessToken: String?,
    now: Date = Date(),
    identifier: String = UUID().uuidString
  ) throws -> String {
    let point = key.publicKey.x963Representation
    let header: [String: Any] = [
      "typ": "dpop+jwt",
      "alg": "ES256",
      "jwk": [
        "kty": "EC",
        "crv": "P-256",
        "x": Self.base64URL(Data(point.dropFirst().prefix(32))),
        "y": Self.base64URL(Data(point.suffix(32)))
      ]
    ]
    var claims: [String: Any] = [
      "jti": identifier,
      "htm": "POST",
      "htu": Self.targetURI(url),
      "iat": Int(now.timeIntervalSince1970)
    ]
    if let nonce { claims["nonce"] = nonce }
    if let accessToken {
      claims["ath"] = Self.base64URL(Data(SHA256.hash(data: Data(accessToken.utf8))))
    }
    let signingInput =
      try Self.base64URL(JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]))
      + "." + Self.base64URL(JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys]))
    let signature = try key.signature(for: Data(signingInput.utf8))
    return signingInput + "." + Self.base64URL(signature.rawRepresentation)
  }

  /// The address a proof names: no query and no fragment.
  static func targetURI(_ url: URL) -> String {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url.absoluteString
    }
    components.query = nil
    components.fragment = nil
    return components.string ?? url.absoluteString
  }

  static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

enum WorkspaceGroupWriteError: UserFacingLocalizedError, Equatable {
  case notAllowed
  case hostRefused(status: Int, name: String?, message: String?)
  case badHost
  /// The person is out of the workspace, but this device could not take them out of its channels.
  case removedButStillInChannels
  /// One or more of the workspace's channels could not be left, so the workspace was kept.
  case couldNotLeaveChannels

  var errorDescription: String? {
    switch self {
    case .notAllowed:
      String(
        localized: "Your role in this workspace doesn't allow that.",
        comment: "Shown when the workspace host refuses a member-management action."
      )
    case .hostRefused(_, _, let message):
      message
        ?? String(
          localized: "The workspace host refused the request.",
          comment: "Generic error when a workspace host rejects an admin action."
        )
    case .removedButStillInChannels:
      String(
        localized:
          "Removed from the workspace, but not yet from its channels. Open Workspace Settings and use Fix under Channel Membership.",
        comment: "Shown when a removed member could not be taken out of the channels right away."
      )
    case .couldNotLeaveChannels:
      String(
        localized: "Couldn't leave every channel, so you're still in this workspace. Try again.",
        comment: "Shown when leaving a workspace stopped because a channel could not be left."
      )
    case .badHost:
      String(
        localized: "This workspace's host address isn't valid.",
        comment: "Error when a workspace host URL cannot be used."
      )
    }
  }
}

/// Sends one request and returns its body and response. Replaced in tests.
typealias WorkspaceHostTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Writes records in a group's spaces as the group, the way the group host's own tools do: a
/// member with the right role asks the host for a short-lived group token bound to a fresh key,
/// then writes with it. The app uses this to approve and remove workspace members.
struct WorkspaceGroupWriter: Sendable {
  static let getGroupAuth = "org.atgrp.internal.getGroupAuth"
  static let putRecord = "com.atproto.space.putRecord"
  static let deleteRecord = "com.atproto.space.deleteRecord"

  let hostOrigin: URL
  /// A token from the member's own server that lets them call `getGroupAuth` on the host.
  let serviceToken: @Sendable () async throws -> String
  var transport: WorkspaceHostTransport = WorkspaceGroupWriter.liveTransport
  var key = WorkspaceDPoPKey()
  /// A token from the member's own server for one read method on the host. Needed by `records`.
  var readToken: (@Sendable (_ method: String) async throws -> String)?

  static let liveTransport: WorkspaceHostTransport = { request in
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return (data, http)
  }

  static func membersSpace(groupDID: String) -> String {
    "\(ATProtocolURI.spaceURIPrefix)\(groupDID)/org.atgrp.members/self"
  }

  /// Puts `record` at `rkey` of `collection` in `space`, as the group.
  func put(groupDID: String, space: String, collection: String, rkey: String, record: [String: Any]) async throws {
    let token = try await groupToken(groupDID: groupDID, space: space)
    let body: [String: Any] = [
      "repo": groupDID, "space": space, "collection": collection, "rkey": rkey, "record": record
    ]
    _ = try await send(Self.putRecord, authorization: "DPoP \(token)", accessToken: token, body: body)
  }

  /// Deletes the record at `rkey` of `collection` in `space`, as the group.
  func delete(groupDID: String, space: String, collection: String, rkey: String) async throws {
    let token = try await groupToken(groupDID: groupDID, space: space)
    let body: [String: Any] = ["repo": groupDID, "space": space, "collection": collection, "rkey": rkey]
    _ = try await send(Self.deleteRecord, authorization: "DPoP \(token)", accessToken: token, body: body)
  }

  private func groupToken(groupDID: String, space: String) async throws -> String {
    let service = try await serviceToken()
    let data = try await send(
      Self.getGroupAuth,
      authorization: "Bearer \(service)",
      accessToken: nil,
      body: ["group": groupDID, "space": space]
    )
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let token = object["accessJwt"] as? String, !token.isEmpty
    else {
      throw WorkspaceGroupWriteError.hostRefused(status: 200, name: nil, message: nil)
    }
    return token
  }

  /// POSTs `body` to `nsid` on the host with a fresh proof. The host may first answer with the
  /// nonce it wants in the proof; the request is then sent once more with it.
  private func send(
    _ nsid: String,
    authorization: String,
    accessToken: String?,
    body: [String: Any]
  ) async throws -> Data {
    let url = hostOrigin.appendingPathComponent("xrpc/\(nsid)")
    let payload = try JSONSerialization.data(withJSONObject: body)
    var nonce: String?
    var last: (Data, HTTPURLResponse)?
    for attempt in 0...1 {
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.timeoutInterval = 20
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      request.setValue(authorization, forHTTPHeaderField: "Authorization")
      request.setValue(
        try key.proof(url: url, nonce: nonce, accessToken: accessToken),
        forHTTPHeaderField: "DPoP"
      )
      request.httpBody = payload
      let (data, response) = try await transport(request)
      last = (data, response)
      let offered = response.value(forHTTPHeaderField: "DPoP-Nonce")
      let wantsNonce = (400...401).contains(response.statusCode) && offered != nil && offered != nonce
      guard attempt == 0, wantsNonce else { break }
      nonce = offered
    }
    guard let (data, response) = last else { throw URLError(.badServerResponse) }
    guard (200..<300).contains(response.statusCode) else {
      throw Self.refusal(status: response.statusCode, data: data)
    }
    return data
  }

  static func refusal(status: Int, data: Data) -> WorkspaceGroupWriteError {
    let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    let name = object?["error"] as? String
    if status == 403 || name == "NotAllowed" || name == "Forbidden" {
      return .notAllowed
    }
    return .hostRefused(status: status, name: name, message: object?["message"] as? String)
  }
}
