#if os(iOS)
  import UIKit

  // MARK: - Keyboard

  /// Keeps the composer (or state bar) above the software keyboard: the keyboard
  /// layout guide when it tracks, the notification-driven floor when it does not.
  extension ChatComposerHost {
    /// Every keyboard move sets the floor to the keyboard's new top edge, in the
    /// keyboard's own motion, so the bar rides up with the keyboard whether or
    /// not the layout guide follows. The composer also widens as a docked
    /// keyboard comes up and narrows as it goes.
    @objc func keyboardWillChangeFrame(_ notification: Notification) {
      guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
      let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
      let overlap = keyboardOverlap(screenFrame: frame)
      setComposerExpanded(overlap > 0, duration: duration)
      setKeyboardFloor(overlap, duration: duration)
    }

    /// Once the keyboard has settled: when the layout guide has reached the
    /// keyboard's top too, the floor lets go (the bar does not move) so the guide
    /// alone carries the bar through the interactive swipe down. When the guide
    /// was left behind, the floor keeps holding the bar above the keyboard.
    @objc func keyboardDidChangeFrame(_ notification: Notification) {
      guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
      let overlap = keyboardOverlap(screenFrame: frame)
      guard overlap > 0 else {
        setKeyboardFloor(0, duration: nil)
        return
      }
      if !releaseKeyboardFloorIfGuideTracks(), let containerView {
        Self.logger.info(
          "Keyboard layout guide left behind; holding the composer on the keyboard frame: guide top \(containerView.keyboardLayoutGuide.layoutFrame.minY, privacy: .public), keyboard top \(containerView.bounds.maxY - overlap, privacy: .public)"
        )
      }
    }

    @objc func keyboardWillHide(_ notification: Notification) {
      let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
      setComposerExpanded(false, duration: duration)
      setKeyboardFloor(0, duration: duration)
    }

    /// Lets go of the keyboard floor once the layout guide holds the bar at the
    /// keyboard's top by itself. Called after every container layout too, for a
    /// guide that catches up late.
    @discardableResult
    func releaseKeyboardFloorIfGuideTracks() -> Bool {
      guard keyboardFloor > 0 else { return true }
      guard let containerView, let floor = keyboardFloorConstraint else { return false }
      guard
        ChatComposerKeyboardGeometry.guideTracksKeyboard(
          guideTop: containerView.keyboardLayoutGuide.layoutFrame.minY,
          containerMaxY: containerView.bounds.maxY,
          keyboardOverlap: keyboardFloor
        )
      else { return false }
      keyboardFloor = 0
      floor.constant = 0
      return true
    }

    /// Moves the floor to `height` above the container's bottom (zero leaves the
    /// bar to the layout guide), relaying out the container so the transcript's
    /// bottom inset follows. A keyboard `duration` matches the keyboard's move.
    private func setKeyboardFloor(_ height: CGFloat, duration: Double?) {
      guard abs(height - keyboardFloor) > 0.5 else { return }
      keyboardFloor = height
      guard let floor = keyboardFloorConstraint, let containerView else { return }
      guard containerView.window != nil else {
        floor.constant = -height
        return
      }
      containerView.layoutIfNeeded()
      CatbirdUIMotion.animate(timing: keyboardTiming(duration: duration)) { [weak containerView] in
        floor.constant = -height
        containerView?.layoutIfNeeded()
      }
    }

    /// Morphs the composer between its resting width and its full typing width.
    private func setComposerExpanded(_ expanded: Bool, duration: Double?) {
      guard let composer, composer.isExpanded != expanded, let containerView else { return }
      guard containerView.window != nil else {
        composer.setExpanded(expanded)
        return
      }
      containerView.layoutIfNeeded()
      CatbirdUIMotion.animate(timing: keyboardTiming(duration: duration)) { [weak containerView] in
        composer.setExpanded(expanded)
        containerView?.layoutIfNeeded()
      }
    }

    /// The keyboard's own duration as a critically damped spring, or the instant
    /// intent when a notification gives none. Reduce Motion gets an ease-out.
    private func keyboardTiming(duration: Double?) -> CatbirdUIMotion.Timing {
      let reduceMotion = UIAccessibility.isReduceMotionEnabled
      guard let duration, duration > 0 else { return CatbirdUIMotion.timing(.instant, reduceMotion: reduceMotion) }
      return CatbirdUIMotion.Timing(duration: duration, dampingRatio: reduceMotion ? nil : 1)
    }

    /// The keyboard's overlap with the container, from a frame in screen
    /// coordinates (as the keyboard notifications give it).
    private func keyboardOverlap(screenFrame: CGRect) -> CGFloat {
      guard let containerView, let window = containerView.window else { return 0 }
      let frame: CGRect
      let screenMaxY: CGFloat
      if let screen = window.windowScene?.screen {
        frame = containerView.convert(screenFrame, from: screen.coordinateSpace)
        screenMaxY = containerView.convert(screen.bounds, from: screen.coordinateSpace).maxY
      } else {
        frame = containerView.convert(screenFrame, from: window)
        screenMaxY = containerView.convert(window.bounds, from: window).maxY
      }
      return ChatComposerKeyboardGeometry.overlap(
        keyboardFrame: frame,
        containerBounds: containerView.bounds,
        screenMaxY: screenMaxY
      )
    }
  }
#endif
