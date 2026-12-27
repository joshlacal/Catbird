//
//  AudioVisualizerPreview.swift
//  Catbird
//
//  Created by Claude on 8/26/25.
//

import AVFoundation
import OSLog
import Observation
import SwiftUI

struct AudioVisualizerPreview: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  @State private var visualizerService = AudioVisualizerService()
  @State private var audioPlaybackService = AudioPlaybackService()
  @State private var generationTask: Task<Void, Never>?
  @State private var isGeneratingVideo = false
  @State private var generationError: String?
  @State private var showingErrorAlert = false

  @State private var selectedBackdrop: AudioVisualizerBackdrop = .catbirdBlue
  @State private var showProfilePictureOverlay = true

  let audioURL: URL
  let audioDuration: TimeInterval
  let onVideoGenerated: (URL) -> Void
  let onCancel: () -> Void

  @State private var waveformAnalyzer = AudioWaveformAnalyzer()
  @State private var waveformData: [WaveformPoint] = []

  private static let skipStep: TimeInterval = 5
  private static let previewLogger = Logger(subsystem: "blue.catbird", category: "AudioVisualizerPreview")

  var body: some View {
    NavigationStack {
      ViewThatFits(in: .vertical) {
        studioLayout
        ScrollView { studioLayout }
          .scrollBounceBehavior(.basedOnSize)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Audio Visualizer")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") {
            handleCancel()
          }
          .disabled(isGeneratingVideo)
        }

        ToolbarItem(placement: .primaryAction) {
          Button("Generate Video") {
            generateVideo()
          }
          .disabled(isGeneratingVideo)
        }
      }
      .alert("Generation Error", isPresented: $showingErrorAlert) {
        Button("OK") {}
      } message: {
        Text(generationError ?? "An unknown error occurred")
      }
      .task { await loadWaveformData() }
      .task { await visualizerService.loadAvatar(from: avatarAddress) }
      .onDisappear {
        audioPlaybackService.stop()
        generationTask?.cancel()
        generationTask = nil
      }
    }
    .catbirdSheetChrome()
  }

  // MARK: - Studio Layout

  private var studioLayout: some View {
    VStack(spacing: 0) {
      VStack(spacing: Space.xxl) {
        videoPreview
        if isGeneratingVideo {
          generationSection
        } else {
          scrubberSection
          transportCapsule
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.xl)
      .padding(.bottom, Space.lg)

      Spacer(minLength: Space.lg)

      if !isGeneratingVideo {
        AudioVisualizerExportShelf(
          selectedBackdrop: $selectedBackdrop,
          showProfilePictureOverlay: $showProfilePictureOverlay
        )
      }
    }
  }

  private var videoPreview: some View {
    let video = visualizerService.getVideoSize(for: audioDuration)
    let time = clampedCurrentTime
    let hasAvatar = visualizerService.profileImageCache != nil
    let backdropColor = selectedBackdrop.backgroundColor
    let foregroundColor = selectedBackdrop.foregroundColor
    let showOverlay = showProfilePictureOverlay

    return Canvas { context, size in
      context.withCGContext { drawing in
        drawing.scaleBy(x: size.width / video.width, y: size.height / video.height)
        drawing.drawText {
          visualizerService.renderStudioFrameContent(
            context: drawing,
            spec: AudioVisualizerFrameSpec(
              currentTime: time,
              duration: audioDuration,
              waveformPoints: waveformData,
              username: username,
              accentColor: backdropColor,
              videoSize: video,
              showProfileOverlay: showOverlay,
              foregroundColor: foregroundColor
            )
          )
        }
      }
    }
    .id("\(hasAvatar)-\(selectedBackdrop.rawValue)-\(showOverlay)")
    .aspectRatio(video.width / video.height, contentMode: .fit)
    .catbirdClip(.lg)
    .catbirdElevation(.raised)
    .accessibilityElement()
    .accessibilityLabel("Video preview")
  }

  private var scrubberSection: some View {
    VStack(spacing: Space.sm) {
      AudioWaveformScrubber(
        waveformPoints: waveformData,
        currentTime: clampedCurrentTime,
        duration: audioDuration,
        onSeek: { target in
          audioPlaybackService.seek(to: target, duration: audioDuration)
        }
      )

      HStack {
        Text(verbatim: formatTime(clampedCurrentTime))
          .appFont(AppTextRole.footnote.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
        Spacer()
        Text(verbatim: formatTime(audioDuration))
          .appFont(AppTextRole.footnote.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
      }
    }
  }

  private var transportCapsule: some View {
    HStack(spacing: Space.xxl) {
      CatbirdIconButton(
        systemImage: "gobackward.5",
        label: "Skip back 5 seconds",
        size: .md,
        style: .quiet
      ) {
        skip(by: -Self.skipStep)
      }

      CatbirdIconButton(
        systemImage: audioPlaybackService.isPlaying ? "pause.fill" : "play.fill",
        label: audioPlaybackService.isPlaying ? "Pause" : "Play",
        size: .lg,
        style: .primary
      ) {
        togglePlayback()
      }

      CatbirdIconButton(
        systemImage: "goforward.5",
        label: "Skip forward 5 seconds",
        size: .md,
        style: .quiet
      ) {
        skip(by: Self.skipStep)
      }
    }
    .padding(.horizontal, Space.xl)
    .padding(.vertical, Space.sm)
    .catbirdGlass(.regular, in: Capsule(style: .continuous), interactive: true)
    .catbirdElevation(.floating)
  }

  private var generationSection: some View {
    VStack(spacing: Space.xl) {
      VStack(spacing: Space.xs) {
        Text("Generating Video…")
          .appFont(AppTextRole.prominentHeading)
          .foregroundStyle(theme.text(.primary))
        Text(progressText)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .multilineTextAlignment(.center)

      ProgressView(value: min(max(visualizerService.progress, 0), 1))
        .tint(theme.accentChrome)

      Button("Cancel Generation") {
        handleCancel()
      }
      .buttonStyle(.catbird(.quiet, size: .md))
    }
  }

  // MARK: - Computed Properties

  private var clampedCurrentTime: TimeInterval {
    let safeDuration = audioDuration.isFinite ? max(0, audioDuration) : 0
    let safeProgress = audioPlaybackService.progress.isFinite ? max(0, audioPlaybackService.progress) : 0
    return min(safeProgress, safeDuration)
  }

  private var username: String {
    appState.currentUserProfile?.handle.description ?? "user"
  }

  private var avatarAddress: String? {
    appState.currentUserProfile?.avatar?.description
  }

  private var progressText: LocalizedStringResource {
    switch visualizerService.progress {
    case 0..<0.2: return "Analyzing audio waveform…"
    case 0.2..<0.4: return "Setting up video encoder…"
    case 0.4..<0.8: return "Rendering video frames…"
    case 0.8..<0.9: return "Adding audio track…"
    case 0.9..<1.0: return "Finalizing video…"
    default: return "Almost done…"
    }
  }
}

// MARK: - Actions

extension AudioVisualizerPreview {
  private func loadWaveformData() async {
    do {
      waveformData = try await waveformAnalyzer.analyzeAudioFile(at: audioURL).waveformPoints
    } catch {
      Self.previewLogger.debug("Failed to analyze audio waveform: \(error)")
    }
  }

  private func togglePlayback() {
    if audioPlaybackService.isPlaying {
      audioPlaybackService.pause()
    } else if audioPlaybackService.hasLoadedAudio {
      resumePreview()
    } else {
      startPreview(from: clampedCurrentTime)
    }
  }

  private func skip(by delta: TimeInterval) {
    audioPlaybackService.seek(to: clampedCurrentTime + delta, duration: audioDuration)
  }

  private func startPreview(from startTime: TimeInterval) {
    do {
      try audioPlaybackService.play(url: audioURL, from: startTime)
    } catch {
      presentPlaybackError(error)
    }
  }

  private func resumePreview() {
    do {
      try audioPlaybackService.resume()
    } catch {
      presentPlaybackError(error)
    }
  }

  private func presentPlaybackError(_ error: Error) {
    let action = String(
      localized: "play this audio preview",
      comment: "Action phrase when audio preview playback fails"
    )
    presentError(error, action: action)
  }

  private func generateVideo() {
    guard !isGeneratingVideo else { return }

    audioPlaybackService.pause()
    isGeneratingVideo = true
    generationTask?.cancel()

    let backdropColor = selectedBackdrop.backgroundColor
    let foregroundColor = selectedBackdrop.foregroundColor
    let showOverlay = showProfilePictureOverlay

    generationTask = Task { @MainActor in
      defer { generationTask = nil }
      do {
        let videoURL = try await visualizerService.generateVisualizerVideo(
          audioURL: audioURL,
          profileImage: nil,
          username: username,
          accentColor: backdropColor,
          duration: audioDuration,
          avatarURL: showOverlay ? avatarAddress : nil,
          showProfileOverlay: showOverlay,
          foregroundColor: foregroundColor
        )
        guard !Task.isCancelled else {
          isGeneratingVideo = false
          try? FileManager.default.removeItem(at: videoURL)
          return
        }
        isGeneratingVideo = false
        onVideoGenerated(videoURL)
        dismiss()
      } catch is CancellationError {
        isGeneratingVideo = false
      } catch {
        handleGenerationFailure(error)
      }
    }
  }

  private func handleGenerationFailure(_ error: Error) {
    guard !Task.isCancelled else {
      isGeneratingVideo = false
      return
    }
    isGeneratingVideo = false
    presentError(
      error,
      action: String(
        localized: "generate the audio video",
        comment: "Action phrase when generating an audio visualizer video fails"
      )
    )
  }

  private func presentError(_ error: Error, action: String) {
    Self.previewLogger.error("Audio visualizer error: \(error.localizedDescription, privacy: .public)")
    if let message = UserFacingError.message(for: error, action: action) {
      generationError = message
      showingErrorAlert = true
    }
  }

  private func formatTime(_ timeInterval: TimeInterval) -> String {
    let safeSeconds = timeInterval.isFinite ? max(0, Int(timeInterval.rounded())) : 0
    return Duration.seconds(safeSeconds).formatted(.time(pattern: .minuteSecond))
  }

  private func handleCancel() {
    generationTask?.cancel()
    generationTask = nil
    isGeneratingVideo = false
    audioPlaybackService.stop()
    onCancel()
    dismiss()
  }
}

#if DEBUG
  #Preview("AudioVisualizerPreview") {
    AudioVisualizerPreview(
      audioURL: URL(fileURLWithPath: "/tmp/test.m4a"),
      audioDuration: 42.0,
      onVideoGenerated: { _ in },
      onCancel: {}
    )
  }
#endif
