import BluemojiKit
import Foundation
import Testing

/// The same alias in two collections. No network or account access is required.
private final class CompositionCatalogProtocol: URLProtocol {
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.lastPathComponent == "blue.moji.collection.searchItems",
      request.httpMethod == "GET", request.value(forHTTPHeaderField: "Authorization") == nil,
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let cid = "bafyreigcbejsa3332dexqnqg5t5nx5d46g57u2nndfotuiwjsq3hvsmkfa"
    let asset = "bafkreid2gz6qqan76e5ixrw2tgrwof5aqhulxj2gqptryn7j7s4og5vepm"
    let blob = """
      {"ref":{"$link":"\(asset)"},"size":21278,"$type":"blob","mimeType":"image/png"}
      """
    let items = ["did:plc:w5pfavrjij2ax3ur34tvbkg2", "did:plc:kmzpsik7s5y5fwu7nnkngfx4"].map { did in
      """
      {"uri":"at://\(did)/blue.moji.collection.item/wave","did":"\(did)","name":":wave:","cid":"\(cid)",
      "alt":"A waving hand","formats":{"$type":"blue.moji.collection.item#formats_v1","png_128":\(blob)},
      "stickerFormats":{"$type":"blue.moji.collection.item#stickerFormats_v0","png_512":\(blob)}}
      """
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{\"items\":[\(items.joined(separator: ","))]}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

extension BluemojiCompositionTests {
  func catalogItems() async throws -> (BluemojiItem, BluemojiItem) {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CompositionCatalogProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    let page = try await BluemojiCatalog(session: session).search(query: "wave")
    try #require(page.items.count == 2)
    return (page.items[0], page.items[1])
  }
}
