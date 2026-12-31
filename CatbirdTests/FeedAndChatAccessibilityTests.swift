//
//  FeedAndChatAccessibilityTests.swift
//  CatbirdTests
//
//  Regression tests for shared CatbirdKit accessibility modifiers, feed/thread/embed
//  VoiceOver actions, gallery blur/fullscreen semantics, 44pt ControlHeight.minHitTarget
//  floors, and chat quick reaction bar layout & labels.
//

import Foundation
import SwiftUI
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Feed and chat accessibility modifiers and audit checks")
struct FeedAndChatAccessibilityTests {

  // MARK: - CatbirdKit Modifiers & Tokens

  @Test("CatbirdMinHitTargetModifier clamps undersized bounds to ControlHeight.minHitTarget")
  func minHitTargetClampsTo44ptFloor() {
    #expect(ControlHeight.minHitTarget == 44)

    let undersized = CatbirdMinHitTargetModifier.resolvedSize(minWidth: 36, minHeight: 32)
    #expect(undersized.width == 44)
    #expect(undersized.height == 44)

    let wideAndShort = CatbirdMinHitTargetModifier.resolvedSize(minWidth: 58, minHeight: 40)
    #expect(wideAndShort.width == 58)
    #expect(wideAndShort.height == 44)

    let alreadyLarge = CatbirdMinHitTargetModifier.resolvedSize(minWidth: 48, minHeight: 54)
    #expect(alreadyLarge.width == 48)
    #expect(alreadyLarge.height == 54)
  }

  @Test("CatbirdAccessibilityCopy exposes non-empty localized labels, hints, and actions")
  func localizedAccessibilityCopyIsNonEmpty() {
    #expect(!CatbirdAccessibilityCopy.openPost.isEmpty)
    #expect(!CatbirdAccessibilityCopy.openQuotedPost.isEmpty)
    #expect(!CatbirdAccessibilityCopy.openFeedHint.isEmpty)
    #expect(!CatbirdAccessibilityCopy.openListHint.isEmpty)
    #expect(!CatbirdAccessibilityCopy.hiddenImageState.isEmpty)
    #expect(!CatbirdAccessibilityCopy.visibleImageState.isEmpty)
    #expect(!CatbirdAccessibilityCopy.revealHiddenImageHint.isEmpty)
    #expect(!CatbirdAccessibilityCopy.openImageFullscreenHint.isEmpty)
    #expect(!CatbirdAccessibilityCopy.revealImageAction.isEmpty)
    #expect(!CatbirdAccessibilityCopy.hideImageAction.isEmpty)
    #expect(!CatbirdAccessibilityCopy.openFullscreenAction.isEmpty)
    #expect(!CatbirdAccessibilityCopy.moreReactions.isEmpty)
  }

  // MARK: - Gallery Embed Accessibility Semantics

  @Test("GalleryEmbedView exposes dynamic blurred and visible VoiceOver states and hints")
  func galleryAccessibilityPresentationTracksBlurState() {
    let blurred = GalleryEmbedView.accessibilityPresentation(shouldBlur: true, isBlurred: true)
    #expect(blurred.stateValue == CatbirdAccessibilityCopy.hiddenImageState)
    #expect(blurred.hint == CatbirdAccessibilityCopy.revealHiddenImageHint)

    let revealed = GalleryEmbedView.accessibilityPresentation(shouldBlur: true, isBlurred: false)
    #expect(revealed.stateValue == CatbirdAccessibilityCopy.visibleImageState)
    #expect(revealed.hint == CatbirdAccessibilityCopy.openImageFullscreenHint)

    let normal = GalleryEmbedView.accessibilityPresentation(shouldBlur: false, isBlurred: false)
    #expect(normal.stateValue == nil)
    #expect(normal.hint == CatbirdAccessibilityCopy.openImageFullscreenHint)
  }

  // MARK: - Chat Quick Reaction Bar Geometry

  @Test("UnifiedQuickReactionBar fits seven 44pt buttons inside a 375pt iPhone viewport")
  func quickReactionBarFits375ptViewport() {
    #expect(UnifiedQuickReactionBar.defaultQuickReactions.count == 6)

    let width = UnifiedQuickReactionBar.requiredWidth(
      reactionCount: UnifiedQuickReactionBar.defaultQuickReactions.count
    )
    // 7 buttons * 44pt + 6 gaps * 4pt + 2 * 8pt horizontal padding = 348pt <= 375pt
    #expect(width == 348)
    #expect(width <= 375)
  }

  // MARK: - Source Regression Audits

