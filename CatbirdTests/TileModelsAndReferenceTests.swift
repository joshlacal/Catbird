import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Tile Models and Reference Tests")
struct TileModelsAndReferenceTests {
  @Test("Decodes full Nov 2026 ing.dasl.masl TileRecord with fractional seconds, partial sizing, prev CID-link, and resource headers")
  func decodesFullNov2026TileRecord() throws {
    let json = """
    {
      "$type": "ing.dasl.masl",
      "cid": "bafyreiei43iqqdbyvllk4uwt72k3lippamhgodlnlxuyapttkouvx4umq4",
      "createdAt": "2026-10-02T15:26:26.697Z",
      "tile": {
        "name": "Minesweeper",
        "short_name": "Mines",
        "description": "Classic game as a Web Tile",
        "categories": ["games", "puzzle"],
        "background_color": "#111111",
        "theme_color": "#222222",
        "prev": { "$link": "bafyreiprevversioncid1234567890" },
        "icons": [{ "src": "/icon.png", "sizes": "192x192", "purpose": "any" }],
        "screenshots": [{ "src": "/banner.png", "sizes": "800x450", "label": "Board" }],
        "sizing": {
          "height": 320,
          "fit": "height"
        },
        "resources": {
          "/": {
            "src": {
              "$type": "blob",
              "ref": { "$link": "bafkreie2grvv6epokcwlxyj3dexqf2hkhuwxop2pg4p7koagzmg3frn4xi" },
              "size": 424,
              "mimeType": "application/octet-stream"
            }
          },
          "/app.wasm": {
            "src": {
              "$type": "blob",
              "ref": { "$link": "bafkreidlp7lrqz67tyzlcsxaj6w5emgrjfdtuqwivy5dgnbf25lrczq6mq" },
              "size": 1024,
              "mimeType": "application/octet-stream"
            }
          },
          "/index.html": {
            "src": {
              "$type": "blob",
              "ref": { "$link": "bafkreiaawqr5g5huk7mhztnyafqva5z7g3xuunmpz5tqqgg6usbkjfbpba" },
              "size": 512,
              "mimeType": "application/octet-stream"
            },
            "content-type": "text/html; charset=utf-8",
            "content-language": "en-US",
            "link": "</style.css>; rel=preload",
            "speculation-rules": "/rules.json",
            "Content-Security-Policy": "default-src 'self'"
          }
        }
      }
    }
    """

    let data = Data(json.utf8)
    let record = try JSONDecoder().decode(TileRecord.self, from: data)

    #expect(record.cid == "bafyreiei43iqqdbyvllk4uwt72k3lippamhgodlnlxuyapttkouvx4umq4")
    #expect(record.tile.name == "Minesweeper")
    #expect(record.tile.shortName == "Mines")
    #expect(record.tile.backgroundColor == "#111111")
    #expect(record.tile.themeColor == "#222222")
    #expect(record.tile.prev == TileResourceRef(link: "bafyreiprevversioncid1234567890"))

    let sizing = try #require(record.tile.sizing)
    #expect(sizing.width == nil)
    #expect(sizing.height == 320)
    #expect(sizing.minWidth == nil)
    #expect(sizing.minHeight == nil)
    #expect(sizing.maxWidth == nil)
    #expect(sizing.maxHeight == nil)
    #expect(sizing.fit == .height)

    // Verify fractional-seconds timestamp decoded accurately (2026-10-02T15:26:26.697Z)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let expectedDate = try #require(formatter.date(from: "2026-10-02T15:26:26.697Z"))
    #expect(abs(record.createdAt.timeIntervalSince(expectedDate)) < 0.002)

    let root = try #require(record.tile.resources["/"])
    #expect(root.contentType == nil)
    #expect(root.resolvedContentType(for: "/") == "text/html")
    #expect(root.src.cidString == "bafkreie2grvv6epokcwlxyj3dexqf2hkhuwxop2pg4p7koagzmg3frn4xi")

    let wasm = try #require(record.tile.resources["/app.wasm"])
    #expect(wasm.contentType == nil)
    #expect(wasm.resolvedContentType(for: "/app.wasm") == "application/wasm")

    let index = try #require(record.tile.resources["/index.html"])
    #expect(index.contentType == "text/html; charset=utf-8")
    #expect(index.resolvedContentType(for: "/index.html") == "text/html; charset=utf-8")
    #expect(index.headers["content-language"] == "en-US")
    #expect(index.headers["link"] == "</style.css>; rel=preload")
    #expect(index.headers["speculation-rules"] == "/rules.json")
    #expect(index.headers["content-security-policy"] == "default-src 'self'")
  }

