import AVFoundation
import CatbirdMLSCore
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

private let voicePlayerLogger = Logger(subsystem: "blue.catbird", category: "VoicePlayer")

struct VoiceMessagePlayerView: View {
  let audioData: AudioEmbedData
  let isOwnMessage: Bool
  var conversationID: String?

  @State private var isPlaying = false
  @State private var isScrubbing = false
  @State private var progress: Double = 0
  @State private var playbackRate: VoicePlaybackRate = .one
  @State private var isLoading = false
  @State private var loadError: String?
  @State private var audioPlayer: AVAudioPlayer?
  @State private var progressTimer: Timer?
  @State private var showTranscript = false

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var totalDurationSeconds: Double {
    if let player = audioPlayer, player.duration > 0 {
      return player.duration
    }
    return Double(max(audioData.durationMs, 0)) / 1000.0
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.md) {
        playPauseButton

        VoiceWaveformView(
          waveform: audioData.waveform,
          progress: progress,
          durationSeconds: totalDurationSeconds,
          isPlaying: isPlaying,
          isOwnMessage: isOwnMessage,
          accentColor: isOwnMessage ? theme.onAccent : theme.accentChrome,
          trackColor: isOwnMessage ? theme.border(.prominent) : theme.border(.subtle),
          onScrubBegan: handleScrubBegan,
          onScrubChanged: handleScrubChanged,
          onScrubEnded: handleScrubEnded
        )
        .layoutPriority(-1)

        trailingControls
      }

      if let error = loadError {
        Text(error)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(isOwnMessage ? theme.onAccent : theme.semantic(.danger))
          .lineLimit(2)
      }

      if let transcript = audioData.transcript, !transcript.isEmpty {
        transcriptButton(transcript)
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
    .onDisappear {
      self.stopPlayback()
    }
  }

  // MARK: - Subviews

