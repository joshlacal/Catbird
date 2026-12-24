#if os(iOS)
import AVFoundation
import UIKit

/// Recording and preview states of a voice message, shown in place of the text
/// row while the composer is in `.recording` or `.preview` mode.
final class ChatComposerVoicePanel: UIView {
  var onCancelRecording: (() -> Void)?
  var onStopRecording: (() -> Void)?
  var onDiscardPreview: (() -> Void)?
  var onSendPreview: (() -> Void)?

  private let fontManager: FontManager
    private lazy var idleHeight = heightAnchor.constraint(equalToConstant: 0)

  // Recording
  let recordingStack = UIStackView()
  private let recordingCancelButton = ChatComposerHitButton(type: .system)
  private let recordingDot = UIView()
  private let durationLabel = UILabel()
  private let lockIcon = UIImageView(image: UIImage(systemName: "lock.fill"))
  private let slideHint = UIStackView()
  private let slideHintLabel = UILabel()
  private let stopButton = ChatComposerHitButton(type: .system)

  // Preview
  let previewStack = UIStackView()
  private let discardButton = ChatComposerHitButton(type: .system)
  private let playButton = ChatComposerHitButton(type: .system)
  private let waveformView = ComposerWaveformView()
  private let previewDurationLabel = UILabel()
  private let previewSendButton = ChatComposerHitButton(type: .system)

  private var player: AVAudioPlayer?
  private var displayLink: CADisplayLink?
  private var isPlaying = false
  private var isPulsing = false

