//
//  ComposerAttachmentScrollPolicyTests.swift
//  CatbirdTests
//

import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Catbird

#if os(iOS)
import UIKit
#endif

@Suite("Composer attachment scroll and sizing policy")
struct ComposerAttachmentScrollPolicyTests {
  private func snapshot(
    claim: UUID? = UUID(uuidString: "11111111-1111-1111-1111-111111111111"),
    isThreadMode: Bool = false,
    entryID: UUID? = nil,
    imageCount: Int = 0,
    latestImageID: UUID? = nil,
    videoItemID: UUID? = nil,
    selectedGifID: String? = nil,
    pendingAudioURL: URL? = nil
  ) -> ComposerAttachmentScrollPolicy.Snapshot {
    ComposerAttachmentScrollPolicy.Snapshot(
      claimToken: claim,
      isThreadMode: isThreadMode,
      activeThreadEntryID: entryID,
      imageCount: imageCount,
      latestImageID: latestImageID,
      videoItemID: videoItemID,
      selectedGifID: selectedGifID,
      pendingAudioURL: pendingAudioURL
    )
  }

  @Test("Adding images emits a scroll request for the single-post media anchor and latest image")
  func addingImagesTriggersScroll() throws {
    let firstID = UUID()
    let secondID = UUID()
    let empty = snapshot()
    let oneImage = snapshot(imageCount: 1, latestImageID: firstID)
    let twoImages = snapshot(imageCount: 2, latestImageID: secondID)

    let firstRequest = try #require(
      ComposerAttachmentScrollPolicy.scrollRequest(from: empty, to: oneImage, nextRevision: 1)
    )
    #expect(firstRequest.revision == 1)
    #expect(firstRequest.verticalAnchor == ComposerAttachmentScrollPolicy.Anchor.singlePost)
    #expect(firstRequest.horizontalImageID == firstID)

