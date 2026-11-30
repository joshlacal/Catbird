//
//  VideoAssetManager.swift
//  Catbird
//
//  Created by Josh LaCalamito on 10/24/24.
//

import AVKit
import Foundation
import Observation
import os.log
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Shares immutable assets across posts while keeping each player's playback state independent.
@MainActor
final class VideoAssetManager {
  static let shared = VideoAssetManager()

  private struct PendingLoad {
    let id = UUID()
    let task: Task<AVURLAsset, Error>
  }

  private let assetCache = NSCache<NSURL, AVURLAsset>()
  private var pendingLoads: [URL: PendingLoad] = [:]
  private let prewarmedPlayers = NSCache<NSURL, AVPlayer>()

  private static let silentAudioMix: AVAudioMix = {
    let mix = AVMutableAudioMix()
    mix.inputParameters = []
    return mix
  }()



  init() {
    setupCache()
    AudioSessionManager.shared.configureForSilentPlayback()

    #if os(iOS)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleMemoryWarning(_:)),
      name: UIApplication.didReceiveMemoryWarningNotification,
      object: nil
    )
    #endif
  }

  func prepareAsset(for model: VideoModel) async throws -> AVURLAsset {
    let asset = try await asset(for: model.url)
    switch model.type {
    case .tenorGif, .giphyGif:
      guard try await asset.load(.isPlayable) else { throw VideoError.notPlayable }
    case .hlsStream, .bskyGif:
      break
    }
    return asset
  }

  private func asset(for url: URL) async throws -> AVURLAsset {
    let key = url as NSURL
    if let cached = assetCache.object(forKey: key) { return cached }
    if let pending = pendingLoads[url] { return try await pending.task.value }

    let pending = PendingLoad(task: Task { try await Self.loadAsset(for: url) })
    pendingLoads[url] = pending
    defer {
      if pendingLoads[url]?.id == pending.id { pendingLoads[url] = nil }
    }
    let asset = try await pending.task.value
    if pendingLoads[url]?.id == pending.id { assetCache.setObject(asset, forKey: key) }
    return asset
  }

  private nonisolated static func loadAsset(for url: URL) async throws -> AVURLAsset {
    let asset = AVURLAsset(url: url, options: [
      AVURLAssetPreferPreciseDurationAndTimingKey: false,
      AVURLAssetAllowsCellularAccessKey: true,
      AVURLAssetAllowsConstrainedNetworkAccessKey: true,
      AVURLAssetAllowsExpensiveNetworkAccessKey: true,
    ])
    try await withTimeout(seconds: 15) {
      _ = try await asset.load(.isPlayable, .duration)
    }
    return asset
  }

  func preparePlayer(for model: VideoModel) async throws -> AVPlayer {
    switch model.type {
    case .hlsStream, .bskyGif:
      let key = model.url as NSURL
      if let warm = prewarmedPlayers.object(forKey: key) {
        prewarmedPlayers.removeObject(forKey: key)
        if warm.currentItem != nil && warm.status != .failed { return warm }
      }
      return makeHLSPlayer(asset: try await prepareAsset(for: model))
    case .tenorGif, .giphyGif:
      return makeGifPlayer(asset: try await prepareAsset(for: model))
    }
  }

  /// Feed prefetchers request HLS streams. Coalesce the load and create at most one spare player per URL.
  func prewarm(_ model: VideoModel) async {
    guard case .hlsStream = model.type else { return }
    let key = model.url as NSURL
    guard !VideoCoordinator.shared.isFastScrolling, prewarmedPlayers.object(forKey: key) == nil,
          let asset = try? await prepareAsset(for: model),
          !Task.isCancelled, !VideoCoordinator.shared.isFastScrolling,
          prewarmedPlayers.object(forKey: key) == nil else { return }
    prewarmedPlayers.setObject(makeHLSPlayer(asset: asset), forKey: key)
  }

  @MainActor
  private func makeHLSPlayer(asset: AVURLAsset) -> AVPlayer {
    let playerItem = AVPlayerItem(asset: asset)
    playerItem.preferredForwardBufferDuration = 2.0
    playerItem.preferredPeakBitRate = 1_200_000
    #if os(iOS)
    playerItem.preferredMaximumResolution = CGSize(width: 960, height: 540)
    #endif
    playerItem.audioMix = Self.silentAudioMix

    let player = AVPlayer(playerItem: playerItem)
    player.automaticallyWaitsToMinimizeStalling = false
    player.volume = 0
    player.isMuted = true
    player.actionAtItemEnd = .none
    player.preventsDisplaySleepDuringVideoPlayback = false
    return player
  }

  @MainActor
  private func makeGifPlayer(asset: AVURLAsset) -> AVPlayer {
    let playerItem = AVPlayerItem(asset: asset)
    playerItem.preferredForwardBufferDuration = 1.0
    playerItem.canUseNetworkResourcesForLiveStreamingWhilePaused = false
    playerItem.seekingWaitsForVideoCompositionRendering = false
    playerItem.preferredPeakBitRate = Double.infinity
    playerItem.audioMix = Self.silentAudioMix

    let player = AVPlayer(playerItem: playerItem)
    player.volume = 0
    player.isMuted = true
    player.preventsDisplaySleepDuringVideoPlayback = false
    player.actionAtItemEnd = .none
    player.automaticallyWaitsToMinimizeStalling = true
    return player
  }

  private nonisolated static func withTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
      group.addTask {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        throw VideoError.timeout
      }
      group.addTask {
        try await operation()
      }
      do {
        let result = try await group.next()
        group.cancelAll()
        if let result {
          return result
        }
        throw VideoError.unknown
      } catch {
        group.cancelAll()
        throw error
      }
    }
  }

  private func setupCache() {
    assetCache.countLimit = 64
    prewarmedPlayers.countLimit = 3
    let memoryLimit = ProcessInfo.processInfo.physicalMemory
    let maxCacheMB = memoryLimit > 4_000_000_000 ? 200 : 120
    assetCache.totalCostLimit = maxCacheMB * 1024 * 1024
  }

  @objc func handleMemoryWarning(_ notification: Notification) {
    let coordinator = VideoCoordinator.shared
    for id in coordinator.activeVideos.keys where !coordinator.visibleVideoIDs.contains(id) {
      coordinator.forceUnregister(id)
    }
    assetCache.removeAllObjects()
    prewarmedPlayers.removeAllObjects()
    for pending in pendingLoads.values { pending.task.cancel() }
    pendingLoads.removeAll()
  }

  enum VideoError: LocalizedError {
    case timeout
    case notPlayable
    case noTracks
    case noPlayerItem
    case playerFailed
    case unknown
    case trackCreationFailed

    var errorDescription: String? {
      switch self {
      case .timeout:
        return String(localized: "Video loading timed out", comment: "Error when a video stream takes too long to load")
      case .notPlayable:
        return String(localized: "Video is not playable", comment: "Error when a video asset cannot be played")
      case .noTracks:
        return String(localized: "No playable tracks found", comment: "Error when a video asset contains no media tracks")
      case .noPlayerItem:
        return String(localized: "Unable to create player item", comment: "Error when AVPlayerItem creation fails")
      case .playerFailed:
        return String(localized: "Player initialization failed", comment: "Error when the video player fails to initialize")
      case .unknown:
        return String(localized: "An unknown error occurred", comment: "Fallback video playback error")
      case .trackCreationFailed:
        return String(localized: "Video track creation failed", comment: "Error when video track composition fails")
      }
    }
  }
}

extension DispatchQueue {
  func asyncResult<T>(execute work: @escaping () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      self.async {
        Task {
          do {
            let result = try await work()
            continuation.resume(returning: result)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    }
  }
}