  @Test("Feed and thread post rows use catbirdAccessibleContainerAction and preserve PostView .contain")
  func feedAndThreadContainersUseSharedModifier() throws {
    let feedPostRow = try readRepoFile("Catbird/Features/Feed/Views/FeedContent/FeedPostRow.swift")
    #expect(feedPostRow.contains(".catbirdAccessibleContainerAction("))
    #expect(feedPostRow.contains("isEnabled: !isReadOnlyPreview"))
    #expect(!feedPostRow.contains(".onTapGesture"))

    let enhancedFeedPost = try readRepoFile("Catbird/Features/Feed/Views/Post/EnhancedFeedPost.swift")
    let enhancedCount = enhancedFeedPost.components(separatedBy: ".catbirdAccessibleContainerAction(").count - 1
    #expect(enhancedCount == 5, "All five post rows in EnhancedFeedPost must use catbirdAccessibleContainerAction.")
    #expect(!enhancedFeedPost.contains(".onTapGesture"))

    let threadRowView = try readRepoFile("Catbird/Features/Feed/Views/Thread/ThreadRowView.swift")
    #expect(threadRowView.contains(".catbirdAccessibleContainerAction("))
    #expect(threadRowView.contains("isEnabled: !isReadOnlyPreview"))
    #expect(!threadRowView.contains(".onTapGesture"))

    let postView = try readRepoFile("Catbird/Features/Feed/Views/PostView.swift")
    #expect(postView.contains(".accessibilityElement(children: .contain)"))
  }

  @Test("RecordEmbedView exposes accessible quote actions and leaf card button traits")
  func recordEmbedViewUsesSharedAccessibilityModifiers() throws {
    let source = try readRepoFile("Catbird/Features/Feed/Views/Components/RecordEmbedView.swift")

    let containerCount = source.components(separatedBy: ".catbirdAccessibleContainerAction(").count - 1
    #expect(containerCount == 2, "Full-style and tile quotes should use catbirdAccessibleContainerAction.")

    let cardCount = source.components(separatedBy: ".catbirdAccessibleCardButton(").count - 1
    #expect(cardCount == 2, "generatorView and listView should use catbirdAccessibleCardButton.")

    #expect(!source.contains(".onTapGesture"))
  }

  @Test("GalleryEmbedView exposes button trait, dynamic hint, and explicit accessibility actions")
  func galleryEmbedViewExposesButtonAndActions() throws {
    let source = try readRepoFile("Catbird/Features/Feed/Views/Components/GalleryEmbedView.swift")
    #expect(source.contains(".accessibilityAddTraits([.isImage, .isButton])"))
    #expect(source.contains(".accessibilityHint(accessibility.hint)"))
    #expect(source.contains(".accessibilityAction {"))
    #expect(source.contains("CatbirdAccessibilityCopy.revealImageAction"))
    #expect(source.contains("CatbirdAccessibilityCopy.openFullscreenAction"))
    #expect(source.contains("PlatformHaptics.selection()"))
    #expect(!source.contains("UISelectionFeedbackGenerator()"))
    #expect(source.contains(".simultaneousGesture(interactionGesture)"))
    #expect(!source.contains(".highPriorityGesture("))
    #expect(source.contains(".accessibilityAdjustableAction {"))
  }

  @Test("GalleryScrubberDrag yields to vertical scrolling and scrubs only on horizontal drags")
  func galleryScrubberDragDirectionalLocking() {
    var drag = GalleryScrubberDrag.undecided
    drag.begin(translation: CGSize(width: 6, height: 2), originIndex: 1)
    #expect(drag == .undecided)
    #expect(!drag.isScrubbing)
    #expect(drag.targetIndex(translationWidth: 6, totalCount: 6) == nil)

    // Vertical drag locks to scrolling and ignores subsequent horizontal drift.
    drag.begin(translation: CGSize(width: 3, height: -10), originIndex: 1)
    #expect(drag == .scrolling)
    #expect(!drag.isScrubbing)
    drag.begin(translation: CGSize(width: 40, height: -10), originIndex: 1)
    #expect(drag == .scrolling)
    #expect(drag.targetIndex(translationWidth: 40, totalCount: 6) == nil)

    // Diagonal drag also yields to vertical scroll.
    drag.reset()
    drag.begin(translation: CGSize(width: 10, height: 9), originIndex: 2)
    #expect(drag == .scrolling)
    #expect(drag.targetIndex(translationWidth: 36, totalCount: 6) == nil)

    // Horizontal drag locks to scrubbing, steps by pointsPerStep, and clamps to bounds.
    drag.reset()
    drag.begin(translation: CGSize(width: 18, height: 2), originIndex: 1)
    #expect(drag == .scrubbing(originIndex: 1))
    #expect(drag.isScrubbing)
    #expect(drag.targetIndex(translationWidth: 18, totalCount: 6) == 2)
    #expect(drag.targetIndex(translationWidth: 36, totalCount: 6) == 3)
    #expect(drag.targetIndex(translationWidth: 200, totalCount: 6) == 5)
    #expect(drag.targetIndex(translationWidth: -200, totalCount: 6) == 0)

    drag.reset()
    #expect(drag == .undecided)
  }