    let secondRequest = try #require(
      ComposerAttachmentScrollPolicy.scrollRequest(from: oneImage, to: twoImages, nextRevision: 2)
    )
    #expect(secondRequest.revision == 2)
    #expect(secondRequest.verticalAnchor == ComposerAttachmentScrollPolicy.Anchor.singlePost)
    #expect(secondRequest.horizontalImageID == secondID)
  }

  @Test("Adding video, GIF, or audio triggers vertical attachment scroll")
  func addingNonImageMediaTriggersScroll() throws {
    let empty = snapshot()

    let withVideo = snapshot(videoItemID: UUID())
    let videoRequest = try #require(
      ComposerAttachmentScrollPolicy.scrollRequest(from: empty, to: withVideo, nextRevision: 1)
    )
    #expect(videoRequest.verticalAnchor == ComposerAttachmentScrollPolicy.Anchor.singlePost)
    #expect(videoRequest.horizontalImageID == nil)

    let withGif = snapshot(selectedGifID: "gif-42")
    let gifRequest = try #require(
      ComposerAttachmentScrollPolicy.scrollRequest(from: empty, to: withGif, nextRevision: 2)
    )
    #expect(gifRequest.verticalAnchor == ComposerAttachmentScrollPolicy.Anchor.singlePost)
    #expect(gifRequest.horizontalImageID == nil)

    let withAudio = snapshot(pendingAudioURL: URL(fileURLWithPath: "/tmp/note.m4a"))
    let audioRequest = try #require(
      ComposerAttachmentScrollPolicy.scrollRequest(from: empty, to: withAudio, nextRevision: 3)
    )
    #expect(audioRequest.verticalAnchor == ComposerAttachmentScrollPolicy.Anchor.singlePost)
    #expect(audioRequest.horizontalImageID == nil)
  }

  @Test("Adding media in thread mode targets the active thread entry anchor")
  func threadModeTargetsActiveEntryAnchor() throws {
    let entryID = UUID()
    let imageID = UUID()
    let before = snapshot(isThreadMode: true, entryID: entryID)
    let after = snapshot(isThreadMode: true, entryID: entryID, imageCount: 1, latestImageID: imageID)

    let request = try #require(
      ComposerAttachmentScrollPolicy.scrollRequest(from: before, to: after, nextRevision: 4)
    )
    #expect(request.verticalAnchor == ComposerAttachmentScrollPolicy.Anchor.threadEntry(entryID))
    #expect(request.horizontalImageID == imageID)
  }

  @Test("Removing, reordering, initial load, and switching drafts or thread entries do not scroll")
  func nonAdditionTransitionsDoNotScroll() {
    let imageA = UUID()
    let imageB = UUID()
    let oneImage = snapshot(imageCount: 1, latestImageID: imageA)
    let twoImages = snapshot(imageCount: 2, latestImageID: imageB)
    let reorderedTwo = snapshot(imageCount: 2, latestImageID: imageA)

    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: nil, to: oneImage, nextRevision: 1) == nil)
    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: twoImages, to: oneImage, nextRevision: 2) == nil)
    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: oneImage, to: snapshot(), nextRevision: 3) == nil)
    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: twoImages, to: reorderedTwo, nextRevision: 4) == nil)
    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: oneImage, to: oneImage, nextRevision: 5) == nil)

    let otherDraft = snapshot(claim: UUID(), imageCount: 2, latestImageID: imageB)
    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: snapshot(), to: otherDraft, nextRevision: 6) == nil)

    let entryA = UUID()
    let entryB = UUID()
    let threadA = snapshot(isThreadMode: true, entryID: entryA, imageCount: 0)
    let threadB = snapshot(isThreadMode: true, entryID: entryB, imageCount: 2, latestImageID: imageB)
    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: threadA, to: threadB, nextRevision: 7) == nil)
    #expect(ComposerAttachmentScrollPolicy.scrollRequest(from: snapshot(), to: threadB, nextRevision: 8) == nil)
  }

  @Test("Reveal anchor scrolls only when the preview falls outside the unobscured viewport")
  func revealAnchorSelection() {
    #expect(
      ComposerAttachmentScrollPolicy.revealAnchor(
        targetMinY: 150,
        targetMaxY: 262,
        visibleMinY: 70,
        visibleMaxY: 380
      ) == nil
    )

    #expect(
      ComposerAttachmentScrollPolicy.revealAnchor(
        targetMinY: 390,
        targetMaxY: 502,
        visibleMinY: 70,
        visibleMaxY: 380
      ) == .bottom
    )

    #expect(
      ComposerAttachmentScrollPolicy.revealAnchor(
        targetMinY: 20,
        targetMaxY: 132,
        visibleMinY: 70,
        visibleMaxY: 380
      ) == .top
    )

    #expect(
      ComposerAttachmentScrollPolicy.revealAnchor(
        targetMinY: 0,
        targetMaxY: 0,
        visibleMinY: 70,
        visibleMaxY: 380
      ) == .bottom
    )
  }

  @Test("A late keyboard or media layout can request a reveal without a second attachment")
  func lateLayout() throws {
    typealias Policy = ComposerAttachmentScrollPolicy
    let request = try #require(
      Policy.scrollRequest(from: snapshot(), to: snapshot(imageCount: 1, latestImageID: UUID()), nextRevision: 1)
    )
    let row = CGRect(x: 0, y: 456, width: 370, height: 112)
    func measure(_ frame: CGRect, bottom: CGFloat) -> Policy.MeasuredReveal? {
      Policy.MeasuredReveal(request: request, preview: frame, containerHeight: bottom)
    }

    #expect(measure(.zero, bottom: 368) == nil)
    #expect(measure(row, bottom: 0) == nil)
    #expect(measure(row, bottom: .nan) == nil)
    #expect(measure(row, bottom: 812) == nil)
    let behindKeyboard = try #require(measure(row, bottom: 368))
    #expect(behindKeyboard.anchor == .bottom)
    #expect(measure(row.offsetBy(dx: 0, dy: -20), bottom: 368) == behindKeyboard)
    #expect(measure(row, bottom: 310) != behindKeyboard)
    #expect(measure(row.insetBy(dx: 0, dy: -10), bottom: 368) != behindKeyboard)
    #expect(measure(row.offsetBy(dx: 0, dy: -200), bottom: 368) == nil)
    #expect(Policy.MeasuredReveal(request: nil, preview: row, containerHeight: 368) == nil)
  }

  @Test("The preview uses the remaining container height when the keyboard is already open")
  func settledKeyboard() {
    typealias Policy = ComposerAttachmentScrollPolicy
    let request = Policy.ScrollRequest(revision: 1, verticalAnchor: "preview", horizontalImageID: nil)
    // A sheet 812 pt high has 70 pt of navigation and 444 pt of keyboard and accessory.
    // The measured preview coordinates are relative to the remaining 298 pt.
    func anchor(_ top: CGFloat) -> Policy.RevealAnchor? {
      Policy.MeasuredReveal(
        request: request, preview: CGRect(x: 0, y: top, width: 370, height: 140), containerHeight: 298
      )?.anchor
    }
    #expect(anchor(354) == .bottom)
    #expect(anchor(158) == nil)
    #expect(anchor(0) == nil)
    #expect(anchor(-20) == .top)
  }

  @Test("An oversized preview stops moving once it covers the visible area")
  func oversizedPreview() {
    let request = ComposerAttachmentScrollPolicy.ScrollRequest(
      revision: 2, verticalAnchor: "preview", horizontalImageID: nil
    )
    func anchor(_ originY: CGFloat) -> ComposerAttachmentScrollPolicy.RevealAnchor? {
      ComposerAttachmentScrollPolicy.MeasuredReveal(
        request: request, preview: CGRect(x: 0, y: originY, width: 220, height: 240),
        containerHeight: 130
      )?.anchor
    }
    #expect(anchor(190) == .bottom)
    #expect(anchor(-40) == nil)
    #expect(anchor(0) == nil)
    #expect(anchor(-150) == .top)
  }

  @Test("Editor minimum height compacts once media is attached")
  func editorMinHeightCompaction() {
    #expect(ComposerAttachmentScrollPolicy.editorMinHeight(hasAttachments: false, isCompactReply: false) == 120)
    #expect(ComposerAttachmentScrollPolicy.editorMinHeight(hasAttachments: true, isCompactReply: false) == 60)
    #expect(ComposerAttachmentScrollPolicy.editorMinHeight(hasAttachments: false, isCompactReply: true) == 80)
    #expect(
      ComposerAttachmentScrollPolicy.editorMinHeight(hasAttachments: true, isCompactReply: true)
        == ControlHeight.minHitTarget
    )
  }

  #if os(iOS)
  @Test("EnhancedRichTextEditor never latches excess bounds height for short reply text")
  @MainActor
  func editorHeightDoesNotLatchOversizedBounds() async throws {
    let shortText = NSAttributedString(string: "Testing image paste")
    var reportedHeights: [CGFloat] = []
    var capturedTextView: UITextView?
    var editor = EnhancedRichTextEditor(
      attributedText: .constant(shortText),
      linkFacets: .constant([]),
      pendingSelectionRange: .constant(nil),
      placeholder: "Write your reply…",
      onMediaPasted: { _ in },
      onTextChanged: { _, _ in },
      onLinkCreationRequested: { _, _ in },
      minHeight: 60
    )
    editor.onTextViewCreated = { capturedTextView = $0 }
    editor.onHeightChange = { reportedHeights.append($0) }

    let host = UIHostingController(rootView: VStack { editor; Spacer() })
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let window = UIWindow(windowScene: scene)
    window.rootViewController = host
    window.frame = CGRect(x: 0, y: 0, width: 320, height: 800)
    window.isHidden = false
    defer { window.isHidden = true }

    for _ in 0..<10 {
      window.setNeedsLayout()
      window.layoutIfNeeded()
      await Task.yield()
    }

    let textView = try #require(capturedTextView)
    #expect(textView.bounds.height <= 80, "Short 1-line reply editor expanded to \(textView.bounds.height)pt")
    #expect(textView.bounds.height >= 59, "Editor fell below its 60pt tap-target floor")
    let lastMeasured = try #require(reportedHeights.last)
    #expect(lastMeasured > 0 && lastMeasured < 80)
  }
  #endif
}
