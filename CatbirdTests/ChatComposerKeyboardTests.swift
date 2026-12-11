#if os(iOS)
import Testing
import UIKit
@testable import Catbird

/// The chat composer must sit on top of a docked keyboard even when the
/// keyboard layout guide is left behind, and its glass must match the thread's
/// reply prompt: 24pt in from each side, never wider than 400pt.
@Suite("Chat composer and the keyboard")
@MainActor
struct ChatComposerKeyboardTests {
  private let tabBarClearance: CGFloat = 83
  private let keyboardHeight: CGFloat = 336

  private struct Mounted {
    let window: UIWindow
    let container: UIView
    let host: ChatComposerHost
    let center: NotificationCenter
    let screen: UIScreen
  }

  /// A composer in a full-screen window, resting above a tab bar, with a
  /// private notification center standing in for the keyboard's notifications.
  /// No real keyboard is shown, so the keyboard layout guide stays at the
  /// bottom of the container, which is the failure the host must survive.
  private func mountComposer() throws -> Mounted {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = scene.screen.bounds
    let root = UIViewController()
    window.rootViewController = root
    window.isHidden = false
    let center = NotificationCenter()
    let host = ChatComposerHost(containerView: root.view, draftStore: ChatComposerDraftStore(), notificationCenter: center)
    host.updateRestingBottomInset(tabBarClearance)
    host.update(config: InlineComposerConfig(onSend: { _ in }, onAttachTapped: {}), fontManager: FontManager())
    window.layoutIfNeeded()
    return Mounted(window: window, container: root.view, host: host, center: center, screen: scene.screen)
  }

  /// A keyboard frame in screen coordinates, as UIKit's notifications carry it.
  private func dockedKeyboard(height: CGFloat, on screen: UIScreen) -> CGRect {
    let bounds = screen.bounds
    return CGRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
  }

  private func post(_ name: Notification.Name, frame: CGRect, in mounted: Mounted) {
    mounted.center.post(name: name, object: nil, userInfo: [
      UIResponder.keyboardFrameEndUserInfoKey: frame,
      UIResponder.keyboardAnimationDurationUserInfoKey: 0.25
    ])
    mounted.container.layoutIfNeeded()
  }

  private func keyboardTop(_ frame: CGRect, in mounted: Mounted) -> CGFloat {
    mounted.container.convert(frame, from: mounted.screen.coordinateSpace).minY
  }

  private func withoutAnimations(_ body: () throws -> Void) rethrows {
    let wereEnabled = UIView.areAnimationsEnabled
    UIView.setAnimationsEnabled(false)
    defer { UIView.setAnimationsEnabled(wereEnabled) }
    try body()
  }

  @Test("The composer rests above the tab bar with no keyboard")
  func restsAboveTabBar() throws {
    let mounted = try mountComposer()
    defer { mounted.window.isHidden = true }
    let composer = try #require(mounted.host.composer)
    #expect(abs(composer.frame.maxY - (mounted.container.bounds.maxY - tabBarClearance)) < 0.5)
  }

  @Test("A docked keyboard the layout guide missed still lifts the composer onto it")
  func liftsOntoKeyboardWhenGuideStays() throws {
    let mounted = try mountComposer()
    defer { mounted.window.isHidden = true }
    try withoutAnimations {
      let composer = try #require(mounted.host.composer)
      let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
      post(UIResponder.keyboardWillChangeFrameNotification, frame: keyboard, in: mounted)
      post(UIResponder.keyboardDidChangeFrameNotification, frame: keyboard, in: mounted)
      #expect(abs(composer.frame.maxY - keyboardTop(keyboard, in: mounted)) < 0.5)
    }
  }

  @Test("Once lifted, the composer follows the keyboard as it grows")
  func followsKeyboardHeightChanges() throws {
    let mounted = try mountComposer()
    defer { mounted.window.isHidden = true }
    try withoutAnimations {
      let composer = try #require(mounted.host.composer)
      let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
      post(UIResponder.keyboardDidChangeFrameNotification, frame: keyboard, in: mounted)
      let taller = dockedKeyboard(height: keyboardHeight + 44, on: mounted.screen)
      post(UIResponder.keyboardWillChangeFrameNotification, frame: taller, in: mounted)
      #expect(abs(composer.frame.maxY - keyboardTop(taller, in: mounted)) < 0.5)
    }
  }

  @Test("Hiding the keyboard returns the composer to its resting place")
  func returnsToRestWhenKeyboardHides() throws {
    let mounted = try mountComposer()
    defer { mounted.window.isHidden = true }
    try withoutAnimations {
      let composer = try #require(mounted.host.composer)
      let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
      post(UIResponder.keyboardDidChangeFrameNotification, frame: keyboard, in: mounted)
      let offscreen = keyboard.offsetBy(dx: 0, dy: keyboardHeight)
      post(UIResponder.keyboardWillHideNotification, frame: offscreen, in: mounted)
      #expect(abs(composer.frame.maxY - (mounted.container.bounds.maxY - tabBarClearance)) < 0.5)
    }
  }

  @Test("A floating keyboard leaves the composer where it is")
  func ignoresUndockedKeyboard() throws {
    let mounted = try mountComposer()
    defer { mounted.window.isHidden = true }
    try withoutAnimations {
      let composer = try #require(mounted.host.composer)
      let resting = composer.frame.maxY
      let bounds = mounted.screen.bounds
      let floating = CGRect(x: bounds.minX + 40, y: bounds.midY, width: 320, height: 260)
      post(UIResponder.keyboardDidChangeFrameNotification, frame: floating, in: mounted)
      #expect(abs(composer.frame.maxY - resting) < 0.5)
    }
  }

