import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

/// The picture of a feed or list comes from its creator. It stays hidden when the reader's moderation settings cover
/// the feed or list itself, or its creator.
@MainActor
@Suite("Moderation: pictures of feeds and lists", .serialized, .timeLimit(.minutes(2)))
struct CollectionArtworkModerationTests {
  enum Kind: String, CaseIterable, CustomTestStringConvertible {
    case feed, list
    var testDescription: String { rawValue }
  }

  struct Example: CustomTestStringConvertible {
    let testDescription: String
    let label: String
    var isOnCreator = false
    var source = ModerationPrefs.blueskyModerationDID
    var allowsPorn = false
    let isHidden: Bool
  }

  private static let creatorDID = "did:web:wren.test"

  static let examples = [
    Example(testDescription: "porn, adult content off", label: "porn", isHidden: true),
    Example(testDescription: "!hide, adult content on", label: "!hide", allowsPorn: true, isHidden: true),
    Example(testDescription: "porn on its creator", label: "porn", isOnCreator: true, isHidden: true),
    Example(testDescription: "porn, said by its creator", label: "porn", source: creatorDID, isHidden: true),
    Example(testDescription: "porn, which the reader allows", label: "porn", allowsPorn: true, isHidden: false),
    Example(
      testDescription: "porn, from a labeler the reader doesn’t use", label: "porn", source: "did:plc:other-labeler",
      isHidden: false)
  ]

  @Test("Labels decide whether the picture shows", arguments: Kind.allCases, examples)
  func labelsDecide(kind: Kind, example: Example) async throws {
    let picture = try redPicture()
    defer { try? FileManager.default.removeItem(at: picture) }
    let labeled = try artwork(of: kind, picture: picture, example: example)
    let unlabeled = try artwork(of: kind, picture: picture, example: nil)
    let content = HStack(spacing: 0) {
      labeled
      unlabeled
    }
    .environment(\.moderationPolicy, policy(allowsPorn: example.allowsPorn))
    let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: windowScene)
    window.frame = CGRect(x: 0, y: 0, width: AvatarSize.lg * 2, height: AvatarSize.lg)
    let controller = UIHostingController(rootView: content)
    controller.safeAreaRegions = []
    window.rootViewController = controller
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    // Beside it, the same picture without labels tells when both had the time to load.
    try await PostListTestSupport.waitUntil(window: window) { isRed(at: AvatarSize.lg * 1.5, in: window) }
    try await Task.sleep(for: .milliseconds(100))

    #expect(isRed(at: AvatarSize.lg * 0.5, in: window) == !example.isHidden)
  }

  @ViewBuilder
  private func artwork(of kind: Kind, picture: URL, example: Example?) throws -> some View {
    let labels = try example.map { example in
      let item = "at://\(Self.creatorDID)/app.bsky.graph.list/warblers"
      return [
        try ModerationFixtures.label(
          example.label, uri: example.isOnCreator ? Self.creatorDID : item, src: example.source)
      ]
    }
    let isOnCreator = example?.isOnCreator == true
    let creator = AppBskyActorDefs.ProfileView(
      did: try DID(didString: Self.creatorDID), handle: try Handle(handleString: "wren.test"),
      labels: isOnCreator ? labels : nil)
    let uri = try ATProtocolURI(uriString: "at://\(Self.creatorDID)/app.bsky.graph.list/warblers")
    let cid = CIDString(CID.fromDAGCBOR(Data("warblers".utf8)))
    let avatar = URI(uriString: picture.absoluteString)
    switch kind {
    case .feed:
      FeedArtwork(
        feed: AppBskyFeedDefs.GeneratorView(
          uri: uri, cid: cid, did: try DID(didString: "did:web:feed.test"), creator: creator, displayName: "Warblers",
          avatar: avatar, labels: isOnCreator ? nil : labels, indexedAt: ATProtocolDate(date: .now)))
    case .list:
      ListAvatarView(
        list: AppBskyGraphDefs.ListView(
          uri: uri, cid: cid, creator: creator, name: "Warblers", purpose: .appbskygraphdefscuratelist,
          avatar: avatar, labels: isOnCreator ? nil : labels, indexedAt: ATProtocolDate(date: .now)))
    }
  }

  private func policy(allowsPorn: Bool) -> ModerationPolicy {
    let ignoresPorn = ContentLabelPreference(labelerDid: nil, label: "porn", visibility: "ignore")
    return ModerationPolicy(
      accountDID: "did:web:me.test", serverAdultContentEnabled: allowsPorn,
      contentLabelPrefs: allowsPorn ? [ignoresPorn] : [], labelerDIDs: [], labelerDefinitions: [:], isConfirmed: true)
  }

  private func redPicture() throws -> URL {
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
    let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
      context.cgContext.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
      context.fill(bounds)
    }
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
    try #require(image.pngData()).write(to: url)
    return url
  }

  private func isRed(at column: CGFloat, in window: UIWindow) -> Bool {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
      window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    guard let picture = image.cgImage, let pixels = try? RenderedPixels(image: picture, scale: 1) else { return false }
    return pixels.color(at: CGPoint(x: column, y: AvatarSize.lg / 2)).isSolidRed
  }
}
