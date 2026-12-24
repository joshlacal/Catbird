#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Feed post header accessibility")
  struct FeedPostHeaderAccessibilityTests {
    private struct Fixture {
      let typography: FeedRowTypography
      let layout: FeedRowLayout
      let displayName: String
      let handle: String
      let timeText: String
    }

    private func fixture(
      displayName: String = "Alice Rivera",
      handle: String = "@alice.test",
      timeText: String = "3m",
      verified: VerificationBadgeKind? = nil,
      width: CGFloat = 390
    ) throws -> Fixture {
      let typography = FeedRowTypography.resolved(
        fontManager: FontManager(),
        boldText: false,
        contentSize: UIApplication.shared.preferredContentSizeCategory
      )
      let layout = FeedRowLayoutEngine.layout(
        FeedRowLayoutInput(
          postID: "p",
          width: width,
          typography: typography,
          displayName: displayName,
          handle: handle,
          timeText: timeText,
          verificationSymbol: verified?.symbolName,
          text: NSAttributedString(string: "body"),
          contentSignature: try FeedRowTestPosts.signature()
        )
      )
      return Fixture(
        typography: typography,
        layout: layout,
        displayName: displayName,
        handle: handle,
        timeText: timeText
      )
    }

    private func apply(
      _ fixture: Fixture,
      to view: FeedPostHeaderLineView,
      verification: VerificationBadgeKind? = nil,
      hideVerificationBadges: Bool = false
    ) {
      view.configure(
        fixture.layout,
        displayName: fixture.displayName,
        handle: fixture.handle,
        timeText: fixture.timeText,
        timeAccessibilityLabel: "3 minutes ago",
        verification: verification,
        typography: fixture.typography,
        metadataColor: .secondaryLabel,
        originX: 0,
        hideVerificationBadges: hideVerificationBadges
      )
    }

    @Test("Recycled header drops hidden badge and handle from VoiceOver elements")
    func reuseExcludesHiddenBadgeAndHandleFromVoiceOver() throws {
      let verifiedRoomy = try fixture(
        displayName: "Code Wright", handle: "@codewright.bsky.social", verified: .regular, width: 390)
      let view = FeedPostHeaderLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 60))
      apply(verifiedRoomy, to: view, verification: .regular)
      #expect(
        (view.accessibilityElements as? [UIView]) == [
          view.nameLabelForTesting, view.badgeViewForTesting, view.handleLabelForTesting, view.timeLabelForTesting
        ]
      )

      let unverifiedTight = try fixture(
        displayName: String(repeating: "Codetaur Long ", count: 5), handle: "@vibe-coded.com", verified: nil, width: 320
      )
      try #require(unverifiedTight.layout.handleFrame == nil)
      try #require(unverifiedTight.layout.badgeFrame == nil)
      apply(unverifiedTight, to: view, verification: nil)

      #expect((view.accessibilityElements as? [UIView]) == [view.nameLabelForTesting, view.timeLabelForTesting])
      #expect(!view.badgeViewForTesting.isAccessibilityElement)
      #expect(view.badgeViewForTesting.accessibilityLabel == nil)
      #expect(!view.handleLabelForTesting.isAccessibilityElement)
      #expect(view.handleLabelForTesting.attributedText == nil)

      apply(verifiedRoomy, to: view, verification: .regular)
      #expect(
        (view.accessibilityElements as? [UIView]) == [
          view.nameLabelForTesting, view.badgeViewForTesting, view.handleLabelForTesting, view.timeLabelForTesting
        ]
      )
      #expect(view.badgeViewForTesting.isAccessibilityElement)
      #expect(view.badgeViewForTesting.accessibilityLabel == VerificationBadgeKind.regular.accessibilityLabel)
      #expect(view.handleLabelForTesting.isAccessibilityElement)
    }

    @Test("Hiding verification badges excludes the badge from VoiceOver elements")
    func hideVerificationBadgesExcludesBadgeFromVoiceOver() throws {
      let verifiedFixture = try fixture(verified: .regular)
      let view = FeedPostHeaderLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 60))
      apply(verifiedFixture, to: view, verification: .regular, hideVerificationBadges: true)
      #expect(
        (view.accessibilityElements as? [UIView]) == [
          view.nameLabelForTesting, view.handleLabelForTesting, view.timeLabelForTesting
        ]
      )
      #expect(!view.badgeViewForTesting.isAccessibilityElement)
      #expect(view.badgeViewForTesting.accessibilityLabel == nil)
    }

    @Test("Interactive topic breadcrumb meets the 44pt minimum touch target height")
    func topicBreadcrumbMeetsMinimumTouchTarget() throws {
      let breadcrumb = PostTopicBreadcrumb(topic: "Open Source & Distributed Systems", isInteractive: true) {}
      let host = UIHostingController(rootView: breadcrumb)
      let size = host.sizeThatFits(in: CGSize(width: 240, height: 200))
      #expect(size.height >= ControlHeight.minHitTarget)
      #expect(size.width >= ControlHeight.minHitTarget)
    }
  }
#endif
