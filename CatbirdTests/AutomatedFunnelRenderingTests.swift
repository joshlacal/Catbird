import CatbirdShared
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@MainActor
@Suite("Automated-funnel visual rendering")
struct AutomatedFunnelRenderingTests {
  private typealias Fix = AutomatedFunnelTestFixtures

  @Test("Thread automated-funnel disclosure row renders cleanly in collapsed and expanded states")
  func rendersThreadAutomatedFunnelCollapsedAndExpanded() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Fix.viewerDID, client: client)
    let threadItems = try makeRenderThreadItems()
    let itemsByID = Dictionary(uniqueKeysWithValues: threadItems.map { ($0.uri.uriString(), $0) })
    let builderItems = threadItems.map {
      ThreadRowBuilder.Item($0, moderationPolicy: Fix.policy(), now: Fix.referenceNow)
    }

    let cases: [(Bool, String)] = [
      (false, "thread-automated-funnel-collapsed.png"),
      (true, "thread-automated-funnel-expanded.png")
    ]
    for (expanded, filename) in cases {
      let rows = ThreadRowBuilder.build(
        items: builderItems,
        mode: .tree,
        maxIndentLevels: ThreadReplyGeometry.compactMaxIndentLevels,
        isAutomatedFunnelRepliesExpanded: expanded
      )
      let content = makeThreadSnapshotView(rows: rows, itemsByID: itemsByID, appState: appState)
      let image = try await snapshot(view: content, width: 402)
      #expect(image.size.width == 402)
      #expect(image.size.height > (expanded ? 450 : 250))
      try writeSnapshotIfRequested(image, filename: filename)
    }
  }

  @Test("ProfileHeader renders inline automated-funnel bio context callout above bio and links")
  func rendersProfileBioContextCallout() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Fix.viewerDID, client: client)
    let botDID = "did:plc:expostoo"
    let profile = try Fix.makeProfile(
      did: botDID,
      handle: "expostoo.bsky.social",
      displayName: "Teo Exposto",
      description:
        "Food lover & everyday nutrition notes. Track calories: t.me/your_food_calories_bot?start=bsky_en24_b",
      website: "https://t.me/your_food_calories_bot?start=bsky_en24_b",
      labels: [try Fix.label(uri: botDID, exp: Date().addingTimeInterval(14 * 86_400))],
      isFollowedByViewer: false
    )
    let viewModel = ProfileViewModel(client: client, userDID: botDID, currentUserDID: Fix.viewerDID)
    let content = VStack(spacing: 0) {
      Rectangle()
        .fill(Color(uiColor: .secondarySystemBackground))
        .frame(height: 112)
      ProfileHeader(
        profile: profile,
        viewModel: viewModel,
        appState: appState,
        isEditingProfile: .constant(false),
        path: .constant(CatbirdNavigationPath()),
        screenWidth: 402,
        hideAvatar: false
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.bottom, Space.lg)
    }
    .environment(\.moderationPolicy, Fix.policy())
    .applyAppStateEnvironment(appState)
    .environment(SceneNavigationContext(appState: appState, sceneID: UUID()))
    .background(Color(uiColor: .systemBackground))

    let image = try await snapshot(view: content, width: 402)
    #expect(image.size.width == 402)
    #expect(image.size.height > 260)
    try writeSnapshotIfRequested(image, filename: "profile-automated-funnel-callout.png")
  }

  private func makeRenderThreadItems() throws -> [AppBskyUnspeccedGetPostThreadV2.ThreadItem] {
    let anchor = try Fix.makePost(
      .init(
        rkey: "anchor", authorDID: "did:plc:chef", handle: "marina.bsky.social", displayName: "Marina",
        text: "Made roasted tomato & garlic pasta tonight — anyone have a favorite finishing herb combo?"
      )
    )
    let human1 = try Fix.makePost(
      .init(
        rkey: "human1", authorDID: "did:plc:cook1", handle: "devon.bsky.social", displayName: "Devon",
        text: "Fresh basil + lemon zest right before plating is unbeatable.", parent: anchor.uri
      )
    )
    let human2 = try Fix.makePost(
      .init(
        rkey: "human2", authorDID: "did:plc:cook2", handle: "priya.bsky.social", displayName: "Priya",
        text: "Toasted pine nuts and a little flaky salt if you want crunch too!", parent: anchor.uri
      )
    )
    let bot1 = try Fix.makePost(
      .init(
        rkey: "bot1", authorDID: "did:plc:expostoo", handle: "expostoo.bsky.social", displayName: "Teo Exposto",
        text: "That roasted tomato glaze looks hearty — how many calories does a bowl like that usually run?",
        parent: anchor.uri, authorLabels: [try Fix.label(uri: "did:plc:expostoo")]
      )
    )
    let bot2 = try Fix.makePost(
      .init(
        rkey: "bot2", authorDID: "did:plc:dudagaspardi", handle: "dudagaspardi.bsky.social", displayName: "Tyler Moss",
        text: "Love the color on the sauce — curious what the protein macro split looks like on this!",
        parent: anchor.uri, authorLabels: [try Fix.label(uri: "did:plc:dudagaspardi")]
      )
    )
    return [
      Fix.threadItem(anchor, depth: 0), Fix.threadItem(bot1, depth: 1),
      Fix.threadItem(human1, depth: 1), Fix.threadItem(bot2, depth: 1), Fix.threadItem(human2, depth: 1)
    ]
  }

  private func makeThreadSnapshotView(
    rows: [ThreadRow],
    itemsByID: [String: AppBskyUnspeccedGetPostThreadV2.ThreadItem],
    appState: AppState
  ) -> some View {
    let path = Binding.constant(CatbirdNavigationPath())
    return VStack(spacing: 0) {
      ForEach(rows) { row in
        if row.kind == .anchor, let anchorPost = itemsByID[row.id]?.post {
          ThreadAnchorPostView(post: anchorPost, showsLineFromParent: row.lineIn, path: path, appState: appState)
        } else {
          ThreadRowView(
            row: row,
            threadItem: itemsByID[row.id],
            parentAuthor: row.parentID.flatMap { itemsByID[$0]?.post?.author },
            path: path,
            appState: appState
          )
        }
      }
    }
    .applyAppStateEnvironment(appState)
    .environment(SceneNavigationContext(appState: appState, sceneID: UUID()))
    .background(Color(uiColor: .systemBackground))
  }

  private func snapshot<V: View>(view: V, width: CGFloat) async throws -> UIImage {
    let controller = UIHostingController(rootView: view)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 800))
    window.rootViewController = controller
    window.isHidden = false
    let height = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    window.frame = CGRect(x: 0, y: 0, width: width, height: height)
    controller.view.frame = window.bounds
    controller.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(250))

    let renderer = UIGraphicsImageRenderer(bounds: controller.view.bounds)
    let image = renderer.image { _ in
      controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
    }
    window.isHidden = true
    return image
  }

  private func writeSnapshotIfRequested(_ image: UIImage, filename: String) throws {
    if let directory = ProcessInfo.processInfo.environment["THREAD_ROW_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: directory).appendingPathComponent(filename)
      try image.pngData()?.write(to: url)
    }
  }
}
