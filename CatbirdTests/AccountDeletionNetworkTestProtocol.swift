import Foundation
import os

@testable import Catbird

struct AccountDeletionTestSessionHandle: Sendable {
  let session: URLSession
  let recordedURLs: OSAllocatedUnfairLock<[URL]>
  let testID: String
}

private struct AccountDeletionTestRouteConfig: Sendable {
  let redirectStatus: Int?
  let redirectTarget: URL?
  let failureError: URLError?
  let recordedURLs: OSAllocatedUnfairLock<[URL]>
}

final class AccountDeletionRedirectTestURLProtocol: URLProtocol, @unchecked Sendable {
  private static let testIDHeader = "X-Catbird-AccountDeletion-RedirectTest-ID"
  private static let configs = OSAllocatedUnfairLock(initialState: [String: AccountDeletionTestRouteConfig]())
  private let cancelled = OSAllocatedUnfairLock(initialState: false)

  static let publicResolver: WebFetchURLPolicy.AddressResolver = { _ in
    [.v4(WebFetchURLPolicy.IPv4Address(bytes: [93, 184, 216, 34]))]
  }

  static func makeSession(
    redirectStatus: Int? = nil,
    redirectTarget: URL? = nil,
    failureError: URLError? = nil
  ) -> AccountDeletionTestSessionHandle {
    let testID = UUID().uuidString
    let recordedURLs = OSAllocatedUnfairLock(initialState: [URL]())
    let config = AccountDeletionTestRouteConfig(
      redirectStatus: redirectStatus,
      redirectTarget: redirectTarget,
      failureError: failureError,
      recordedURLs: recordedURLs
    )
    configs.withLock { $0[testID] = config }
    let sessionConfig = URLSessionConfiguration.ephemeral
    sessionConfig.httpCookieStorage = nil
    sessionConfig.urlCache = nil
    sessionConfig.urlCredentialStorage = nil
    sessionConfig.httpAdditionalHeaders = [testIDHeader: testID]
    sessionConfig.protocolClasses = [AccountDeletionRedirectTestURLProtocol.self]
    return AccountDeletionTestSessionHandle(
      session: URLSession(configuration: sessionConfig),
      recordedURLs: recordedURLs,
      testID: testID
    )
  }

  static func unregister(testID: String) {
    configs.withLock { _ = $0.removeValue(forKey: testID) }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard !cancelled.withLock({ $0 }), let url = request.url else { return }
    let config = request.value(forHTTPHeaderField: Self.testIDHeader).flatMap { testID in
      Self.configs.withLock { $0[testID] }
    }
    guard let config else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    config.recordedURLs.withLock { $0.append(url) }
    if let failureError = config.failureError {
      client?.urlProtocol(self, didFailWithError: failureError)
      return
    }
    if let status = config.redirectStatus, let target = config.redirectTarget, url.host != target.host {
      guard
        let response = HTTPURLResponse(
          url: url,
          statusCode: status,
          httpVersion: "HTTP/1.1",
          headerFields: ["Location": target.absoluteString]
        )
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      var redirected = request
      redirected.url = target
      client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
      guard !cancelled.withLock({ $0 }) else { return }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data())
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    guard
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json"]
      )
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(#"{"accessJwt":"leaked-token"}"#.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {
    cancelled.withLock { $0 = true }
  }
}
