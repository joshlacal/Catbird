#if os(iOS)
import UIKit

// MARK: - Voice recording

extension ChatComposerView {
  static let minimumRecordingDuration: TimeInterval = 1.0

  func setUpVoice() {
    let hold = UILongPressGestureRecognizer(target: self, action: #selector(voiceHeld(_:)))
    hold.minimumPressDuration = 0.3
    voiceButton.addGestureRecognizer(hold)
    let tap = UITapGestureRecognizer(target: self, action: #selector(voiceTapped))
    tap.require(toFail: hold)
    voiceButton.addGestureRecognizer(tap)

    voicePanel.onCancelRecording = { [weak self] in
      guard let self else { return }
      self.delegate?.composerDidCancelVoiceRecording(self)
    }
    voicePanel.onStopRecording = { [weak self] in
      guard let self else { return }
      self.delegate?.composerDidStopVoiceRecording(self)
    }
    voicePanel.onDiscardPreview = { [weak self] in
      guard let self else { return }
      self.delegate?.composerDidTapDiscardVoice(self)
    }
    voicePanel.onSendPreview = { [weak self] in
      guard let self else { return }
      self.delegate?.composerDidTapSendVoice(self)
    }
  }

  /// A quick tap does not record; it explains how to.
  @objc private func voiceTapped() {
    showHint(String(localized: "Hold to record", comment: "Hint shown after a quick tap on the voice message button"))
  }

  @objc private func voiceHeld(_ gesture: UILongPressGestureRecognizer) {
    switch gesture.state {
    case .began:
      voicePressOrigin = gesture.location(in: self)
      voiceGesture = ChatComposerVoiceGesture()
      hasLockedRecording = false
      hasCancelledRecording = false
      voiceRecordingStart = Date()
      hintLabel.hide()
      delegate?.composerDidStartVoiceRecording(self)

    case .changed:
      guard !hasLockedRecording, !hasCancelledRecording else { return }
      let location = gesture.location(in: self)
      let translation = CGPoint(x: location.x - voicePressOrigin.x, y: location.y - voicePressOrigin.y)
      switch voiceGesture.update(translation: translation) {
      case .tracking(let offset, let progress):
        voicePanel.updateCancelHint(offset: offset, progress: progress)
      case .lock:
        hasLockedRecording = true
        PlatformHaptics.light()
        delegate?.composerDidLockVoiceRecording(self)
      case .cancel:
        hasCancelledRecording = true
        PlatformHaptics.light()
        delegate?.composerDidCancelVoiceRecording(self)
      }

    case .ended:
      guard !hasLockedRecording, !hasCancelledRecording else { return }
      let elapsed = Date().timeIntervalSince(voiceRecordingStart ?? Date())
      if elapsed < Self.minimumRecordingDuration {
        delegate?.composerDidCancelVoiceRecording(self)
        showHint(String(localized: "Hold to record", comment: "Hint shown after a quick tap on the voice message button"))
      } else {
        delegate?.composerDidStopVoiceRecording(self)
      }

    case .cancelled, .failed:
      guard !hasLockedRecording, !hasCancelledRecording else { return }
      delegate?.composerDidCancelVoiceRecording(self)

    default:
      break
    }
  }

  /// Shows a short hint above the composer and announces it to VoiceOver.
  func showHint(_ message: String) {
    hintLabel.show(message)
    UIAccessibility.post(notification: .announcement, argument: message)
  }

  func updateRecordingDuration(_ duration: TimeInterval) {
    voicePanel.updateDuration(duration)
  }

  func loadPreviewAudio(url: URL) {
    voicePanel.loadPreviewAudio(url: url)
  }

  func stopPreviewPlayback() {
    voicePanel.stopPlayback()
  }
}

// MARK: - Hint Label

/// A small capsule above the composer for transient hints and recording errors.
final class ChatComposerHintLabel: UIView {
  private let label = UILabel()
  private var hideWork: DispatchWorkItem?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .secondarySystemBackground
    alpha = 0
    isUserInteractionEnabled = false
    label.translatesAutoresizingMaskIntoConstraints = false
    label.textColor = .label
    label.numberOfLines = 0
    label.adjustsFontForContentSizeCategory = true
    addSubview(label)
    NSLayoutConstraint.activate([
      label.topAnchor.constraint(equalTo: topAnchor, constant: Space.xs),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Space.xs),
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Space.md),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Space.md)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var font: UIFont? {
    get { label.font }
    set { label.font = newValue }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    applyCatbirdCapsuleRadius(maximum: .lg)
  }

  func show(_ message: String) {
    label.text = message
    hideWork?.cancel()
    CatbirdUIMotion.animate(.enter) { [weak self] in self?.alpha = 1 }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { self?.hide() }
    }
    hideWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
  }

  func hide() {
    hideWork?.cancel()
    hideWork = nil
    guard alpha > 0 else { return }
    CatbirdUIMotion.animate(.exit) { [weak self] in self?.alpha = 0 }
  }
}
#endif
