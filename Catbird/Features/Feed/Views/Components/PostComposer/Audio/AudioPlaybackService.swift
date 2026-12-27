//
//  AudioPlaybackService.swift
//  Catbird
//
//  Playback service for Post Composer audio preview with pause, resume, and seeking.
//

import AVFoundation
import Foundation
import OSLog
import Observation

private let playbackLogger = Logger(subsystem: "blue.catbird", category: "ComposerAudioPlayback")

@MainActor
protocol ComposerAudioPreviewPlayer: AnyObject {
  var delegate: (any AVAudioPlayerDelegate)? { get set }
  var currentTime: TimeInterval { get set }
  var duration: TimeInterval { get }
  @discardableResult func prepareToPlay() -> Bool
  func play() -> Bool
  func pause()
  func stop()
}

extension AVAudioPlayer: ComposerAudioPreviewPlayer {}

@MainActor @Observable
final class AudioPlaybackService: NSObject, AVAudioPlayerDelegate {
  private var audioPlayer: (any ComposerAudioPreviewPlayer)?
  private var progressTimer: Timer?
  private let audioSession: any ImmediatePlaybackAudioSession
  private let makePlayer: (URL) throws -> any ComposerAudioPreviewPlayer
  private var playbackOwner: UUID?

  var isPlaying = false
  var progress: TimeInterval = 0.0
  var duration: TimeInterval = 0.0

  var hasLoadedAudio: Bool {
    audioPlayer != nil
  }

  init(
    audioSession: any ImmediatePlaybackAudioSession = AudioSessionManager.shared,
    makePlayer: @escaping (URL) throws -> any ComposerAudioPreviewPlayer = {
      try AVAudioPlayer(contentsOf: $0)
    }
  ) {
    self.audioSession = audioSession
    self.makePlayer = makePlayer
    super.init()
  }

  func play(url: URL, from startTime: TimeInterval? = nil) throws {
    stop()

    let owner = UUID()
    do {
      try audioSession.acquireImmediatePlayback(owner: owner)
      playbackOwner = owner
      let player = try makePlayer(url)
      audioPlayer = player
      player.delegate = self
      guard player.prepareToPlay() else { throw AudioPlaybackError.playbackFailed }
      guard !Task.isCancelled, playbackOwner == owner else { throw CancellationError() }

      let playerDuration = finiteNonNegative(player.duration)
      duration = playerDuration

      if let startTime {
        let clamped = clampTime(startTime, upperBound: playerDuration)
        player.currentTime = clamped
        progress = clamped
      } else {
        progress = clampTime(player.currentTime, upperBound: playerDuration)
      }

      guard player.play() else { throw AudioPlaybackError.playbackFailed }
      isPlaying = true
      startProgressTimer(for: owner)
    } catch {
      if playbackOwner == owner { stop() }
      throw error
    }
  }

  func pause() {
    guard isPlaying, let player = audioPlayer else { return }
    player.pause()
    progressTimer?.invalidate()
    progressTimer = nil
    let bound = effectiveDuration(for: player, fallback: nil)
    progress = clampTime(player.currentTime, upperBound: bound)
    isPlaying = false
  }

  func resume() throws {
    guard !isPlaying else { return }
    guard let player = audioPlayer else {
      throw AudioPlaybackError.playbackFailed
    }

    let owner: UUID
    if let existingOwner = playbackOwner {
      owner = existingOwner
    } else {
      let newOwner = UUID()
      try audioSession.acquireImmediatePlayback(owner: newOwner)
      playbackOwner = newOwner
      owner = newOwner
    }

    let bound = effectiveDuration(for: player, fallback: nil)
    let clamped = clampTime(progress, upperBound: bound)
    player.currentTime = clamped
    progress = clamped

    guard player.play() else {
      stop()
      throw AudioPlaybackError.playbackFailed
    }

    isPlaying = true
    startProgressTimer(for: owner)
  }

  func seek(to time: TimeInterval, duration fallbackDuration: TimeInterval? = nil) {
    let bound = effectiveDuration(for: audioPlayer, fallback: fallbackDuration)
    let clamped = clampTime(time, upperBound: bound)
    progress = clamped
    audioPlayer?.currentTime = clamped
  }

