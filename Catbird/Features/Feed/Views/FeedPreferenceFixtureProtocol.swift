#if DEBUG && os(iOS)
  import Foundation
  @testable import Petrel

  /// Synthetic viewer, generator, and post payloads for `FeedPreferenceMenuUIFixture`.
  enum FeedPreferenceFixtureData {
    static let viewerDID = "did:plc:feedpreffixtureviewer"
    static let generatorDID = "did:web:feed-pref-fixture.invalid"
    static let creatorDID = "did:plc:feedpreffixturegen"
    static let authorDID = "did:plc:feedpreffixtureauthor"
    static let feedURI = "at://\(creatorDID)/app.bsky.feed.generator/local-proof"
    static let postURI = "at://\(authorDID)/app.bsky.feed.post/proof1"
    static let postText = "Local feed preference proof post."
    static let feedContext = "fixture-ctx-1"
    static let reqID = "fixture-req-1"
    static let expectedProxyHeader = "\(generatorDID)#bsky_fg"

    static func generatorResponse(acceptsInteractions: Bool) throws -> Data {
      let timestamp = Date.now.ISO8601Format()
      let creator: [String: Any] = [
        "did": creatorDID,
        "handle": "generator.fixture.invalid",
        "displayName": "Local Generator"
      ]
      let view: [String: Any] = [
        "uri": feedURI,
        "cid": CID.fromDAGCBOR(Data(feedURI.utf8)).string,
        "did": generatorDID,
        "creator": creator,
        "displayName": "Local Proof Feed",
        "acceptsInteractions": acceptsInteractions,
        "indexedAt": timestamp
      ]
      let payload: [String: Any] = ["view": view, "isOnline": true, "isValid": true]
      return try JSONSerialization.data(withJSONObject: payload)
    }

    static func feedResponse() throws -> Data {
      let timestamp = Date.now.ISO8601Format()
      let author: [String: Any] = [
        "did": authorDID,
        "handle": "author.fixture.invalid",
        "displayName": "Fixture Author",
        "viewer": [String: Bool]()
      ]
      let post: [String: Any] = [
        "uri": postURI,
        "cid": CID.fromDAGCBOR(Data(postURI.utf8)).string,
        "author": author,
        "record": [
          "$type": "app.bsky.feed.post",
          "text": postText,
          "createdAt": timestamp
        ],
        "indexedAt": timestamp,
        "replyCount": 0,
        "repostCount": 0,
        "likeCount": 0
      ]
      let item: [String: Any] = [
        "post": post,
        "feedContext": feedContext,
        "reqId": reqID
      ]
      return try JSONSerialization.data(withJSONObject: ["feed": [item]])
    }
  }

  /// Fail-closed local `URLProtocol` for `FeedPreferenceMenuUIFixture`.
  /// Serves only synthetic generator/feed reads and records `sendInteractions` posts;
  /// rejects every other host or XRPC method so live network traffic can never leak.
  final class FeedPreferenceFixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Snapshot: Sendable, Equatable {
      var moreCount = 0
      var lessCount = 0
      var proxyValidCount = 0
      var unexpectedCount = 0
    }

    private struct State {
      var isInstalled = false
      var acceptsInteractions = true
      var failSend = false
      var snapshot = Snapshot()
      var onUpdate: (@Sendable (Snapshot) -> Void)?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    static func install(
      acceptsInteractions: Bool,
      failSend: Bool,
      onUpdate: @escaping @Sendable (Snapshot) -> Void
    ) throws {
      let initial = lock.withLock { () -> Snapshot in
        state = State(
          isInstalled: true,
          acceptsInteractions: acceptsInteractions,
          failSend: failSend,
          snapshot: Snapshot(),
          onUpdate: onUpdate
        )
        return state.snapshot
      }
      onUpdate(initial)
      guard URLProtocol.registerClass(Self.self) else {
        lock.withLock { state.isInstalled = false }
        throw URLError(.cannotLoadFromNetwork)
      }
      NetworkService.setNetworkTestProtocolClasses([Self.self])
    }

    static func uninstall() {
      let wasInstalled = lock.withLock { () -> Bool in
        let previous = state.isInstalled
        state.isInstalled = false
        state.onUpdate = nil
        return previous
      }
      guard wasInstalled else { return }
      URLProtocol.unregisterClass(Self.self)
      NetworkService.setNetworkTestProtocolClasses(nil)
    }

    override static func canInit(with request: URLRequest) -> Bool {
      guard let scheme = request.url?.scheme?.lowercased() else { return false }
      return scheme == "http" || scheme == "https"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      guard let url = request.url, url.host == "127.0.0.1", url.path.hasPrefix("/xrpc/") else {
        recordUnexpected()
        client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        return
      }
      let method = String(url.path.dropFirst("/xrpc/".count))
      handle(method: method, url: url)
    }

    override func stopLoading() {}

    private func handle(method: String, url: URL) {
      do {
        switch method {
        case "app.bsky.feed.getFeedGenerator":
          let accepts = Self.lock.withLock { Self.state.acceptsInteractions }
          let body = try FeedPreferenceFixtureData.generatorResponse(acceptsInteractions: accepts)
          deliver(statusCode: 200, data: body, url: url)
        case "app.bsky.feed.getFeed":
          let body = try FeedPreferenceFixtureData.feedResponse()
          deliver(statusCode: 200, data: body, url: url)
        case "app.bsky.feed.sendInteractions":
          handleSendInteractions(url: url)
        case "app.bsky.actor.getPreferences":
          deliver(statusCode: 200, data: Data(#"{"preferences":[]}"#.utf8), url: url)
        case "app.bsky.labeler.getServices":
          deliver(statusCode: 200, data: Data(#"{"views":[]}"#.utf8), url: url)
        case "blue.catbird.intel.getSpamLabels":
          deliver(statusCode: 200, data: Data(#"{"labels":[]}"#.utf8), url: url)
        default:
          recordUnexpected()
          client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        }
      } catch {
        client?.urlProtocol(self, didFailWithError: error)
      }
    }

    private func handleSendInteractions(url: URL) {
      let shouldFail = Self.lock.withLock { Self.state.failSend }
      if shouldFail {
        deliver(statusCode: 503, data: Data(#"{"error":"Unavailable"}"#.utf8), url: url)
        return
      }
      let body = readBody(from: request)
      let proxyHeader = request.value(forHTTPHeaderField: "atproto-proxy")
      let parsed = parseInteractions(body: body)
      guard parsed.feed == FeedPreferenceFixtureData.feedURI else {
        recordUnexpected()
        deliver(statusCode: 400, data: Data(#"{"error":"UnexpectedFeed"}"#.utf8), url: url)
        return
      }
      let proxyValid = proxyHeader == FeedPreferenceFixtureData.expectedProxyHeader
      let update = Self.lock.withLock { () -> (Snapshot, (@Sendable (Snapshot) -> Void)?) in
        for event in parsed.events {
          if event == "app.bsky.feed.defs#requestMore" {
            Self.state.snapshot.moreCount += 1
            if proxyValid { Self.state.snapshot.proxyValidCount += 1 }
          } else if event == "app.bsky.feed.defs#requestLess" {
            Self.state.snapshot.lessCount += 1
            if proxyValid { Self.state.snapshot.proxyValidCount += 1 }
          }
        }
        return (Self.state.snapshot, Self.state.onUpdate)
      }
      update.1?(update.0)
      deliver(statusCode: 200, data: Data("{}".utf8), url: url)
    }

    private func parseInteractions(body: Data) -> (feed: String?, events: [String]) {
      guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        return (nil, [])
      }
      let feed = object["feed"] as? String
      let items = object["interactions"] as? [[String: Any]] ?? []
      let events = items.compactMap { item -> String? in
        guard (item["item"] as? String) == FeedPreferenceFixtureData.postURI else { return nil }
        return item["event"] as? String
      }
      return (feed, events)
    }

    private func readBody(from request: URLRequest) -> Data {
      if let body = request.httpBody { return body }
      guard let stream = request.httpBodyStream else { return Data() }
      stream.open()
      defer { stream.close() }
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(buffer, count: read)
      }
      return data
    }

    private func recordUnexpected() {
      let update = Self.lock.withLock { () -> (Snapshot, (@Sendable (Snapshot) -> Void)?) in
        Self.state.snapshot.unexpectedCount += 1
        return (Self.state.snapshot, Self.state.onUpdate)
      }
      update.1?(update.0)
    }

    private func deliver(statusCode: Int, data: Data, url: URL) {
      guard
        let response = HTTPURLResponse(
          url: url,
          statusCode: statusCode,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "application/json"]
        )
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    }
  }
#endif
