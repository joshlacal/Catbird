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
  var conversationID: String? = nil

  @State private var isPlaying = false
  @State private var progress: Double = 0
  @State private var isLoading = false
  @State private var loadError: String?
  @State private var audioPlayer: AVAudioPlayer?
  @State private var progressTimer: Timer?
  @State private var showTranscript = false

  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Button(action: handleTap) {
          Group {
            if isLoading {
              ProgressView()
                .scaleEffect(0.8)
                .frame(width: ControlHeight.sm, height: ControlHeight.sm)
            } else if loadError != nil {
              Image(systemName: "arrow.clockwise.circle.fill")
                .appFont(size: 32, weight: .regular, relativeTo: .title)
                .foregroundStyle(.red.opacity(0.7))
            } else {
              Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                .appFont(size: 32, weight: .regular, relativeTo: .title)
                .foregroundStyle(isOwnMessage ? .white : Color.accentColor)
            }
          }
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityLabel(
          isPlaying
            ? Text("Pause voice message", comment: "Accessibility label to pause voice message playback")
            : (loadError != nil
              ? Text("Retry voice message", comment: "Accessibility label to retry loading a voice message")
              : Text("Play voice message", comment: "Accessibility label to play a voice message"))
        )

        VoiceWaveformView(
          waveform: audioData.waveform,
          progress: progress,
          accentColor: isOwnMessage ? .white : Color.accentColor,
          trackColor: isOwnMessage ? .white.opacity(0.3) : Color.secondary.opacity(0.3)
        )
        .frame(height: 28)
        .layoutPriority(-1)

        Text(formattedDuration)
          .appFont(AppTextRole.caption).monospacedDigit()
          .foregroundStyle(isOwnMessage ? .white.opacity(0.7) : .secondary)
          .fixedSize()
      }

      if let error = loadError {
        Text(error)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(.red.opacity(0.8))
          .lineLimit(2)
      }

      if let transcript = audioData.transcript, !transcript.isEmpty {
        Button {
          Motion.withAnimation(Motion.instant, reduceMotion: self.reduceMotion) {
            self.showTranscript.toggle()
          }
        } label: {
          HStack(spacing: Space.xs) {
            Image(systemName: "text.quote")
              .appFont(AppTextRole.caption2)
            if showTranscript {
              Text(transcript)
                .appFont(AppTextRole.caption2)
                .lineLimit(nil)
            } else {
              Text("Show transcript", comment: "Button to reveal the text transcript of a voice message")
                .appFont(AppTextRole.caption2)
                .lineLimit(1)
            }
          }
          .foregroundStyle(isOwnMessage ? .white.opacity(0.7) : .secondary)
          .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(width: 240)
    .onDisappear {
      self.stopPlayback()
    }
  }

  // MARK: - Playback

  private func handleTap() {
    if loadError != nil {
      // Reset error and retry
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
      // Re-activate session for cached player
      configureAudioSession()
      player.play()
      isPlaying = true
      startProgressTimer()
      return
    }

    isLoading = true
    loadError = nil

    // Step 1: Fetch encrypted blob via Space-credentialed read relay (I14, D1)
    voicePlayerLogger.info("[play] fetching space blob \(audioData.blobId)")
    let encryptedData: Data
    do {
      let fetchResult = try await MLSSpaceBlobLocator.fetchEncryptedBlob(
        blobId: audioData.blobId,
        using: appState.client,
        actorDeviceId: appState.resolvedMLSDeviceID(),
        coordinator: appState.mlsCoordinator,
        conversationID: conversationID,
        environment: MLSSpaceBlobLocator.mlsEnvironment(for: appState.userDID)
      )
      guard !Task.isCancelled else {
        isLoading = false
        return
      }
      guard (200..<300).contains(fetchResult.responseCode), let data = fetchResult.data else {
        voicePlayerLogger.error("[play] blob fetch failed: HTTP \(fetchResult.responseCode)")
        loadError = String(localized: "Couldn’t load audio (HTTP \(fetchResult.responseCode))", comment: "Error when fetching an encrypted voice message fails. %lld is the HTTP status code.")
        isLoading = false
        return
      }
      encryptedData = data
      voicePlayerLogger.info("[play] blob fetched: \(encryptedData.count) bytes")
    } catch is CancellationError {
      isLoading = false
      return
    } catch {
      guard !Task.isCancelled else {
        isLoading = false
        return
      }
      voicePlayerLogger.error("[play] blob fetch failed: \(error.localizedDescription, privacy: .public)")
      loadError = UserFacingError.message(
        for: error,
        action: String(localized: "load this voice message", comment: "Action phrase when downloading an encrypted voice message fails")
      )
      isLoading = false
      return
    }

    guard !Task.isCancelled else {
      isLoading = false
      return
    }

    // Step 2: Decrypt blob off @MainActor
    voicePlayerLogger.info("[play] decrypt: key=\(audioData.key.count)B iv=\(audioData.iv.count)B sha256=\(audioData.sha256.prefix(16))...")
    let decrypted: Data
    do {
      decrypted = try await BlobCrypto.decryptAsync(
        ciphertext: encryptedData,
        key: audioData.key,
        iv: audioData.iv,
        expectedSHA256: audioData.sha256
      )
      guard !Task.isCancelled else {
        isLoading = false
        return
      }
      voicePlayerLogger.info("[play] decrypted: \(decrypted.count) bytes")
    } catch is CancellationError {
      isLoading = false
      return
    } catch {
      voicePlayerLogger.error("[play] decrypt failed: \(error)")
      loadError = UserFacingError.message(
        for: error,
        action: String(localized: "verify this voice message", comment: "Action phrase when decrypting a voice message fails")
      )
      isLoading = false
      return
    }

    // Step 3: Decode Opus-in-OGG (`audio/ogg; codecs=opus`) to RIFF/WAVE when needed (`FC-09`), then play via AVAudioPlayer
    do {
      let lowerMime = audioData.contentType.lowercased()
      let isOggOpus = lowerMime.contains("opus")
        || lowerMime.contains("ogg")
        || decrypted.starts(with: Data("OggS".utf8))
      let playableData: Data
      if isOggOpus {
        playableData = try await MLSClientCoordinator.decodeOpusToWav(opusData: decrypted)
      } else {
        playableData = decrypted
      }

      let player: AVAudioPlayer
      if let initialized = try? AVAudioPlayer(data: playableData) {
        player = initialized
      } else if !isOggOpus {
        let wavFallback = try await MLSClientCoordinator.decodeOpusToWav(opusData: decrypted)
        player = try AVAudioPlayer(data: wavFallback)
      } else {
        player = try AVAudioPlayer(data: playableData)
      }
      player.prepareToPlay()
      voicePlayerLogger.info("[play] player ready: duration=\(player.duration)s")

      configureAudioSession()

      audioPlayer = player
      isLoading = false

      guard player.play() else {
        voicePlayerLogger.error("[play] player.play() returned false")
        loadError = String(localized: "Playback couldn’t start. Tap to try again.", comment: "Error when audio player refuses to start playback")
        audioPlayer = nil
        return
      }

      isPlaying = true
      startProgressTimer()
    } catch {
      isLoading = false
      voicePlayerLogger.error("[play] AVAudioPlayer init failed: \(error)")
      loadError = UserFacingError.message(
        for: error,
        action: String(localized: "play this voice message", comment: "Action phrase when playing a voice message fails")
      )
    }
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
    progressTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
      guard let player = audioPlayer else { return }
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
    let totalSeconds: Int
    if let player = audioPlayer, isPlaying {
      totalSeconds = Int(player.duration - player.currentTime)
    } else {
      totalSeconds = Int(audioData.durationMs / 1000)
    }
    return Duration.seconds(max(0, totalSeconds)).formatted(.time(pattern: .minuteSecond))
  }
}