  func stop() {
    audioPlayer?.stop()
    audioPlayer = nil
    isPlaying = false
    progressTimer?.invalidate()
    progressTimer = nil
    progress = 0.0
    duration = 0.0

    if let owner = playbackOwner {
      playbackOwner = nil
      audioSession.releaseVideoPlayback(owner: owner)
    }
  }

  // MARK: - AVAudioPlayerDelegate

  func retirePlayback(_ player: any ComposerAudioPreviewPlayer) {
    guard audioPlayer === player else { return }
    stop()
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in
      self.retirePlayback(player)
    }
  }

  nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    Task { @MainActor in
      self.retirePlayback(player)
      if let error {
        playbackLogger.debug("Audio playback decode error: \(error)")
      }
    }
  }

  isolated deinit {
    audioPlayer?.stop()
    progressTimer?.invalidate()
    if let owner = playbackOwner {
      audioSession.releaseVideoPlayback(owner: owner)
    }
  }

  // MARK: - Private Helpers

  private func startProgressTimer(for owner: UUID) {
    progressTimer?.invalidate()
    progressTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.playbackOwner == owner, let player = self.audioPlayer else { return }
        let bound = self.effectiveDuration(for: player, fallback: nil)
        self.progress = self.clampTime(player.currentTime, upperBound: bound)
      }
    }
  }

  private func effectiveDuration(
    for player: (any ComposerAudioPreviewPlayer)?,
    fallback: TimeInterval?
  ) -> TimeInterval {
    if let player, player.duration.isFinite, player.duration > 0 {
      return player.duration
    }
    if duration.isFinite, duration > 0 {
      return duration
    }
    if let fallback, fallback.isFinite, fallback > 0 {
      return fallback
    }
    return 0
  }

  private func finiteNonNegative(_ value: TimeInterval) -> TimeInterval {
    value.isFinite ? max(0, value) : 0
  }

  private func clampTime(_ time: TimeInterval, upperBound: TimeInterval) -> TimeInterval {
    guard time.isFinite else { return 0 }
    let safeUpper = finiteNonNegative(upperBound)
    if safeUpper > 0 {
      return min(max(0, time), safeUpper)
    }
    return max(0, time)
  }
}

// MARK: - Audio Playback Errors

enum AudioPlaybackError: LocalizedError {
  case playbackFailed

  var errorDescription: String? {
    switch self {
    case .playbackFailed:
      return String(
        localized: "Failed to start audio playback",
        comment: "Error message when audio preview playback fails to start"
      )
    }
  }
}

/// Owns one activation attempt for the composer recording sheet, including its teardown.
@MainActor
@Observable
final class ComposerRecordingStart {
  private(set) var isPending = false
  private(set) var isPresented = false
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var cancelOperation: (@MainActor () -> Void)?
  @ObservationIgnored private var requestID: UUID?

  func activate() { isPresented = true }

  @discardableResult
  func start(
    operation: @escaping @MainActor () async throws -> Bool,
    cancel: @escaping @MainActor () -> Void,
    onStarted: @escaping @MainActor () -> Void,
    onFailure: @escaping @MainActor () -> Void
  ) -> Bool {
    guard isPresented, task == nil else { return false }
    let request = UUID()
    requestID = request
    isPending = true
    cancelOperation = cancel
    task = Task { @MainActor in
      defer {
        isPending = false
        cancelOperation = nil
        requestID = nil
        task = nil
      }
      guard requestID == request, isPresented, !Task.isCancelled else { return }
      do {
        let started = try await operation()
        guard requestID == request, !Task.isCancelled, isPresented else {
          cancel()
          return
        }
        if started { onStarted() } else { onFailure() }
      } catch {
        cancel()
        guard requestID == request, !Task.isCancelled, isPresented else { return }
        onFailure()
      }
    }
    return true
  }

  func cancelPendingStart() {
    requestID = nil
    task?.cancel()
    cancelOperation?()
    // Keep the attempt occupied until its suspension returns and cleanup ends.
  }

  func invalidate() {
    isPresented = false
    cancelPendingStart()
  }
}
