import CatbirdShared
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@MainActor
@Suite("Catbird spam label visual rendering")
struct CatbirdSpamLabelRenderingTests {
  private static let viewerDID = "did:plc:viewer1234567890"
  private static let intelDID = AutomatedFunnelLabelPolicy.primaryLabelerDID

  private func makeLabel(val: String, uri: String) throws -> ComAtprotoLabelDefs.Label {
    ComAtprotoLabelDefs.Label(
      ver: 1,
      src: try DID(didString: Self.intelDID),
      uri: URI(uriString: uri),
      val: val,
      cts: ATProtocolDate(date: Date()),
      exp: ATProtocolDate(date: Date().addingTimeInterval(14 * 86_400))
    )
  }

  private func makeNotification(
    reason: String,
    token: String,
    authorDID: String,
    labels: [ComAtprotoLabelDefs.Label]
  ) throws -> AppBskyNotificationListNotifications.Notification {
    let author = AppBskyActorDefs.ProfileView(
      did: try DID(didString: authorDID),
      handle: try Handle(handleString: "\(token).bsky.social"),
      displayName: "Account \(token)",
      labels: labels
    )
    return AppBskyNotificationListNotifications.Notification(
      uri: try ATProtocolURI(uriString: "at://\(authorDID)/app.bsky.feed.post/\(token)"),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      author: author,
      reason: reason,
      record: .data(.object([:])),
      isRead: false,
      indexedAt: ATProtocolDate(date: Date())
    )
  }

  @Test("ProfileHeader renders Catbird follow-spam pill and notice banner cleanly")
  func rendersProfileFollowSpamPillAndBanner() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    let botDID = "did:plc:followbotvisual"
    let profile = try AutomatedFunnelTestFixtures.makeProfile(
      did: botDID,
      handle: "massfollowbot.bsky.social",
      displayName: "Promo Follow Bot",
      description: "Follows 10,000 accounts/day promoting external links.",
      labels: [try makeLabel(val: "follow-spam", uri: botDID)],
      isFollowedByViewer: false
    )
    let viewModel = ProfileViewModel(client: client, userDID: botDID, currentUserDID: Self.viewerDID)
    let content = VStack(spacing: 0) {
      Rectangle()
        .fill(Color(uiColor: .secondarySystemBackground))
        .frame(height: 96)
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
    .environment(\.moderationPolicy, AutomatedFunnelTestFixtures.policy())
    .applyAppStateEnvironment(appState)
    .environment(SceneNavigationContext(appState: appState, sceneID: UUID()))
    .background(Color(uiColor: .systemBackground))

    let image = try await snapshot(view: content, width: 402)
    #expect(image.size.width == 402)
    #expect(image.size.height > 260)
    try writeSnapshotIfRequested(image, filename: "profile-follow-spam-pill-and-banner.png")
  }

  @Test("Folded spam notifications drawer renders reason badges and caught rows cleanly")
  func rendersExpandedFoldedSpamDrawer() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    let foldedGroups = try makeFoldedSpamGroups()
    let content = foldedSpamDrawerView(groups: foldedGroups, appState: appState)

    let image = try await snapshot(view: content, width: 402)
    #expect(image.size.width == 402)
    #expect(image.size.height > 200)
    try writeSnapshotIfRequested(image, filename: "notifications-folded-spam-reasons.png")
  }

  private func makeFoldedSpamGroups() throws -> [GroupedNotification] {
    let followNotif = try makeNotification(
      reason: "follow",
      token: "followspam1",
      authorDID: "did:plc:followbotvisual",
      labels: [try makeLabel(val: "follow-spam", uri: "did:plc:followbotvisual")]
    )
    let promoNotif = try makeNotification(
      reason: "mention",
      token: "promospam1",
      authorDID: "did:plc:promobotvisual",
      labels: [try makeLabel(val: "solicitation-funnel", uri: "did:plc:promobotvisual")]
    )
    return [
      GroupedNotification(
        id: "folded-follow",
        type: .follow,
        notifications: [followNotif],
        subjectPost: nil,
        parentPost: nil,
        pageNumber: 0
      ),
      GroupedNotification(
        id: "folded-promo",
        type: .mention,
        notifications: [promoNotif],
        subjectPost: nil,
        parentPost: nil,
        pageNumber: 0
      )
    ]
  }

  private func foldedSpamDrawerView(
    groups: [GroupedNotification],
    appState: AppState
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      FoldedSpamNotificationsRow(
        count: 2,
        reasons: ["Follow Spam", "Solicitation Funnel"],
        isExpanded: .constant(true)
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)

      ForEach(groups) { group in
        let reason = group.type == .follow ? "Follow Spam" : "Solicitation Funnel"
        VStack(alignment: .leading, spacing: Space.xs) {
          CatbirdBadge(Text(reason), systemImage: "shield.lefthalf.filled", tone: .warning)
            .padding(.horizontal, Space.screenMargin)
          NotificationCard(
            group: group,
            onTap: { _ in },
            path: .constant(CatbirdNavigationPath())
          )
        }
      }
    }
    .padding(.bottom, Space.lg)
    .environment(\.moderationPolicy, AutomatedFunnelTestFixtures.policy())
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
    if let directory = ProcessInfo.processInfo.environment["SPAM_LABEL_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: directory).appendingPathComponent(filename)
      try image.pngData()?.write(to: url)
    }
  }
}