  @Test("Decodes legacy bare prev string and direct $link CID resource source")
  func decodesLegacyPrevStringAndBareCIDLinkResource() throws {
    let json = """
    {
      "cid": "bafyreitest123",
      "createdAt": "2026-10-02T15:26:26.000Z",
      "tile": {
        "name": "Legacy Tile",
        "prev": "bafyreilegacyprevcid",
        "resources": {
          "/": {
            "src": { "$link": "bafkreidirectcidlink123456" },
            "content-type": "text/html"
          }
        }
      }
    }
    """

    let record = try JSONDecoder().decode(TileRecord.self, from: Data(json.utf8))
    #expect(record.tile.prev == TileResourceRef(link: "bafyreilegacyprevcid"))

    let root = try #require(record.tile.resources["/"])
    #expect(root.src.cidString == "bafkreidirectcidlink123456")
    #expect(root.contentType == "text/html")
  }

  @Test("Decodes createdAt without fractional seconds")
  func decodesCreatedAtWithoutFractionalSeconds() throws {
    let json = """
    {
      "cid": "bafyreitest456",
      "createdAt": "2026-10-02T15:26:26Z",
      "tile": {
        "name": "No Fractional Seconds",
        "resources": {
          "/": {
            "src": { "$link": "bafkreidirectcidlink123456" },
            "content-type": "text/html"
          }
        }
      }
    }
    """

    let record = try JSONDecoder().decode(TileRecord.self, from: Data(json.utf8))
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    let expectedDate = try #require(formatter.date(from: "2026-10-02T15:26:26Z"))
    #expect(abs(record.createdAt.timeIntervalSince(expectedDate)) < 0.001)

    // Round-trip encode & decode
    let encoded = try JSONEncoder().encode(record)
    let roundTripped = try JSONDecoder().decode(TileRecord.self, from: encoded)
    #expect(abs(roundTripped.createdAt.timeIntervalSince(expectedDate)) < 0.002)
  }

  @Test("Detects appmosphe.re handle and DID URLs and cleans preview title suffix")
  func detectsAppmosphereHandleAndDIDURLs() throws {
    let handleURL = try #require(URL(string: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24"))
    let thumbURL = try #require(URL(string: "https://cdn.bsky.app/thumb.jpg"))
    let handleRef = try #require(
      TileReference.detect(
        url: handleURL,
        title: "Awaken · appmosphe.re",
        description: "Interactive demo",
        thumbnailURL: thumbURL
      )
    )
    #expect(handleRef.authority == .handle("rpg.actor"))
    #expect(handleRef.rkey == "3n3kjmiklzk24")
    #expect(handleRef.previewTitle == "Awaken")
    #expect(handleRef.previewDescription == "Interactive demo")
    #expect(handleRef.previewThumbnailURL == thumbURL)
    #expect(handleRef.sourceURL == handleURL)
    #expect(handleRef.canonicalATURI == "at://rpg.actor/ing.dasl.masl/3n3kjmiklzk24")
    #expect(handleRef.appmosphereURL == URL(string: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24"))
    #expect(handleRef.displayAuthority == "@rpg.actor")