  init(fontManager: FontManager) {
    self.fontManager = fontManager
    super.init(frame: .zero)
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: - Setup

  private func setUp() {
    translatesAutoresizingMaskIntoConstraints = false
    setUpRecording()
    setUpPreview()
    for stack in [recordingStack, previewStack] {
      stack.translatesAutoresizingMaskIntoConstraints = false
      stack.axis = .horizontal
      stack.alignment = .center
      }
      show(.compose)
      ChatComposerTypography.install(on: self, using: fontManager) { $0.applyFonts() }
    waveformView.onSeek = { [weak self] progress in
      guard let self, let player = self.player else { return }
      player.currentTime = Double(progress) * player.duration
    }
  }

  private static func iconButton(
    _ button: ChatComposerHitButton, systemImage: String, foreground: UIColor, background: UIColor?, label: String
  ) {
    var config = background == nil ? UIButton.Configuration.plain() : UIButton.Configuration.filled()
    config.image = UIImage(systemName: systemImage)
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
      pointSize: CatbirdButtonSize.sm.iconGlyphSize, weight: .semibold)
    config.baseForegroundColor = foreground
    if let background { config.baseBackgroundColor = background }
    config.cornerStyle = .capsule
    config.contentInsets = .zero
    button.configuration = config
    button.accessibilityLabel = label
    button.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: ChatComposerView.controlSize),
      button.heightAnchor.constraint(equalToConstant: ChatComposerView.controlSize)
    ])
  }

  private func setUpRecording() {
    let danger = UIColor(CatbirdSRGBColor.semanticDangerColor)
    Self.iconButton(
      recordingCancelButton, systemImage: "xmark.circle.fill", foreground: .secondaryLabel, background: nil,
      label: String(localized: "Cancel recording", comment: "Accessibility label for button canceling voice recording"))
    recordingCancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

    recordingDot.translatesAutoresizingMaskIntoConstraints = false
    recordingDot.backgroundColor = danger
    recordingDot.isAccessibilityElement = false
    NSLayoutConstraint.activate([
      recordingDot.widthAnchor.constraint(equalToConstant: Space.sm),
      recordingDot.heightAnchor.constraint(equalToConstant: Space.sm)
    ])

    durationLabel.textColor = .label
    durationLabel.adjustsFontForContentSizeCategory = true
    durationLabel.text = Self.format(0)
    durationLabel.setContentHuggingPriority(.required, for: .horizontal)

    lockIcon.tintColor = .secondaryLabel
    lockIcon.alpha = 0
    lockIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)

    let chevron = UIImageView(image: UIImage(systemName: "chevron.left"))
    chevron.tintColor = .secondaryLabel
    chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
    slideHintLabel.text = String(localized: "Slide to cancel", comment: "Hint shown while holding to record a voice message: slide left to cancel")
    slideHintLabel.textColor = .secondaryLabel
    slideHintLabel.adjustsFontForContentSizeCategory = true
    slideHint.addArrangedSubview(chevron)
    slideHint.addArrangedSubview(slideHintLabel)
    slideHint.axis = .horizontal
    slideHint.alignment = .center
    slideHint.spacing = Space.xs
    slideHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    Self.iconButton(
      stopButton, systemImage: "stop.fill", foreground: .label, background: .tertiarySystemFill,
      label: String(localized: "Stop recording", comment: "Accessibility label for button stopping voice recording"))
    stopButton.addTarget(self, action: #selector(stopTapped), for: .touchUpInside)
    stopButton.isHidden = true

    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let info = UIStackView(arrangedSubviews: [recordingDot, durationLabel, lockIcon])
    info.axis = .horizontal
    info.alignment = .center
    info.spacing = Space.sm
    for view in [recordingCancelButton, info, spacer, slideHint, stopButton] as [UIView] {
      recordingStack.addArrangedSubview(view)
    }
    recordingStack.spacing = Space.sm
  }

  private func setUpPreview() {
    Self.iconButton(
      discardButton, systemImage: "trash.fill", foreground: UIColor(CatbirdSRGBColor.semanticDangerColor),
      background: nil,
      label: String(localized: "Discard recording", comment: "Accessibility label for button discarding a recorded voice preview"))
    discardButton.addTarget(self, action: #selector(discardTapped), for: .touchUpInside)
    Self.iconButton(
      playButton, systemImage: "play.fill", foreground: .label, background: .tertiarySystemFill,
      label: String(localized: "Play preview", comment: "Accessibility label for button playing a recorded voice preview"))
    playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
    Self.iconButton(
      previewSendButton, systemImage: "arrow.up", foreground: ChatComposerGlass.onAccent(tintOf: previewSendButton), background: .tintColor,
      label: String(localized: "Send voice message", comment: "Accessibility label for button sending a recorded voice message"))
    previewSendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)

    waveformView.translatesAutoresizingMaskIntoConstraints = false
    waveformView.heightAnchor.constraint(equalToConstant: ControlHeight.sm).isActive = true
    waveformView.setContentHuggingPriority(.defaultLow, for: .horizontal)
    waveformView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    previewDurationLabel.textColor = .secondaryLabel
    previewDurationLabel.adjustsFontForContentSizeCategory = true
    previewDurationLabel.setContentHuggingPriority(.required, for: .horizontal)
    previewDurationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    for view in [discardButton, playButton, waveformView, previewDurationLabel, previewSendButton] as [UIView] {
      previewStack.addArrangedSubview(view)
    }
    previewStack.spacing = Space.xs
  }

  private func applyFonts() {
    traitCollection.performAsCurrent {
      durationLabel.font = AppUIFont.font(
        fontManager, size: Typography.Size.subheadline, weight: .regular, textStyle: .subheadline,
        monospacedDigits: true)
      slideHintLabel.font = AppUIFont.font(
        fontManager, size: Typography.Size.footnote, weight: .regular, textStyle: .footnote)
      previewDurationLabel.font = AppUIFont.font(
        fontManager, size: Typography.Size.caption, weight: .regular, textStyle: .caption1, monospacedDigits: true)
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    recordingDot.applyCatbirdCapsuleRadius()
  }

  // MARK: - State

  /// The panel overlays the input row; only its controls take touches, so the
  /// text view underneath stays reachable whenever the panel is not in use.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self ? nil : hit
  }

  func show(_ mode: ComposerMode) {
    switch mode {
    case .compose:
        mount(nil)
      stopPlayback()
      stopPulse()
    case .recording(let locked):
        mount(recordingStack)
      stopButton.isHidden = !locked
        stopButton.isAccessibilityElement = locked
      slideHint.isHidden = locked
      lockIcon.alpha = locked ? 1 : 0
      updateCancelHint(offset: 0, progress: 0)
      startPulse()
    case .preview(let duration, let waveform):
        mount(previewStack)
      previewDurationLabel.text = Self.format(duration)
      waveformView.setWaveform(waveform, progress: 0)
      updatePlayButton(playing: false)
      stopPulse()
    }
  }

    // Hidden stacks can still expose their buttons through the glass effect view.
    // The input row owns the composer's height, so detach inactive controls entirely.
    private func mount(_ stack: UIStackView?) {
      if stack !== recordingStack { recordingStack.removeFromSuperview() }
      if stack !== previewStack { previewStack.removeFromSuperview() }
      accessibilityElementsHidden = stack == nil
      idleHeight.isActive = stack == nil
      guard let stack, stack.superview !== self else { return }

      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor)
      ])
    }

  func updateDuration(_ duration: TimeInterval) {
    durationLabel.text = Self.format(duration)
  }

  /// Moves the slide-to-cancel hint with the finger and fades it as it nears cancel.
  func updateCancelHint(offset: CGFloat, progress: CGFloat) {
    slideHint.transform = CGAffineTransform(translationX: offset, y: 0)
    slideHint.alpha = 1 - min(1, max(0, progress)) * 0.6
  }

  static func format(_ duration: TimeInterval) -> String {
    Duration.seconds(max(0, Int(duration))).formatted(.time(pattern: .minuteSecond))
  }

  // MARK: - Pulse

  private func startPulse() {
    guard !UIAccessibility.isReduceMotionEnabled, !isPulsing else { return }
    isPulsing = true
    let pulse = CABasicAnimation(keyPath: "opacity")
    pulse.fromValue = 1
    pulse.toValue = 0.3
    pulse.duration = 0.8
    pulse.autoreverses = true
    pulse.repeatCount = .infinity
    recordingDot.layer.add(pulse, forKey: "pulse")
  }

  private func stopPulse() {
    isPulsing = false
    recordingDot.layer.removeAnimation(forKey: "pulse")
  }

  // MARK: - Preview Playback

  func loadPreviewAudio(url: URL) {
    guard player == nil else { return }
    player = try? AVAudioPlayer(contentsOf: url)
    player?.prepareToPlay()
  }

  func releasePreviewAudio() {
    stopPlayback()
    player = nil
  }

  func stopPlayback() {
    player?.pause()
    isPlaying = false
    updatePlayButton(playing: false)
    displayLink?.invalidate()
    displayLink = nil
  }

  private func startPlayback() {
    guard let player else { return }
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    try? session.setActive(true, options: [])
    player.play()
    isPlaying = true
    updatePlayButton(playing: true)
    let link = CADisplayLink(target: ChatComposerDisplayLinkProxy { [weak self] in
      self?.updateProgress()
    }, selector: #selector(ChatComposerDisplayLinkProxy.tick))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30)
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func updateProgress() {
    guard let player else { return }
    if player.isPlaying {
      let progress = player.duration > 0 ? player.currentTime / player.duration : 0
      waveformView.setProgress(Float(progress))
      previewDurationLabel.text = Self.format(player.duration - player.currentTime)
    } else if isPlaying {
      stopPlayback()
      waveformView.setProgress(0)
      previewDurationLabel.text = Self.format(player.duration)
    }
  }

  private func updatePlayButton(playing: Bool) {
    var config = playButton.configuration
    config?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
    playButton.configuration = config
    playButton.accessibilityLabel = playing
      ? String(localized: "Pause preview", comment: "Accessibility label to pause voice recording preview")
      : String(localized: "Play preview", comment: "Accessibility label for button playing a recorded voice preview")
  }

  // MARK: - Actions

  @objc private func cancelTapped() { onCancelRecording?() }
  @objc private func stopTapped() { onStopRecording?() }
  @objc private func playTapped() { isPlaying ? stopPlayback() : startPlayback() }

  @objc private func discardTapped() {
    releasePreviewAudio()
    onDiscardPreview?()
  }

  @objc private func sendTapped() {
    releasePreviewAudio()
    onSendPreview?()
  }
}

/// Breaks the retain cycle between a `CADisplayLink` and its target.
final class ChatComposerDisplayLinkProxy: NSObject {
  private let callback: () -> Void
  init(_ callback: @escaping () -> Void) { self.callback = callback }
  @objc func tick() { callback() }
}
#endif