  // MARK: - Geometry

  @Test("Overlap counts only a keyboard docked at the bottom of the screen")
  func overlapRules() {
    let container = CGRect(x: 0, y: 0, width: 402, height: 874)
    let docked = CGRect(x: 0, y: 538, width: 402, height: 336)
    #expect(ChatComposerKeyboardGeometry.overlap(keyboardFrame: docked, containerBounds: container, screenMaxY: 874) == 336)
    let floating = CGRect(x: 40, y: 300, width: 320, height: 260)
    #expect(ChatComposerKeyboardGeometry.overlap(keyboardFrame: floating, containerBounds: container, screenMaxY: 874) == 0)
    let hidden = CGRect(x: 0, y: 874, width: 402, height: 336)
    #expect(ChatComposerKeyboardGeometry.overlap(keyboardFrame: hidden, containerBounds: container, screenMaxY: 874) == 0)
    let beside = CGRect(x: 500, y: 538, width: 402, height: 336)
    #expect(ChatComposerKeyboardGeometry.overlap(keyboardFrame: beside, containerBounds: container, screenMaxY: 874) == 0)
  }

  @Test("No clearance is added when the bar already clears the keyboard")
  func clearanceOnlyWhenCovered() {
    #expect(ChatComposerKeyboardGeometry.fallbackClearance(barMaxY: 538, containerMaxY: 874, keyboardOverlap: 336) == 0)
    #expect(ChatComposerKeyboardGeometry.fallbackClearance(barMaxY: 791, containerMaxY: 874, keyboardOverlap: 336) == 336)
    #expect(ChatComposerKeyboardGeometry.fallbackClearance(barMaxY: 791, containerMaxY: 874, keyboardOverlap: 0) == 0)
  }

  @Test("The fallback lets go only once the layout guide reaches the keyboard")
  func guideCatchUp() {
    #expect(ChatComposerKeyboardGeometry.guideTracksKeyboard(guideTop: 538, containerMaxY: 874, keyboardOverlap: 336))
    #expect(!ChatComposerKeyboardGeometry.guideTracksKeyboard(guideTop: 874, containerMaxY: 874, keyboardOverlap: 336))
  }

  // MARK: - Width

  @Test("The composer's glass matches the thread reply prompt's width", arguments: [
    (CGFloat(402), CGFloat(354)), (CGFloat(1000), FloatingBarMetrics.maximumWidth)
  ])
  func glassWidthMatchesReplyPrompt(containerWidth: CGFloat, expectedWidth: CGFloat) throws {
    let container = UIView(frame: CGRect(x: 0, y: 0, width: containerWidth, height: 874))
    let host = ChatComposerHost(containerView: container, draftStore: ChatComposerDraftStore(), notificationCenter: NotificationCenter())
    host.update(config: InlineComposerConfig(onSend: { _ in }, onAttachTapped: {}), fontManager: FontManager())
    container.layoutIfNeeded()
    let glass = try #require(host.composer).glassView
    let frame = glass.convert(glass.bounds, to: container)
    #expect(abs(frame.width - expectedWidth) < 0.5)
    #expect(abs(frame.midX - container.bounds.midX) < 0.5)
  }

  private func glassFrame(in mounted: Mounted) throws -> CGRect {
    let glass = try #require(mounted.host.composer).glassView
    return glass.convert(glass.bounds, to: mounted.container)
  }

  @Test("The glass widens to the old full width while the keyboard is up and narrows when it hides")
  func glassMorphsWithKeyboard() throws {
    let mounted = try mountComposer()
    defer { mounted.window.isHidden = true }
    try withoutAnimations {
      let containerWidth = mounted.container.bounds.width
      let resting = try glassFrame(in: mounted)
      #expect(abs(resting.width - min(containerWidth - FloatingBarMetrics.sideMargin * 2, FloatingBarMetrics.maximumWidth)) < 0.5)

      let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
      post(UIResponder.keyboardWillChangeFrameNotification, frame: keyboard, in: mounted)
      let typing = try glassFrame(in: mounted)
      #expect(try #require(mounted.host.composer).isExpanded)
      #expect(abs(typing.minX - Space.md) < 0.5)
      #expect(abs(typing.width - (containerWidth - Space.md * 2)) < 0.5)

      post(UIResponder.keyboardWillHideNotification, frame: keyboard.offsetBy(dx: 0, dy: keyboardHeight), in: mounted)
      let after = try glassFrame(in: mounted)
      #expect(abs(after.width - resting.width) < 0.5)
      #expect(abs(after.midX - mounted.container.bounds.midX) < 0.5)
    }
  }

  @Test("A floating keyboard keeps the resting width")
  func floatingKeyboardKeepsRestingWidth() throws {
    let mounted = try mountComposer()
    defer { mounted.window.isHidden = true }
    try withoutAnimations {
      let resting = try glassFrame(in: mounted)
      let bounds = mounted.screen.bounds
      let floating = CGRect(x: bounds.minX + 40, y: bounds.midY, width: 320, height: 260)
      post(UIResponder.keyboardWillChangeFrameNotification, frame: floating, in: mounted)
      #expect(abs(try glassFrame(in: mounted).width - resting.width) < 0.5)
    }
  }
}
#endif
