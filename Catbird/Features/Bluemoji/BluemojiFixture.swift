#if DEBUG && os(iOS)
  import BluemojiKit
  import Foundation
  import ImageIO
  import Petrel
  import SwiftUI
  import UIKit
  import UniformTypeIdentifiers

  /// Local catalog for --social-actions-ui-fixture and CATBIRD_POST_PREVIEW
  /// set to bluemoji, composer, chatImage or story. Its session accepts no writes.
  enum BluemojiFixture {
    private static let examples = [
      ("wave", "👋", "Waving hand"), ("sprout", "🌱", "Sprouting seed"),
      ("sparkles", "✨", "Bright sparkles"), ("smile", "😊", "Happy face"),
      ("bubble", "🫧", "Bubbles"), ("cactus", "🌵", "Cactus"),
      ("teacup", "🍵", "Hot tea"), ("heart", "💚", "Green heart"),
      ("comet", "☄️", "A passing comet"), ("hibiscus", "🌺", "Hibiscus flower"),
      ("tulip", "🌷", "Pink tulip"), ("rocket", "🚀", "Rocket launch")
    ]

    @MainActor
    static func catalog() -> BluemojiCatalog {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [Stub.self]
      return BluemojiCatalog(
        configuration: .init(host: URL(string: "https://127.0.0.1")!), session: URLSession(configuration: config))
    }

    @MainActor
    static func renderer() -> BluemojiRenderer {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [Stub.self]
      return BluemojiRenderer(
        configuration: .init(host: URL(string: "https://127.0.0.1")!), session: URLSession(configuration: configuration)
      )
    }

    private static func asset(_ name: String) -> String { CID.fromDAGCBOR(Data(name.utf8)).string }

    // Only the full-size variant fails. The tiny smile should still work.
    @MainActor private static var failFirstSticker =
      ProcessInfo.processInfo.arguments.contains("--bluemoji-fail-first-sticker")

    @MainActor
    private static func artwork(_ url: URL) throws -> Data {
      if url.lastPathComponent == asset("smile-sticker") {
        if failFirstSticker {
          failFirstSticker = false
          throw URLError(.cannotDecodeContentData)
        }
        return drawing("🥳")
      }
      guard let row = examples.first(where: { asset($0.0) == url.lastPathComponent })
      else { throw URLError(.badServerResponse) }
      if row.0 == "bubble" { return try animatedBubbles() }
      return drawing(row.1)
    }

    private static let did = "did:plc:w5pfavrjij2ax3ur34tvbkg2"

    private static func reference(_ alias: String) -> [String: Any] {
      ["uri": "at://\(did)/blue.moji.collection.item/\(alias)", "name": ":\(alias):", "cid": asset("ref-\(alias)")]
    }

    private static var records: [[String: Any]] {
      examples.map { name, _, alt in
        let animated = name == "bubble"
        let blob: [String: Any] = [
          "$type": "blob", "ref": ["$link": asset(name)], "mimeType": animated ? "image/gif" : "image/png",
          "size": 12_000
        ]
        var item = reference(name)
        item["did"] = did
        item["alt"] = alt
        item["formats"] =
          ["$type": "blue.moji.collection.item#formats_v1", (animated ? "gif_128" : "png_128"): blob]
          as [String: Any]
        if name != "bubble" && name != "sprout" {
          var sticker = blob
          if name == "smile" { sticker["ref"] = ["$link": asset("smile-sticker")] }
          item["stickerFormats"] =
            ["$type": "blue.moji.collection.item#stickerFormats_v0", "png_512": sticker] as [String: Any]
        }
        return item
      }
    }

    private static func response(_ url: URL) async throws -> Data {
      if url.path.hasPrefix("/img/") { return try await artwork(url) }
      let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      func query(_ key: String) -> String? { params.first { $0.name == key }?.value }
      let body: [String: Any]
      switch url.lastPathComponent {
      case "blue.moji.feed.getTrending":
        let ranked: [[String: Any]] = examples.map { name, _, _ in
          var ref = reference(name)
          ref["formats"] = [
            "$type": "blue.moji.richtext.facet#formats_v1", (name == "bubble" ? "gif_128" : "png_128"): asset(name)
          ]
          return ["count": 3, "emoji": ref]
        }
        body = ["period": "week", "items": ranked]
      case "blue.moji.collection.getItem":
        guard let name = query("name")?.trimmingCharacters(in: CharacterSet(charactersIn: ":")),
          let item = records.first(where: { $0["name"] as? String == ":\(name):" })
        else { throw URLError(.badServerResponse) }
        body = ["uri": "at://\(did)/blue.moji.collection.item/\(name)", "item": item]
      case "blue.moji.collection.searchItems":
        body = search(records, term: query("q") ?? "", cursor: query("cursor"))
      case "blue.moji.collection.listCollection":
        body = ["items": []]
      default:
        throw URLError(.unsupportedURL)
      }
      return try JSONSerialization.data(withJSONObject: body)
    }

    private static func search(_ records: [[String: Any]], term: String, cursor: String?) -> [String: Any] {
      // The first garden page has an inline item only. A sticker arrives on the next page.
      if term == "garden" {
        if cursor == "more-plants" {
          return ["items": records.filter { $0["name"] as? String == ":cactus:" }]
        }
        return ["items": records.filter { $0["name"] as? String == ":sprout:" }, "cursor": "more-plants"]
      }
      return ["items": records.filter { ($0["name"] as? String)?.localizedCaseInsensitiveContains(term) == true }]
    }

    @MainActor
    private static func drawing(_ mark: String) -> Data {
      let size = CGSize(width: 112, height: 112)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
        let font = AppUIFont.font(.environmentDefault, size: 88, weight: .regular, textStyle: .largeTitle).withSize(88)
        let string = NSAttributedString(string: mark, attributes: [.font: font])
        let bounds = string.size()
        string.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2))
      }
    }

    /// Two distinct transparent frames to exercise the still shown before attaching.
    @MainActor
    static func animatedBubbles() throws -> Data {
      let bytes = NSMutableData()
      guard let output = CGImageDestinationCreateWithData(bytes, UTType.gif.identifier as CFString, 2, nil)
      else { throw BluemojiError.invalidImage }
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let renderer = UIGraphicsImageRenderer(size: CGSize(width: 112, height: 112), format: format)
      for color in [CatbirdHue.pond.uiInk, CatbirdHue.mulberry.uiInk] {
        let frame = renderer.image { context in
          color.setFill()
          context.cgContext.fillEllipse(in: CGRect(x: 8, y: 32, width: 72, height: 72))
          context.cgContext.fillEllipse(in: CGRect(x: 70, y: 4, width: 36, height: 36))
          context.cgContext.setBlendMode(.clear)
          context.cgContext.fillEllipse(in: CGRect(x: 24, y: 44, width: 14, height: 14))
          context.cgContext.fillEllipse(in: CGRect(x: 78, y: 10, width: 8, height: 8))
        }
        guard let image = frame.cgImage else { throw BluemojiError.invalidImage }
        CGImageDestinationAddImage(output, image, nil)
      }
      guard CGImageDestinationFinalize(output) else { throw BluemojiError.invalidImage }
      return bytes as Data
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
      private var work: Task<Void, Never>?
      override static func canInit(with request: URLRequest) -> Bool { true }
      override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
      override func stopLoading() { work?.cancel() }

      override func startLoading() {
        work = Task {
          do {
            guard let url = request.url, url.host == "127.0.0.1", request.httpMethod == "GET",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { throw URLError(.unsupportedURL) }
            let data = try await BluemojiFixture.response(url)
            try Task.checkCancellation()
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
          } catch {
            if !Task.isCancelled { client?.urlProtocol(self, didFailWithError: error) }
          }
        }
      }
    }
  }

  /// Public feed fixtures pass through the actual record and quote renderers.
  struct BluemojiFeedFixture: View {
    let appState: AppState
    @Environment(\.bluemojiCatalog) private var catalog
    @State private var path = CatbirdNavigationPath()
    @State private var renderer = BluemojiFixture.renderer()
    @State private var posts = [AppBskyFeedDefs.PostView]()
    @State private var failed = false

    var body: some View {
      ScrollView {
        if failed {
          CatbirdNotice(tone: .warning, message: "The sample stickers couldn’t be loaded.")
        } else if posts.isEmpty {
          ProgressView()
        }
        ForEach(posts, id: \.uri) { post in
          PostView(
            post: post, grandparentAuthor: nil, isParentPost: false, isSelectable: false,
            path: $path, appState: appState)
          CatbirdHairline()
        }
      }
      .environment(\.bluemojiRendererOverride, renderer)
      .task {
        guard posts.isEmpty else { return }
        do { posts = try await samplePosts() } catch { failed = true }
      }
    }

    private func samplePosts() async throws -> [AppBskyFeedDefs.PostView] {
      let sample = SocialActionsFixtureData.post
      let did = "did:plc:w5pfavrjij2ax3ur34tvbkg2"
      let wave = try await catalog.item(did: did, name: ":wave:")
      let rocket = try await catalog.item(did: did, name: ":rocket:")
      guard let first = wave.stickerEmbed, let second = rocket.stickerEmbed else { throw BluemojiError.unavailable }
      let now = ATProtocolDate(date: Date())
      let prefix = "Hello, world! "
      let inline = try await catalog.item(did: did, name: ":sprout:")
      let plain = AppBskyFeedPost(
        text: prefix + inline.name, facets: [inline.facet(byteStart: prefix.utf8.count)],
        embed: .unexpected(first), createdAt: now)
      let stars = try await catalog.item(did: did, name: ":sparkles:")
      let quotePrefix = "Ready for liftoff "
      let quoted = AppBskyFeedPost(
        text: quotePrefix + stars.name, facets: [stars.facet(byteStart: quotePrefix.utf8.count)],
        embed: .unexpected(second), createdAt: now)
      let record = AppBskyEmbedRecord.ViewRecord(
        uri: try ATProtocolURI(uriString: "at://did:plc:socialfixtureauthor/app.bsky.feed.post/quoted"),
        cid: CIDString(CID.fromDAGCBOR(Data("quoted".utf8))), author: sample.author,
        value: .record(quoted), indexedAt: now)
      let view = AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewRecord(record))
      return [
        AppBskyFeedDefs.PostView(
          uri: sample.uri, cid: sample.cid, author: sample.author, record: .record(plain), indexedAt: now),
        AppBskyFeedDefs.PostView(
          uri: try ATProtocolURI(uriString: "at://did:plc:socialfixtureauthor/app.bsky.feed.post/outer"),
          cid: CIDString(CID.fromDAGCBOR(Data("outer".utf8))), author: sample.author,
          record: .record(AppBskyFeedPost(text: "See you up there!", createdAt: now)),
          embed: .appBskyEmbedRecordView(view), indexedAt: now)
      ]
    }
  }
#endif