    let didURL = try #require(
      URL(string: "https://www.appmosphe.re/did:plc:izttpdp3l6vss5crelt5kcux/3mcjwwoqjqs2v")
    )
    let didRef = try #require(TileReference.detect(url: didURL, title: "Minesweeper · appmosphe.re"))
    #expect(didRef.authority == .did("did:plc:izttpdp3l6vss5crelt5kcux"))
    #expect(didRef.rkey == "3mcjwwoqjqs2v")
    #expect(didRef.previewTitle == "Minesweeper")
    #expect(didRef.canonicalATURI == "at://did:plc:izttpdp3l6vss5crelt5kcux/ing.dasl.masl/3mcjwwoqjqs2v")
    #expect(didRef.appmosphereURL == URL(string: "https://appmosphe.re/did:plc:izttpdp3l6vss5crelt5kcux/3mcjwwoqjqs2v"))
  }

  @Test("Rejects non-tile appmosphe.re pages and invalid URLs")
  func rejectsNonTileAppmospherePagesAndInvalidURLs() throws {
    let rejectedStrings = [
      "https://appmosphe.re/feed",
      "https://appmosphe.re/tiles",
      "https://appmosphe.re/authors",
      "https://appmosphe.re/publish",
      "https://appmosphe.re/developers",
      "https://appmosphe.re/about",
      "https://appmosphe.re/search",
      "https://appmosphe.re/api/tiles",
      "https://appmosphe.re/img/logo.png",
      "https://appmosphe.re/static/main.js",
      "https://appmosphe.re/js/app.js",
      "https://appmosphe.re/index",
      "https://appmosphe.re/@rpg.actor",
      "https://appmosphe.re/@rpg.actor/a/b",
      "https://appmosphe.re/@rpg.actor/..",
      "https://appmosphe.re/@rpg.actor/.",
      "https://user:pass@appmosphe.re/@rpg.actor/3n3kjmiklzk24",
      "javascript:alert(1)",
      "https://example.com/@rpg.actor/3n3kjmiklzk24",
    ]

    for urlString in rejectedStrings {
      let url = try #require(URL(string: urlString))
      #expect(TileReference.detect(url: url) == nil, "Expected nil for \(urlString)")
    }
  }

  @Test("Detects ing.dasl.masl reference from ViewExternal.associatedRefs")
  func detectsAssociatedRefsIngDaslMasl() throws {
    let tileURI = try ATProtocolURI(uriString: "at://did:plc:abc1234567890/ing.dasl.masl/3m123")
    let strongRef = ComAtprotoRepoStrongRef(
      uri: tileURI,
      cid: CIDString(try CID.parse("bafkreie2grvv6epokcwlxyj3dexqf2hkhuwxop2pg4p7koagzmg3frn4xi"))
    )
    let external = AppBskyEmbedExternal.ViewExternal(
      uri: URI(uriString: "https://example.com/demo"),
      title: "Demo Tile",
      description: "Associated ref tile",
      thumb: URI(uriString: "https://example.com/thumb.png"),
      associatedRefs: [strongRef]
    )

    let detected = try #require(TileReference.detect(external: external))
    #expect(detected.authority == .did("did:plc:abc1234567890"))
    #expect(detected.rkey == "3m123")
    #expect(detected.sourceURL == URL(string: "https://example.com/demo"))
    #expect(detected.previewTitle == "Demo Tile")
    #expect(detected.previewDescription == "Associated ref tile")
    #expect(detected.previewThumbnailURL == URL(string: "https://example.com/thumb.png"))
  }

  @Test("Detects direct ing.dasl.masl AT URIs and rejects other collections")
  func detectsDirectATURI() throws {
    let didRef = try #require(TileReference.detect(atURI: "at://did:plc:abc/ing.dasl.masl/3m123"))
    #expect(didRef.authority == .did("did:plc:abc"))
    #expect(didRef.rkey == "3m123")
    #expect(didRef.canonicalATURI == "at://did:plc:abc/ing.dasl.masl/3m123")

    let handleRef = try #require(TileReference.detect(atURI: "at://robin.berjon.com/ing.dasl.masl/bad"))
    #expect(handleRef.authority == .handle("robin.berjon.com"))
    #expect(handleRef.rkey == "bad")
    #expect(handleRef.canonicalATURI == "at://robin.berjon.com/ing.dasl.masl/bad")

    // Uppercase scheme AT:// handled consistently both directly and via detect(url:)
    let upperRef = try #require(TileReference.detect(atURI: "AT://did:plc:abc/ing.dasl.masl/3m123"))
    #expect(upperRef.authority == .did("did:plc:abc"))
    #expect(upperRef.rkey == "3m123")
    let upperURL = try #require(URL(string: "AT://robin.berjon.com/ing.dasl.masl/bad"))
    #expect(TileReference.detect(url: upperURL)?.canonicalATURI == "at://robin.berjon.com/ing.dasl.masl/bad")

    // CRLF control-character injection in manifest content-type falls back safely to extension inference
    let crlfResource = TileResource(
      src: TileResourceSource(directLink: "bafkreidirectcidlink123456"),
      contentType: "text/html\r\nX-Injected: evil"
    )
    #expect(crlfResource.resolvedContentType(for: "/") == "text/html")
    #expect(crlfResource.resolvedContentType(for: "/app.wasm") == "application/wasm")

    #expect(TileReference.detect(atURI: "at://did:plc:abc/app.bsky.feed.post/3m123") == nil)
    #expect(TileReference.detect(atURI: "at://did:plc:abc/ing.dasl.masl/3m123/extra") == nil)
    #expect(TileReference.detect(atURI: "at://did:plc:abc/ing.dasl.masl/..") == nil)
    #expect(TileReference.detect(atURI: "https://did:plc:abc/ing.dasl.masl/3m123") == nil)
  }
}