  @Test("ActionButtonsView and UnifiedQuickReactionBar enforce ControlHeight.minHitTarget")
  func actionButtonsAndChatReactionsEnforce44ptHitTargets() throws {
    let actionButtons = try readRepoFile(
      "Catbird/Features/Feed/Views/Components/ActionButtons/ActionButtonsView.swift"
    )
    let actionTargetCount = actionButtons.components(separatedBy: ".catbirdMinHitTarget(").count - 1
    #expect(
      actionTargetCount == 3,
      "repostLabel, InteractionButtonLabel, and PostShareMenu must use catbirdMinHitTarget."
    )

    let bubble = try readRepoFile(
      "Catbird/Features/UnifiedChat/Views/Components/UnifiedMessageBubble.swift"
    )
    #expect(bubble.contains(".catbirdMinHitTarget()"))
    #expect(bubble.contains(".accessibilityLabel(CatbirdAccessibilityCopy.moreReactions)"))
    #expect(!bubble.contains(".frame(width: 36, height: 36)"))
  }

  #if os(iOS) && DEBUG
    // MARK: - Runtime Inspector Verification

    @Test("CatbirdDesignInspector flags unlabeled interactive controls and passes labeled 44pt controls")
    @MainActor
    func inspectorFlagsUnlabeledInteractiveControl() {
      let container = UIView(frame: CGRect(x: 0, y: 0, width: 375, height: 100))
      let unlabeled = CatbirdInspectorAccessibilityElement(
        identifier: "chat.quickReaction.unlabeled",
        label: nil,
        isInteractive: true,
        frame: CGRect(x: 16, y: 16, width: 44, height: 44)
      )
      let labeled = CatbirdInspectorAccessibilityElement(
        identifier: "chat.quickReaction.more",
        label: CatbirdAccessibilityCopy.moreReactions,
        isInteractive: true,
        frame: CGRect(x: 72, y: 16, width: 44, height: 44)
      )

      let report = CatbirdDesignInspector.audit(
        rootView: container,
        context: CatbirdDesignAuditContext(surface: "chat-reactions", profile: "baseline-light"),
        accessibilityElements: [unlabeled, labeled],
        auditInteractiveLabels: true
      )

      #expect(report.counts.hitTarget == 0)
      #expect(report.counts.a11yAudit == 1)
      #expect(report.violations.first?.identifier == "chat.quickReaction.unlabeled")
    }

    @Test("UnifiedQuickReactionBar passes 44pt hit-target, label, and 375pt width audit at runtime")
    @MainActor
    func unifiedQuickReactionBarPassesRuntimeAudit() {
      let restore = AppAccessibility.enable()
      defer { restore() }

      let host = UIHostingController(
        rootView: UnifiedQuickReactionBar(
          quickReactions: UnifiedQuickReactionBar.defaultQuickReactions,
          onReactionSelected: { _ in },
          onMoreTapped: {}
        )
      )
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 120))
      window.rootViewController = host
      window.makeKeyAndVisible()
      host.view.frame = window.bounds
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()

      let fittingSize = host.sizeThatFits(in: CGSize(width: 375, height: 120))
      #expect(fittingSize.width <= 375, "Quick reaction bar must fit within 375pt without horizontal overflow.")

      let axElements = AppAccessibility.elements(in: host.view).map { element in
        CatbirdInspectorAccessibilityElement(
          identifier: element.identifier,
          label: element.label,
          isInteractive: element.traits.contains(.button),
          frame: element.frame
        )
      }

      let report = CatbirdDesignInspector.audit(
        rootView: host.view,
        context: CatbirdDesignAuditContext(surface: "chat-quick-reactions", profile: "baseline-light"),
        accessibilityElements: axElements,
        auditInteractiveLabels: true
      )

      #expect(report.counts.hitTarget == 0, "All quick reaction buttons must be at least 44x44pt.")
      #expect(report.counts.a11yAudit == 0, "All quick reaction buttons including plus must have labels.")

      if let moreElement = axElements.first(where: { $0.identifier == "chat.quickReaction.more" }) {
        #expect(moreElement.label == CatbirdAccessibilityCopy.moreReactions)
        #expect(moreElement.frame.width >= ControlHeight.minHitTarget)
        #expect(moreElement.frame.height >= ControlHeight.minHitTarget)
      }
    }
  #endif

  // MARK: - Helpers

  private func readRepoFile(_ relativePath: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent(relativePath)
    return try String(contentsOf: url, encoding: .utf8)
  }
}