  private var playPauseButton: some View {
    Button(action: handleTap) {
      ZStack {
        Circle()
          .fill(playButtonFill)

        if isLoading {
          ProgressView()
            .tint(isOwnMessage ? theme.onAccent : theme.onAccent)
        } else if loadError != nil {
          Image(systemName: "arrow.clockwise")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.onAccent)
        } else {
          Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.onAccent)
            .catbirdSymbolReplace()
        }
      }
      .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(isLoading)
    .accessibilityLabel(playButtonAccessibilityLabel)
  }

  private var playButtonFill: Color {
    if loadError != nil {
      return theme.semantic(.danger)
    }
    return isOwnMessage ? theme.accentText : theme.accentChrome
  }

  private var playButtonAccessibilityLabel: Text {
    if isPlaying {
      return Text(
        "Pause voice message",
        comment: "Accessibility label to pause voice message playback"
      )
    }
    if loadError != nil {
      return Text(
        "Retry voice message",
        comment: "Accessibility label to retry loading a voice message"
      )
    }
    return Text(
      "Play voice message",
      comment: "Accessibility label to play a voice message"
    )
  }

  private var trailingControls: some View {
    VStack(alignment: .trailing, spacing: Space.xs) {
      Button(action: cyclePlaybackRate) {
        Text(playbackRate.label)
          .appFont(AppTextRole.caption2)
          .monospacedDigit()
          .foregroundStyle(isOwnMessage ? theme.onAccent : theme.text(.primary))
          .padding(.horizontal, Space.sm)
          .padding(.vertical, Space.hairline)
          .background(
            Radius.capsule.fill(isOwnMessage ? theme.border(.prominent) : theme.surface(.elevated))
          )
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Playback speed \(playbackRate.label)",
          comment: "Accessibility label for voice message playback speed toggle"
        )
      )
      .accessibilityHint(
        Text(
          "Cycles playback speed between 1x, 1.5x, and 2x",
          comment: "Accessibility hint for voice message playback speed toggle"
        )
      )

      Text(formattedDuration)
        .appFont(AppTextRole.caption2)
        .monospacedDigit()
        .foregroundStyle(isOwnMessage ? theme.onAccent : theme.text(.secondary))
        .fixedSize()
    }
    .fixedSize(horizontal: true, vertical: false)
  }

  private func transcriptButton(_ transcript: String) -> some View {
    Button {
      Motion.withAnimation(Motion.instant, reduceMotion: self.effectiveReduceMotion) {
        self.showTranscript.toggle()
      }
    } label: {
      VStack(alignment: .leading, spacing: Space.xs) {
        if showTranscript {
          Rectangle()
            .fill(isOwnMessage ? theme.border(.prominent) : theme.border(.subtle))
            .frame(height: 1)
          Text(transcript)
            .appFont(AppTextRole.caption)
            .foregroundStyle(isOwnMessage ? theme.onAccent : theme.text(.secondary))
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
        } else {
          HStack(spacing: Space.xs) {
            Image(systemName: "text.quote")
              .appFont(AppTextRole.caption2)
            Text(
              "Show transcript",
              comment: "Button to reveal the text transcript of a voice message"
            )
            .appFont(AppTextRole.caption2)
            .lineLimit(1)
          }
          .foregroundStyle(isOwnMessage ? theme.onAccent : theme.text(.secondary))
        }
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  // MARK: - Scrubbing & Rate Controls

  private func handleScrubBegan() {
    isScrubbing = true
    stopProgressTimer()
  }

  private func handleScrubChanged(_ newProgress: Double) {
    progress = newProgress
  }

  private func handleScrubEnded(_ finalProgress: Double) {
    isScrubbing = false
    progress = finalProgress
    if let player = audioPlayer, player.duration > 0 {
      let targetTime = finalProgress * player.duration
      player.currentTime = min(max(targetTime, 0), player.duration)
      if isPlaying {
        startProgressTimer()
      }
    }
  }

  private func cyclePlaybackRate() {
    playbackRate = playbackRate.next
    if let player = audioPlayer {
      player.enableRate = true
      player.rate = playbackRate.rawValue
    }
  }

  // MARK: - Playback

  private func handleTap() {
    if loadError != nil {
      loadError = nil
      audioPlayer = nil
      Task { await startPlayback() }
    } else {
      togglePlayback()
    }
  }

  private func togglePlayback() {
    if isPlaying {
      stopPlayback()
    } else {
      Task { await startPlayback() }
    }
  }

  @MainActor
  private func startPlayback() async {
    if let player = audioPlayer {
      configureAudioSession()
      player.enableRate = true
      player.rate = playbackRate.rawValue
      if progress > 0, progress < 1, player.duration > 0 {
        player.currentTime = progress * player.duration
      }
      player.play()
      isPlaying = true
      startProgressTimer()
      return
    }

    isLoading = true
    loadError = nil

    let outcome = await VoiceMessageAudioLoader.loadPlayer(
      audioData: audioData,
      conversationID: conversationID,
      appState: appState
    )
    switch outcome {
    case .loaded(let player):
      startLoadedPlayer(player)
    case .cancelled:
      isLoading = false
    case .failed(let message):
      isLoading = false
      loadError = message
    }
  }

  @MainActor
  private func startLoadedPlayer(_ player: AVAudioPlayer) {
    player.enableRate = true
    player.rate = playbackRate.rawValue
    player.prepareToPlay()
    if progress > 0, progress < 1, player.duration > 0 {
      player.currentTime = progress * player.duration
    }
    voicePlayerLogger.info("[play] player ready: duration=\(player.duration)s")

    configureAudioSession()
    audioPlayer = player
    isLoading = false

    guard player.play() else {
      voicePlayerLogger.error("[play] player.play() returned false")
      loadError = String(
        localized: "Playback couldn’t start. Tap to try again.",
        comment: "Error when audio player refuses to start playback"
      )
      audioPlayer = nil
      return
    }

    isPlaying = true
    startProgressTimer()
  }

  private func stopPlayback() {
    audioPlayer?.pause()
    isPlaying = false
    stopProgressTimer()
  }

  private func configureAudioSession() {
    #if os(iOS)
      do {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true, options: [])
      } catch {
        voicePlayerLogger.warning("[play] audio session config failed: \(error)")
      }
    #endif
  }

  private func startProgressTimer() {
    stopProgressTimer()
    progressTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
      guard !isScrubbing, let player = audioPlayer else { return }
      if player.isPlaying {
        progress = player.duration > 0 ? player.currentTime / player.duration : 0
      } else {
        progress = 0
        isPlaying = false
        stopProgressTimer()
      }
    }
  }

  private func stopProgressTimer() {
    progressTimer?.invalidate()
    progressTimer = nil
  }

  private var formattedDuration: String {
    let total = totalDurationSeconds
    let remaining: Double
    if isScrubbing || isPlaying || progress > 0 {
      remaining = max(0, total * (1.0 - progress))
    } else {
      remaining = total
    }
    return VoiceWaveformScrubLogic.formattedTime(seconds: remaining)
  }
}

#if DEBUG
  #Preview {
    VoiceMessagePlayerView(
      audioData: AudioEmbedData(
        blobId: "test-blob",
        key: Data(),
        iv: Data(),
        sha256: "abc",
        contentType: "audio/ogg; codecs=opus",
        size: 5000,
        durationMs: 42000,
        waveform: (0..<48).map { _ in Float.random(in: 0.15...1.0) },
        transcript: "Corners match cleanly now and scrubbing feels crisp."
      ),
      isOwnMessage: false
    )
    .frame(width: 280)
    .padding()
  }
#endif
