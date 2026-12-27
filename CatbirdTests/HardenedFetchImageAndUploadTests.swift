import CoreGraphics
import Foundation
import ImageIO
import Petrel
import Testing

@testable import Catbird

extension HardenedFetchCallersTests {
  // MARK: - CopilotImageSupport

  @Test("CopilotImageSupport loads public HTTPS images and rejects private IPs")
  func copilotImageSupportLoadsPublicAndRejectsPrivateIP() async throws {
    HardenedCallerStubProtocol.reset()
    let pngData = try makeMinimalPNGData()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://images.example/valid.png",
      plan: .body(mime: "image/png", data: pngData)
    )
    let image = try await CopilotImageSupport.loadImage(
      URL(string: "https://images.example/valid.png")!,
      fetcher: makeStubFetcher()
    )
    #expect(image.width > 0 && image.height > 0)

    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://internal.images.example/pic.png",
      plan: .body(mime: "image/png", data: pngData),
      host: "internal.images.example",
      resolvesTo: "169.254.169.254"
    )
    await #expect(throws: (any Error).self) {
      _ = try await CopilotImageSupport.loadImage(
        URL(string: "https://internal.images.example/pic.png")!,
        fetcher: makeStubFetcher()
      )
    }
    #expect(HardenedCallerStubProtocol.recordedRequests().isEmpty)
  }

  @Test("CopilotImageSupport rejects redirects and responses larger than 8 MiB")
  func copilotImageSupportRejectsRedirectAndOversize() async {
    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://redirect.images.example/pic.png",
      plan: .redirect(location: "https://other.images.example/pic.png")
    )
    await #expect(throws: (any Error).self) {
      _ = try await CopilotImageSupport.loadImage(
        URL(string: "https://redirect.images.example/pic.png")!,
        fetcher: makeStubFetcher()
      )
    }
    #expect(!HardenedCallerStubProtocol.recordedRequests().contains { $0.url?.host == "other.images.example" })

    HardenedCallerStubProtocol.reset()
    let oversized = Data(repeating: 0, count: CopilotImageSupport.maximumDownloadBytes + 1)
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://large.images.example/huge.png",
      plan: .body(mime: "image/png", data: oversized)
    )
    await #expect(throws: (any Error).self) {
      _ = try await CopilotImageSupport.loadImage(
        URL(string: "https://large.images.example/huge.png")!,
        fetcher: makeStubFetcher()
      )
    }
  }
}

/// Answers slowly but steadily, so only a limit on the whole transfer can cut it off.
private final class SlowUploadProtocol: URLProtocol, @unchecked Sendable {
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url,
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])
    else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    Task.detached { [self] in
      for _ in 0..<6 {
        try? await Task.sleep(for: .milliseconds(500))
        client?.urlProtocol(self, didLoad: Data([0x41]))
      }
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

@Suite("Legacy video upload time limit")
struct LegacyVideoUploadTimeoutTests {
  private func client(totalTimeout: TimeInterval?) -> URLSessionVideoHTTPClient {
    URLSessionVideoHTTPClient(totalTimeout: totalTimeout) {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [SlowUploadProtocol.self]
      return configuration
    }
  }

  @Test("A steady transfer may outlast the idle timeout when the total allows it")
  func steadyTransferOutlastsIdleTimeout() async throws {
    var request = URLRequest(url: try #require(URL(string: "https://video.example/upload")))
    request.timeoutInterval = 2

    let (data, response) = try await client(totalTimeout: 60).perform(request, fileURL: nil, onProgress: nil)
    #expect(response.statusCode == 200)
    #expect(data.count == 6)

    await #expect(throws: URLError.self) {
      _ = try await client(totalTimeout: nil).perform(request, fileURL: nil, onProgress: nil)
    }
  }

  @Test("The single-request upload allows hours in total")
  @MainActor
  func legacyUploadAllowsHours() async throws {
    let manager = MediaUploadManager(client: await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL))
    let client = try #require(manager.videoHTTPClient as? URLSessionVideoHTTPClient)
    #expect(try #require(client.totalTimeout) >= 3600)
  }
}
