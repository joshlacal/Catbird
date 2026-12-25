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

    /// Once the keyboard has settled, the floor holds the bar on the keyboard's
    /// final frame. It stays there for as long as the keyboard is up: the layout
    /// guide can reach the keyboard's top and then fall back to the safe area.
    @objc func keyboardDidChangeFrame(_ notification: Notification) {
      guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
      let overlap = keyboardOverlap(screenFrame: frame)
      setKeyboardFloor(overlap, duration: nil)
      if overlap > 0, !guideTracksKeyboard, let containerView {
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

    /// Whether the layout guide sits at the docked keyboard's top right now.
    private var guideTracksKeyboard: Bool {
      guard let containerView else { return false }
      return ChatComposerKeyboardGeometry.guideTracksKeyboard(
        guideTop: containerView.keyboardLayoutGuide.layoutFrame.minY,
        containerMaxY: containerView.bounds.maxY,
        keyboardOverlap: keyboardFloor
      )
    }

    /// The transcript is being dragged, which can swipe the keyboard down. Only
    /// the layout guide follows the finger, so the floor lets go for the drag,
    /// and only when the guide is at the keyboard's top (the bar does not move).
    func transcriptDragDidBegin() {
      guard keyboardFloor > 0, guideTracksKeyboard else { return }
      isKeyboardFloorReleasedForDrag = true
      keyboardFloorConstraint?.constant = 0
    }

    /// Takes the floor back after a drag that left the keyboard up. Called when
    /// the drag ends and after every container layout; it waits for the guide to
    /// be back at the keyboard's top, so the bar never jumps. A drag that hides
    /// the keyboard ends in `keyboardWillHide`, which clears the floor instead.
    func restoreKeyboardFloorAfterDrag(isDragging: Bool) {
      guard isKeyboardFloorReleasedForDrag, !isDragging, guideTracksKeyboard else { return }
      isKeyboardFloorReleasedForDrag = false
      keyboardFloorConstraint?.constant = -keyboardFloor
    }

    /// Moves the floor to `height` above the container's bottom (zero leaves the
    /// bar to the layout guide), relaying out the container so the transcript's
    /// bottom inset follows. A keyboard `duration` matches the keyboard's move.
    private func setKeyboardFloor(_ height: CGFloat, duration: Double?) {
      guard abs(height - keyboardFloor) > 0.5 || isKeyboardFloorReleasedForDrag else { return }
      keyboardFloor = height
      isKeyboardFloorReleasedForDrag = false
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
