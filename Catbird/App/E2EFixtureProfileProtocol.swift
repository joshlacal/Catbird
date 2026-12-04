#if DEBUG
import Foundation
@testable import Petrel

/// Serves the local fixture session and its two profiles through the app’s ordinary XRPC reads.
final class E2EFixtureProfileProtocol: URLProtocol, @unchecked Sendable {
  struct Account: Sendable {
    let did: String
    let handle: String
    let displayName: String
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var accounts: [Account] = []
  nonisolated(unsafe) private static var sessionAccount: Account?

  /// Routes sessions created from now on through this protocol first, then the system defaults.
  static func install(serving accounts: [Account], activeDID: String) {
    lock.withLock {
      self.accounts = accounts
      sessionAccount = accounts.first { $0.did == activeDID }
    }
    NetworkService.setNetworkTestProtocolClasses(
      [E2EFixtureProfileProtocol.self] + (URLSessionConfiguration.ephemeral.protocolClasses ?? []))
  }

  static func switchSession(to did: String) throws -> Account {
    try lock.withLock {
      guard let account = accounts.first(where: { $0.did == did }) else { throw AuthError.invalidUserDID }
      sessionAccount = account
      return account
    }
  }

  private static func responseBody(for request: URLRequest) -> [String: Any]? {
    guard request.httpMethod == "GET", let url = request.url else { return nil }
    if url.path == "/xrpc/com.atproto.server.getSession", request.value(forHTTPHeaderField: "Authorization") == nil {
      return lock.withLock {
        sessionAccount.map { ["did": $0.did, "handle": $0.handle, "active": true] }
      }
    }
    guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }

    let fixture = lock.withLock { accounts }
    func profile(_ account: Account) -> [String: Any] {
      ["did": account.did, "handle": account.handle, "displayName": account.displayName,
       "followersCount": 0, "followsCount": 0, "postsCount": 1]
    }
    func account(_ actor: String) -> Account? {
      fixture.first { $0.did == actor || $0.handle == actor }
    }

    switch url.lastPathComponent {
    case "app.bsky.actor.getProfile":
      guard let actor = query.first(where: { $0.name == "actor" })?.value else { return nil }
      return account(actor).map(profile)
    case "app.bsky.actor.getProfiles":
      let actors = query.filter { $0.name == "actors" }.compactMap(\.value)
      let matches = actors.compactMap(account)
      guard !actors.isEmpty, matches.count == actors.count else { return nil }
      return ["profiles": matches.map(profile)]
    case "app.bsky.actor.searchActorsTypeahead":
      guard let term = query.first(where: { $0.name == "q" })?.value, !term.isEmpty else { return nil }
      let matches = fixture.filter {
        $0.handle.localizedCaseInsensitiveContains(term) || $0.displayName.localizedCaseInsensitiveContains(term)
      }
      return matches.isEmpty ? nil : ["actors": matches.map(profile)]
    default:
      return nil
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { responseBody(for: request) != nil }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let profileResponse = Self.responseBody(for: request),
          let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]),
          let body = try? JSONSerialization.data(withJSONObject: profileResponse)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
#endif
