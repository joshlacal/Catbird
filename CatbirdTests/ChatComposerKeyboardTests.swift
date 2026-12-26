#if os(iOS)
  import Testing
  import UIKit
  @testable import Catbird

  /// The chat composer follows `keyboardLayoutGuide.topAnchor`
  /// (`usesBottomSafeArea = true`), never sits under a docked keyboard even when
  /// that guide is left behind, and its glass matches the thread's
  /// reply prompt: 24pt in from each side, never wider than 400pt.
  @Suite("Chat composer and the keyboard")
  @MainActor
  struct ChatComposerKeyboardTests {
    private let keyboardHeight: CGFloat = 336

    @Test("At rest the composer sits on keyboardLayoutGuide.topAnchor with usesBottomSafeArea = true")
    func pinsDirectlyToKeyboardLayoutGuideWithBottomSafeArea() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      let composer = try #require(mounted.host.composer)
      let bottomConstraint = try #require(mounted.host.guideConstraint)

      #expect(bottomConstraint.firstAnchor === composer.bottomAnchor)
      #expect(bottomConstraint.secondAnchor === mounted.container.keyboardLayoutGuide.topAnchor)
      #expect(bottomConstraint.relation == .equal)
      #expect(bottomConstraint.constant == 0)
      #expect(abs(composer.frame.maxY - mounted.container.keyboardLayoutGuide.layoutFrame.minY) < 0.5)

      // Safe area changes propagate natively through keyboardLayoutGuide (usesBottomSafeArea = true).
      let baselineGuideMinY = mounted.container.keyboardLayoutGuide.layoutFrame.minY
      mounted.root.additionalSafeAreaInsets.bottom = 40
      mounted.window.layoutIfNeeded()
      #expect(mounted.container.keyboardLayoutGuide.layoutFrame.minY <= baselineGuideMinY - 1)
      #expect(abs(composer.frame.maxY - mounted.container.keyboardLayoutGuide.layoutFrame.minY) < 0.5)
      #expect(composer.frame.maxY <= mounted.container.bounds.maxY - 40 + 0.5)
    }

    @Test("An unavailable state bar also sits on keyboardLayoutGuide.topAnchor")
    func stateBarPinsDirectlyToKeyboardLayoutGuide() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      mounted.host.update(
        config: InlineComposerConfig(
          unavailableReason: "Cannot reply to this conversation",
          onSend: { _ in },
          onAttachTapped: {}
        ),
        fontManager: FontManager()
      )
      mounted.window.layoutIfNeeded()

      let stateBar = try #require(mounted.host.stateBar)
      let bottomConstraint = try #require(mounted.host.guideConstraint)
      #expect(bottomConstraint.firstAnchor === stateBar.bottomAnchor)
      #expect(bottomConstraint.secondAnchor === mounted.container.keyboardLayoutGuide.topAnchor)
      #expect(bottomConstraint.relation == .equal)
      #expect(abs(stateBar.frame.maxY - mounted.container.keyboardLayoutGuide.layoutFrame.minY) < 0.5)

      let baselineGuideMinY = mounted.container.keyboardLayoutGuide.layoutFrame.minY
      mounted.root.additionalSafeAreaInsets.bottom = 40
      mounted.window.layoutIfNeeded()
      #expect(mounted.container.keyboardLayoutGuide.layoutFrame.minY <= baselineGuideMinY - 1)
      #expect(abs(stateBar.frame.maxY - mounted.container.keyboardLayoutGuide.layoutFrame.minY) < 0.5)
    }

    // MARK: - Geometry

    @Test("Overlap counts only a keyboard docked at the bottom of the screen")
    func overlapRules() {
      let container = CGRect(x: 0, y: 0, width: 402, height: 874)
      let docked = CGRect(x: 0, y: 538, width: 402, height: 336)
      #expect(
        ChatComposerKeyboardGeometry.overlap(keyboardFrame: docked, containerBounds: container, screenMaxY: 874) == 336)
      let floating = CGRect(x: 40, y: 300, width: 320, height: 260)
      #expect(
        ChatComposerKeyboardGeometry.overlap(keyboardFrame: floating, containerBounds: container, screenMaxY: 874) == 0)
      let hidden = CGRect(x: 0, y: 874, width: 402, height: 336)
      #expect(
        ChatComposerKeyboardGeometry.overlap(keyboardFrame: hidden, containerBounds: container, screenMaxY: 874) == 0)
      let beside = CGRect(x: 500, y: 538, width: 402, height: 336)
      #expect(
        ChatComposerKeyboardGeometry.overlap(keyboardFrame: beside, containerBounds: container, screenMaxY: 874) == 0)
    }

    @Test("The layout guide counts as tracking only at the keyboard's top")
    func guideCatchUp() {
      #expect(ChatComposerKeyboardGeometry.guideTracksKeyboard(guideTop: 538, containerMaxY: 874, keyboardOverlap: 336))
      #expect(
        !ChatComposerKeyboardGeometry.guideTracksKeyboard(guideTop: 874, containerMaxY: 874, keyboardOverlap: 336))
    }

    // MARK: - Keyboard floor

    /// A unit-test window has no real keyboard, so its keyboard layout guide never
    /// moves: exactly the device failure where the guide is left behind and the
    /// keyboard covers the composer (Dec 18 2026 recording).
    @Test("The composer rides above a docked keyboard even when the layout guide stays put")
    func composerClearsKeyboardWhenGuideIsLeftBehind() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      try withoutAnimations {
        let composer = try #require(mounted.host.composer)
        let resting = composer.frame.maxY
        let guideTop = mounted.container.keyboardLayoutGuide.layoutFrame.minY
        let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
        let top = keyboardTop(keyboard, in: mounted)

        post(UIResponder.keyboardWillChangeFrameNotification, frame: keyboard, in: mounted)
        #expect(abs(mounted.container.keyboardLayoutGuide.layoutFrame.minY - guideTop) < 0.5)
        #expect(abs(composer.frame.maxY - top) < 0.5)

        // The keyboard settles; the guide has not caught up, so the floor holds.
        post(UIResponder.keyboardDidChangeFrameNotification, frame: keyboard, in: mounted)
        #expect(abs(composer.frame.maxY - top) < 0.5)

        // A taller keyboard (emoji, predictive bar) lifts the bar with it.
        let taller = dockedKeyboard(height: keyboardHeight + 44, on: mounted.screen)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: taller, in: mounted)
        #expect(abs(composer.frame.maxY - keyboardTop(taller, in: mounted)) < 0.5)

        let hidden = taller.offsetBy(dx: 0, dy: taller.height)
        post(UIResponder.keyboardWillHideNotification, frame: hidden, in: mounted)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: hidden, in: mounted)
        #expect(abs(composer.frame.maxY - resting) < 0.5)
      }
    }

    /// Raising the safe area raises a resting keyboard layout guide, which stands
    /// in for a guide that reaches the keyboard and later falls back.
    private func setGuide(at height: CGFloat, in mounted: Mounted) {
      mounted.root.additionalSafeAreaInsets.bottom = 0
      mounted.window.layoutIfNeeded()
      guard height > 0 else { return }
      mounted.root.additionalSafeAreaInsets.bottom = height - mounted.container.safeAreaInsets.bottom
      mounted.window.layoutIfNeeded()
    }

    @Test("The composer stays above the keyboard when the layout guide catches up and then falls back")
    func composerClearsKeyboardWhenGuideFallsBack() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      try withoutAnimations {
        let composer = try #require(mounted.host.composer)
        let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
        let top = keyboardTop(keyboard, in: mounted)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: keyboard, in: mounted)

        setGuide(at: keyboardHeight, in: mounted)
        #expect(abs(mounted.container.keyboardLayoutGuide.layoutFrame.minY - top) <= 1)
        post(UIResponder.keyboardDidChangeFrameNotification, frame: keyboard, in: mounted)

        setGuide(at: 0, in: mounted)
        #expect(abs(composer.frame.maxY - top) < 0.5)
      }
    }

    /// The Dec 25 2026 recording: the guide drops to the safe area as a transcript
    /// drag starts, with the keyboard still up. The guide never moves in these tests.
    @Test("A transcript drag that stays above the keyboard leaves the composer on it")
    func dragAboveKeyboardLeavesComposerInPlace() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      try withoutAnimations {
        let composer = try #require(mounted.host.composer)
        let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
        let top = keyboardTop(keyboard, in: mounted)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: keyboard, in: mounted)

        setGuide(at: keyboardHeight, in: mounted)
        drag(toY: top - 200, in: mounted)
        setGuide(at: 0, in: mounted)
        drag(toY: top - 20, in: mounted)
        #expect(abs(composer.frame.maxY - top) < 0.5)
        mounted.host.transcriptDragDidEnd()
        mounted.container.layoutIfNeeded()
        #expect(abs(composer.frame.maxY - top) < 0.5)
      }
    }

    @Test("A drag into the keyboard carries the composer down and back up with the finger")
    func dragIntoKeyboardFollowsFinger() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      try withoutAnimations {
        let composer = try #require(mounted.host.composer)
        let resting = composer.frame.maxY
        let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
        let top = keyboardTop(keyboard, in: mounted)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: keyboard, in: mounted)

        drag(toY: top + 100, in: mounted)
        #expect(abs(composer.frame.maxY - (top + 100)) < 0.5)
        drag(toY: top + 40, in: mounted)
        #expect(abs(composer.frame.maxY - (top + 40)) < 0.5)
        drag(toY: mounted.container.bounds.maxY - 1, in: mounted)
        #expect(abs(composer.frame.maxY - resting) < 0.5)

        // Released partway without a word from UIKit, the keyboard is still up.
        drag(toY: top + 100, in: mounted)
        mounted.host.transcriptDragDidEnd()
        mounted.container.layoutIfNeeded()
        #expect(abs(composer.frame.maxY - top) < 0.5)

        // Released on the way out, the keyboard hides before the finger is reported up.
        drag(toY: top + 200, in: mounted)
        post(
          UIResponder.keyboardWillHideNotification, frame: keyboard.offsetBy(dx: 0, dy: keyboardHeight), in: mounted)
        mounted.host.transcriptDragDidEnd()
        mounted.container.layoutIfNeeded()
        #expect(abs(composer.frame.maxY - resting) < 0.5)

        // With no keyboard, a drag moves nothing.
        drag(toY: top, in: mounted)
        #expect(abs(composer.frame.maxY - resting) < 0.5)
      }
    }

    private func drag(toY fingerY: CGFloat, in mounted: Mounted) {
      mounted.host.transcriptDragged(toY: fingerY)
      mounted.container.layoutIfNeeded()
    }

    @Test("An unavailable state bar also rides above the keyboard when the guide stays put")
    func stateBarClearsKeyboardWhenGuideIsLeftBehind() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      mounted.host.update(
        config: InlineComposerConfig(unavailableReason: "Cannot reply", onSend: { _ in }, onAttachTapped: {}),
        fontManager: FontManager()
      )
      mounted.window.layoutIfNeeded()
      try withoutAnimations {
        let bar = try #require(mounted.host.stateBar)
        let keyboard = dockedKeyboard(height: keyboardHeight, on: mounted.screen)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: keyboard, in: mounted)
        #expect(abs(bar.frame.maxY - keyboardTop(keyboard, in: mounted)) < 0.5)
      }
    }

    @Test("A floating keyboard leaves the composer at rest")
    func floatingKeyboardLeavesComposerAtRest() throws {
      let mounted = try mountComposer()
      defer { mounted.window.isHidden = true }
      try withoutAnimations {
        let composer = try #require(mounted.host.composer)
        let resting = composer.frame.maxY
        let bounds = mounted.screen.bounds
        let floating = CGRect(x: bounds.minX + 40, y: bounds.midY, width: 320, height: 260)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: floating, in: mounted)
        #expect(abs(composer.frame.maxY - resting) < 0.5)
      }
    }

    // MARK: - Width

    @Test(
      "The composer's glass matches the thread reply prompt's width",
      arguments: [
        (CGFloat(402), CGFloat(354)), (CGFloat(1000), FloatingBarMetrics.maximumWidth)
      ])
    func glassWidthMatchesReplyPrompt(containerWidth: CGFloat, expectedWidth: CGFloat) throws {
      let container = UIView(frame: CGRect(x: 0, y: 0, width: containerWidth, height: 874))
      let host = ChatComposerHost(
        containerView: container, draftStore: ChatComposerDraftStore(), notificationCenter: NotificationCenter())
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
        #expect(
          abs(resting.width - min(containerWidth - FloatingBarMetrics.sideMargin * 2, FloatingBarMetrics.maximumWidth))
            < 0.5)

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

  extension ChatComposerKeyboardTests {
    private struct Mounted {
      let window: UIWindow
      let root: UIViewController
      let container: UIView
      let host: ChatComposerHost
      let center: NotificationCenter
      let screen: UIScreen
    }

    /// A composer in a full-screen window with a private notification center
    /// driving width morphing on keyboard frame changes.
    private func mountComposer() throws -> Mounted {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      window.frame = scene.screen.bounds
      let root = UIViewController()
      window.rootViewController = root
      window.makeKeyAndVisible()
      let center = NotificationCenter()
      let host = ChatComposerHost(
        containerView: root.view, draftStore: ChatComposerDraftStore(), notificationCenter: center)
      host.update(config: InlineComposerConfig(onSend: { _ in }, onAttachTapped: {}), fontManager: FontManager())
      window.layoutIfNeeded()
      return Mounted(window: window, root: root, container: root.view, host: host, center: center, screen: scene.screen)
    }

    /// A keyboard frame in screen coordinates, as UIKit's notifications carry it.
    private func dockedKeyboard(height: CGFloat, on screen: UIScreen) -> CGRect {
      let bounds = screen.bounds
      return CGRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
    }

    private func post(_ name: Notification.Name, frame: CGRect, in mounted: Mounted) {
      mounted.center.post(
        name: name, object: nil,
        userInfo: [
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
  }
#endif
