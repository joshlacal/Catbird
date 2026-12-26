//
//  AudioVisualizerPreview.swift
//  Catbird
//
//  Created by Claude on 8/26/25.
//

import OSLog
import SwiftUI
import AVFoundation
import Observation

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

  let audioURL: URL
  let audioDuration: TimeInterval
  let onVideoGenerated: (URL) -> Void
  let onCancel: () -> Void

  // Waveform data
  @State private var waveformAnalyzer = AudioWaveformAnalyzer()
  @State private var waveformData: [WaveformPoint] = []

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xxl) {
          videoPreview
          if isGeneratingVideo {
            generationSection
          } else {
            controlsSection
          }
        }
        .padding(Space.screenMargin)
      }
      .scrollBounceBehavior(.basedOnSize)
      .navigationTitle("Audio Visualizer")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") {
            handleCancel()
          }
          .disabled(isGeneratingVideo)
        }
      }
      .alert("Generation Error", isPresented: $showingErrorAlert) {
        Button("OK") { }
      } message: {
        if let generationError {
          Text(generationError)
        } else {
          Text("An unknown error occurred")
        }
      }
      .task {
        await loadWaveformData()
      }
      .task {
        await visualizerService.loadAvatar(from: avatarAddress)
      }
      .onDisappear {
        audioPlaybackService.stop()
        generationTask?.cancel()
        generationTask = nil
      }
    }
  }

  // MARK: - View Sections

  /// The frame of the video that belongs to the moment being played.
  private var videoPreview: some View {
    let video = visualizerService.getVideoSize(for: audioDuration)
    let time = min(audioPlaybackService.progress, audioDuration)
    let hasAvatar = visualizerService.profileImageCache != nil
    return Canvas { context, size in
      context.withCGContext { drawing in
        drawing.scaleBy(x: size.width / video.width, y: size.height / video.height)
        drawing.drawText {
          visualizerService.renderMemoryEfficientFrameContent(
            context: drawing, currentTime: time, duration: audioDuration, waveformPoints: waveformData,
            username: username, accentColor: videoColor, videoSize: video)
        }
      }
    }
    .id(hasAvatar)
    .aspectRatio(video.width / video.height, contentMode: .fit)
    .catbirdClip(.lg)
    .accessibilityElement()
    .accessibilityLabel("Video preview")
  }

  private var controlsSection: some View {
    VStack(spacing: Space.md) {
      Button(action: togglePlayback) {
        Label(
          audioPlaybackService.isPlaying ? "Pause Preview" : "Play Preview",
          systemImage: audioPlaybackService.isPlaying ? "pause.fill" : "play.fill"
        )
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.tonal, size: .lg))

      Button(action: generateVideo) {
        Text("Generate Video")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, size: .lg))
    }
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

  private var username: String {
    appState.currentUserProfile?.handle.description ?? "user"
  }

  private var avatarAddress: String? {
    appState.currentUserProfile?.avatar?.description
  }

  /// The deep shade of the reader's accent, in every appearance: the wave, the time and the name are white.
  private var videoColor: Color {
    CatbirdThemeColors.resolve(colorScheme: .light, accent: appState.themeManager.currentAccentColor).accentText
  }

  private var progressText: LocalizedStringResource {
    let progress = visualizerService.progress

    switch progress {
    case 0..<0.2:
      return "Analyzing audio waveform…"
    case 0.2..<0.4:
      return "Setting up video encoder…"
    case 0.4..<0.8:
      return "Rendering video frames…"
    case 0.8..<0.9:
      return "Adding audio track…"
    case 0.9..<1.0:
      return "Finalizing video…"
    default:
      return "Almost done…"
    }
  }

  // MARK: - Waveform Loading
  
  private func loadWaveformData() async {
    do {
      waveformData = try await waveformAnalyzer.analyzeAudioFile(at: audioURL).waveformPoints
    } catch {
      // Without its data the video draws a moving wave, and so does its preview.
      logger.debug("Failed to analyze audio waveform: \(error)")
    }
  }

  // MARK: - Actions
  
  private func togglePlayback() {
    if audioPlaybackService.isPlaying {
      stopPreview()
    } else {
      startPreview()
    }
  }
  
  private func startPreview() {
    do {
      try audioPlaybackService.play(url: audioURL)
    } catch {
      Logger(subsystem: "blue.catbird", category: "AudioVisualizerPreview")
        .error("Failed to start audio preview playback: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "play this audio preview", comment: "Action phrase when audio preview playback fails")
      ) {
        generationError = message
        showingErrorAlert = true
      }
    }
  }
  
  private func stopPreview() {
    audioPlaybackService.stop()
  }
  
  private func resetPreview() {
    stopPreview()
  }
  
  private func generateVideo() {
    guard !isGeneratingVideo else { return }
    
    stopPreview()
    isGeneratingVideo = true
    generationTask?.cancel()
    
    generationTask = Task { @MainActor in
      defer {
        generationTask = nil
      }
      do {
        let videoURL = try await visualizerService.generateVisualizerVideo(
          audioURL: audioURL,
          profileImage: nil,
          username: username,
          accentColor: videoColor,
          duration: audioDuration,
          avatarURL: avatarAddress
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
        guard !Task.isCancelled else {
          isGeneratingVideo = false
          return
        }
        isGeneratingVideo = false
        Logger(subsystem: "blue.catbird", category: "AudioVisualizerPreview")
          .error("Failed to generate audio visualizer video: \(error.localizedDescription, privacy: .public)")
        if let message = UserFacingError.message(
          for: error,
          action: String(localized: "generate the audio video", comment: "Action phrase when generating an audio visualizer video fails")
        ) {
          generationError = message
          showingErrorAlert = true
        }
      }
    }
  }
  
  private func handleCancel() {
    generationTask?.cancel()
    generationTask = nil
    isGeneratingVideo = false
    resetPreview()
    onCancel()
    dismiss()
  }
}

// MARK: - Drawing

extension CGContext {
  /// Runs `draw` with this context as the one that text is drawn in.
  fileprivate func drawText(_ draw: () -> Void) {
    #if os(iOS)
      UIGraphicsPushContext(self)
      defer { UIGraphicsPopContext() }
    #else
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: self, flipped: true)
      defer { NSGraphicsContext.restoreGraphicsState() }
    #endif
    draw()
  }
}

// MARK: - Preview

#if DEBUG
  #Preview("AudioVisualizerPreview") {
    AudioVisualizerPreview(
      audioURL: URL(fileURLWithPath: "/tmp/test.m4a"),
      audioDuration: 30.0,
      onVideoGenerated: { _ in },
      onCancel: {}
    )
}

#endif