// MARK: - Voice Waveform View

struct VoiceWaveformView: View {
  let waveform: [Float]
  let progress: Double
  let accentColor: Color
  let trackColor: Color

  private let barSpacing: CGFloat = 2
  private let minBarWidth: CGFloat = 2

  var body: some View {
    GeometryReader { geo in
      let maxBars = max(1, Int(geo.size.width / (minBarWidth + barSpacing)))
      let displaySamples = downsample(waveform, to: min(waveform.count, maxBars))

      HStack(spacing: barSpacing) {
        ForEach(Array(displaySamples.enumerated()), id: \.offset) { index, sample in
          let barProgress = Double(index) / Double(max(displaySamples.count - 1, 1))
          let isActive = barProgress <= progress

          Capsule(style: .continuous)
            .fill(isActive ? accentColor : trackColor)
            .frame(
              width: max(
                minBarWidth,
                (geo.size.width - CGFloat(displaySamples.count - 1) * barSpacing)
                  / CGFloat(displaySamples.count)
              ),
              height: max(3, CGFloat(sample) * geo.size.height)
            )
        }
      }
      .frame(maxHeight: .infinity, alignment: .center)
    }
    .clipped()
  }

  private func downsample(_ samples: [Float], to count: Int) -> [Float] {
    guard samples.count > count, count > 0 else { return samples }
    let chunkSize = Double(samples.count) / Double(count)
    return (0..<count).map { i in
      let start = Int(Double(i) * chunkSize)
      let end = min(Int(Double(i + 1) * chunkSize), samples.count)
      guard start < end else { return 0 }
      return samples[start..<end].max() ?? 0
    }
  }
}

#Preview {
  VoiceMessagePlayerView(
    audioData: AudioEmbedData(
      blobId: "test-blob",
      key: Data(),
      iv: Data(),
      sha256: "abc",
      contentType: "audio/ogg; codecs=opus",
      size: 5000,
      durationMs: 12500,
      waveform: (0..<64).map { _ in Float.random(in: 0.1...1.0) },
      transcript: "Hello, this is a test voice message."
    ),
    isOwnMessage: false
  )
  .frame(width: 280)
  .padding()
}
