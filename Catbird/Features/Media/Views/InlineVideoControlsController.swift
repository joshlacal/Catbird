//
//  InlineVideoControlsController.swift
//  Catbird
//

import Foundation

/// Pure visibility and overlay rules for inline HLS video transport controls.
enum InlineVideoControlsPolicy {
  /// Idle delay before revealed inline HLS controls auto-hide during active playback,
  /// matching `FullscreenVideoPlayerView`.
  static let autoHideDelay: Duration = .seconds(3)

  /// Returns `true` when the frosted transport capsule, bottom scrim, and scrub thumb
  /// should be shown over the inline HLS video frame.
  static func shouldRevealControls(
    showControls: Bool,
    isPlaying: Bool,
    isScrubbing: Bool,
    voiceOverEnabled: Bool
  ) -> Bool {
    showControls || !isPlaying || isScrubbing || voiceOverEnabled
  }

  /// Returns `true` when a cancelable auto-hide countdown should run.
  static func shouldScheduleAutoHide(
    showControls: Bool,
    isPlaying: Bool,
    isScrubbing: Bool,
    voiceOverEnabled: Bool,
    isFullscreen: Bool
  ) -> Bool {
    showControls && isPlaying && !isScrubbing && !voiceOverEnabled && !isFullscreen
  }

  /// Returns `true` when the centered 52pt glass play overlay should render over an unloaded video.
  /// Gated on `!hasPlayer` so a prepared paused HLS video never shows both the centered overlay
  /// and the transport bar play button simultaneously.
  static func shouldShowCenteredPlayOverlay(
    hasPlayer: Bool,
    isPlaying: Bool,
    autoplayVideos: Bool,
    loadFailed: Bool,
    isGif: Bool
  ) -> Bool {
    !hasPlayer && !isPlaying && !autoplayVideos && !loadFailed && !isGif
  }
}

/// Cancelable main-actor timer that hides revealed inline HLS video controls after an idle interval.
@MainActor
final class InlineVideoControlsAutoHideTimer {
  private var pendingTask: Task<Void, Never>?

  func schedule(
    after delay: Duration = InlineVideoControlsPolicy.autoHideDelay,
    onFire: @escaping @MainActor () -> Void
  ) {
    cancel()
    pendingTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: delay)
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      self.pendingTask = nil
      onFire()
    }
  }

  func cancel() {
    pendingTask?.cancel()
    pendingTask = nil
  }
}
