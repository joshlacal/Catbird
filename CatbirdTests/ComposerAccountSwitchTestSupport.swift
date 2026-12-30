//
//  ComposerAccountSwitchTestSupport.swift
//  CatbirdTests
//

import CoreGraphics
import Foundation
import ImageIO
import Petrel
import SwiftUI
import Testing

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

@testable import Catbird

actor RecordedClientUploads {
  struct Entry: Sendable {
    let clientLabel: String
    let mimeType: String
    let cid: String
  }

  private(set) var entries: [Entry] = []
  private(set) var resolvedAlternateDIDs: [String] = []
  private var counter = 0

  func recordAlternateResolution(did: String) {
    resolvedAlternateDIDs.append(did)
  }

  func recordUpload(clientLabel: String, mimeType: String, size: Int) -> Blob {
    counter += 1
    let tag = "\(clientLabel)-blob-\(counter)"
    let cid = CID.fromDAGCBOR(Data(tag.utf8))
    entries.append(Entry(clientLabel: clientLabel, mimeType: mimeType, cid: cid.string))
    return Blob(type: "blob", ref: ATProtoLink(cid: cid), mimeType: mimeType, size: size)
  }
}

actor DownloadGate {
  private let gatedCallIndex: Int
  private var callCount = 0
  private var startedContinuations: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuations: [CheckedContinuation<Void, Never>] = []
  private var hasStarted = false
  private var isReleased = false

  init(gatedCallIndex: Int = 1) {
    self.gatedCallIndex = gatedCallIndex
  }

  func recordCallAndWaitIfGated() async {
    callCount += 1
    guard callCount == gatedCallIndex else { return }
    hasStarted = true
    let starters = startedContinuations
    startedContinuations.removeAll()
    for continuation in starters {
      continuation.resume()
    }
    if isReleased { return }
    await withCheckedContinuation { continuation in
      releaseContinuations.append(continuation)
    }
  }

  func waitUntilStarted() async {
    if hasStarted { return }
    await withCheckedContinuation { continuation in
      startedContinuations.append(continuation)
    }
  }

  func release() {
    isReleased = true
    let waiters = releaseContinuations
    releaseContinuations.removeAll()
    for continuation in waiters {
      continuation.resume()
    }
  }
}

actor MultiAccountThreadSubmitCapture {
  private(set) var posts: [String] = []
  private(set) var facets: [[AppBskyRichtextFacet]] = []
  private(set) var embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?] = []

  func record(
    posts: [String],
    facets: [[AppBskyRichtextFacet]],
    embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?]
  ) {
    self.posts = posts
    self.facets = facets
    self.embeds = embeds
  }
}

@MainActor
struct ComposerAccountSwitchHarness {
  let appState: AppState
  let viewModel: PostComposerViewModel
  let recorder: RecordedClientUploads
  let thumbJPEG: Data

  static func make(
    primaryDID: String,
    downloadGate: DownloadGate? = nil
  ) async throws -> ComposerAccountSwitchHarness {
    let primaryClient = await ATProtoClient(
      baseURL: try #require(URL(string: "https://primary.pds.test"))
    )
    let altClient = await ATProtoClient(
      baseURL: try #require(URL(string: "https://alt.pds.test"))
    )
    let appState = await ComposerAccountSwitchFixtures.makeAgeClearedAppState(
      userDID: primaryDID,
      client: primaryClient
    )
    let viewModel = PostComposerViewModel(appState: appState)
    let recorder = RecordedClientUploads()
    let thumbJPEG = try ComposerAccountSwitchFixtures.makeJPEG()

    viewModel.alternateClientResolverForTesting = { did in
      await recorder.recordAlternateResolution(did: did)
      return altClient
    }
    viewModel.thumbnailDownloadForTesting = { url in
      let response = try #require(
        HTTPURLResponse(
          url: url,
          statusCode: 200,
          httpVersion: nil,
          headerFields: ["Content-Type": "image/jpeg"]
        )
      )
      if let downloadGate {
        await downloadGate.recordCallAndWaitIfGated()
      }
      return (thumbJPEG, response)
    }
    viewModel.clientBlobUploadForTesting = { client, data, mimeType in
      let label = client === altClient ? "alt" : (client === primaryClient ? "primary" : "other")
      return await recorder.recordUpload(clientLabel: label, mimeType: mimeType, size: data.count)
    }
    return ComposerAccountSwitchHarness(
      appState: appState,
      viewModel: viewModel,
      recorder: recorder,
      thumbJPEG: thumbJPEG
    )
  }
}

enum ComposerAccountSwitchFixtures {
  @MainActor
  static func makeAgeClearedAppState(
    userDID: String,
    client: ATProtoClient
  ) async -> AppState {
    let checker = AgeAccessControlledChecker()
    let appState = AppState(userDID: userDID, client: client, regulatoryChecker: checker)
    let joined = await ageAccessJoinedRefresh(appState.ageAccess)
    await checker.waitForCalls(1)
    await checker.resolve(1, with: .none)
    await joined.value
    return appState
  }

  static func makeJPEG(width: Int = 16, height: Int = 16) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    )
    context.setFillColor(CGColor(red: 0.25, green: 0.55, blue: 0.75, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
    )
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  @MainActor
  static func makeLoadedPhoto(altText: String) throws -> PostComposerViewModel.MediaItem {
    let data = try makeJPEG(width: 24, height: 24)
    var item = PostComposerViewModel.MediaItem()
    item.rawData = data
    #if os(iOS)
      item.image = Image(uiImage: try #require(UIImage(data: data)))
    #else
      item.image = Image(nsImage: try #require(NSImage(data: data)))
    #endif
    item.altText = altText
    item.aspectRatio = CGSize(width: 24, height: 24)
    item.isLoading = false
    return item
  }

  static func makeTenorGif(previewURL: String) -> TenorGif {
    let mediaItem = TenorMediaItem(
      url: "https://media.tenor.test/sample.gif",
      dims: [320, 240],
      duration: nil,
      preview: previewURL,
      size: 1024
    )
    let previewItem = TenorMediaItem(
      url: previewURL,
      dims: [320, 240],
      duration: nil,
      preview: previewURL,
      size: 512
    )
    let formats = TenorMediaFormats(
      gif: mediaItem, mediumgif: nil, tinygif: nil, nanogif: nil,
      mp4: nil, loopedmp4: nil, tinymp4: nil, nanomp4: nil,
      webm: nil, tinywebm: nil, nanowebm: nil, webp: nil,
      gifpreview: previewItem, tinygifpreview: nil, nanogifpreview: nil
    )
    return TenorGif(
      id: "gif-1",
      title: "Sample GIF",
      content_description: "Sample GIF description",
      itemurl: "https://tenor.test/view/sample-gif-1",
      url: "https://tenor.test/view/sample-gif-1",
      tags: ["sample"],
      media_formats: formats,
      created: 0,
      flags: [],
      hasaudio: false,
      content_description_source: "fixture"
    )
  }
}
