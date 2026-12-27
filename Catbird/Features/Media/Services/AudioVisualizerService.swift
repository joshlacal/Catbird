//
//  AudioVisualizerService.swift
//  Catbird
//
//  Created by Claude on 8/26/25.
//

import AVFoundation
import SwiftUI
import Synchronization
import CoreGraphics
import Observation
import os.log

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor @Observable
final class AudioVisualizerService {
  private let logger = Logger(subsystem: "blue.catbird", category: "AudioVisualizerService")
  
  // Observable properties
  var isGenerating: Bool = false
  var progress: Double = 0.0
  
  // Configuration - adaptive quality settings
  func getVideoSize(for duration: TimeInterval) -> CGSize {
    if duration > 120 { // > 2 minutes
      return CGSize(width: 960, height: 540) // Lower resolution for long recordings
    } else if duration > 60 { // > 1 minute  
      return CGSize(width: 1280, height: 720) // 720p for medium recordings
    } else {
      return CGSize(width: 1280, height: 720) // 720p for short recordings
    }
  }
  
  private func getFPS(for duration: TimeInterval) -> Int32 {
    if duration > 180 { // > 3 minutes
      return 24 // Lower FPS for very long recordings
    } else if duration > 60 { // > 1 minute
      return 30 // Standard FPS
    } else {
      return 30 // Standard FPS
    }
  }
  
  private func getBitRate(for size: CGSize, fps: Int32) -> Int {
    let pixelCount = Int(size.width * size.height)
    let baseRate = pixelCount / 1000 // Base calculation
    return max(baseRate * Int(fps) / 30, 2_000_000) // Minimum 2Mbps
  }
  
  // Video generation queue for proper threading
  private let videoQueue = DispatchQueue(label: "blue.catbird.video-generation", qos: .userInitiated)
  
  // Only previews use this cache. An export owns its avatar for its entire lifetime.
  private(set) var profileImageCache: CGImage?
  private var previewRequestID = 0

  // Memory management
  private var pixelBufferPool: CVPixelBufferPool?
  
  // Retry configuration
  private let maxRetryAttempts = 3
  private let baseRetryDelay: TimeInterval = 1.0 // seconds
  
  // MARK: - Retry Logic
  
  /// Executes a task with exponential backoff retry logic
  private func withRetry<T>(
    operation: @MainActor () async throws -> T,
    context: String
  ) async throws -> T {
    var lastError: Error?
    
    for attempt in 1...maxRetryAttempts {
      do {
        try Task.checkCancellation()
        logger.debug("\(context) - Attempt \(attempt)/\(self.maxRetryAttempts)")
        
        // Check system resources before attempting
        try checkSystemResources()
        
        let result = try await operation()
        
        if attempt > 1 {
          logger.debug("\(context) - Succeeded on attempt \(attempt)")
        }
        
        return result
        
      } catch let error {
        try Task.checkCancellation()
        lastError = error
        logger.debug("\(context) - Attempt \(attempt) failed: \(error)")
        
        // Check if error is retryable
        if let visualizerError = error as? VisualizerError, !visualizerError.isRetryable {
          logger.debug("\(context) - Non-retryable error, aborting: \(visualizerError)")
          throw error
        }
        
        // If this was the last attempt, throw the error
        if attempt == maxRetryAttempts {
          logger.error("\(context) - All retry attempts failed")
          throw VisualizerError.maxRetriesExceeded(attempts: attempt)
        }
        
        // Calculate exponential backoff delay
        let delay = baseRetryDelay * pow(2.0, Double(attempt - 1))
        logger.debug("\(context) - Retrying in \(delay)s...")
        
        // Wait before retrying
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        
        // Clean up resources between attempts
        await cleanupResourcesForRetry()
      }
    }
    
    // This should never be reached, but satisfy the compiler
    throw lastError ?? VisualizerError.maxRetriesExceeded(attempts: maxRetryAttempts)
  }
  
  /// Checks system resources before attempting video generation
  private func checkSystemResources() throws {
    // Check available disk space
    if let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
      do {
        let resourceValues = try documentsPath.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let availableCapacity = resourceValues.volumeAvailableCapacity {
          // Require at least 100MB free space for video generation
          let requiredSpace: Int64 = 100 * 1024 * 1024
          if availableCapacity < requiredSpace {
            throw VisualizerError.diskSpaceInsufficient
          }
        }
      } catch {
        logger.debug("Could not check disk space: \(error)")
      }
    }
    
    // Check memory pressure (iOS specific)
    #if os(iOS)
      var memoryInfo = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    
    let result = withUnsafeMutablePointer(to: &memoryInfo) {
      $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    
    if result == KERN_SUCCESS {
      // More conservative memory limits for video generation
      let memoryUsage = memoryInfo.resident_size
      let memoryUsageMB = memoryUsage / (1024 * 1024)
      
      // For 720p video generation, be more conservative with memory limits
      let memoryLimit: UInt64 = 600 * 1024 * 1024 // 600MB limit
      
      if memoryUsage > memoryLimit {
        logger.debug("Memory pressure detected: \(memoryUsageMB)MB in use (limit: \(memoryLimit / (1024 * 1024))MB)")
        throw VisualizerError.memoryPressure
      }
      
      // Log memory usage for monitoring
      logger.debug("Current memory usage: \(memoryUsageMB)MB")
    }
    #endif
  }

  /// Returns current resident memory usage in MB (best-effort on iOS)
  private func currentMemoryUsageMB() -> UInt64? {
    #if os(iOS)
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    if kr == KERN_SUCCESS {
      return info.resident_size / (1024 * 1024)
    }
    #endif
    return nil
  }
  
  /// Cleans up resources between retry attempts
  private func cleanupResourcesForRetry() async {
    // Force garbage collection
    autoreleasepool { }
    
    // Small delay to let system recover
    try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds
  }
  
  // MARK: - Profile Image Loading

  /// Loads the photo in the middle of the video, for a preview of its frames.
  func loadAvatar(from address: String?) async {
    await self.loadAvatar(from: address, using: self.loadImageFromURL)
  }

  func loadAvatar(from address: String?, using load: @MainActor (String) async -> CGImage?) async {
    guard !Task.isCancelled else { return }
    self.previewRequestID += 1
    let requestID = self.previewRequestID
    self.profileImageCache = nil
    guard let address else { return }
    let image = await load(address)
    guard !Task.isCancelled, self.previewRequestID == requestID else { return }
    self.profileImageCache = image
  }

  private func loadImageFromURL(_ urlString: String) async -> CGImage? {
    guard let url = URL(string: urlString) else { return nil }
    do {
      let (data, response) = try await URLSession.shared.data(from: url)
      guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
      return self.createCGImage(from: data)
    } catch {
      // A failed avatar request falls back to the placeholder.
      return nil
    }
  }

  private func createCGImage(from data: Data) -> CGImage? {
    #if os(iOS)
    guard let uiImage = UIImage(data: data) else { return nil }
    return uiImage.cgImage
    #elseif os(macOS)
    guard let nsImage = NSImage(data: data) else { return nil }
    
    // Convert NSImage to CGImage
    guard let imageData = nsImage.tiffRepresentation,
          let imageRep = NSBitmapImageRep(data: imageData) else {
      return nil
    }
    
    return imageRep.cgImage
    #endif
  }
  
  // MARK: - Video Generation
  
  /// Generates a video from an audio recording with waveform visualization
  func generateVisualizerVideo(
    audioURL: URL,
    profileImage _: Image?,
    username: String,
    accentColor: Color,
    duration: TimeInterval,
    avatarURL: String? = nil,
    showProfileOverlay: Bool = true,
    foregroundColor: Color = .white
  ) async throws -> URL {
    
    // Safety check: limit duration to prevent excessive processing
    let maxDuration: TimeInterval = 300 // 5 minutes maximum
    let clampedDuration = min(duration, maxDuration)
    
    if duration > maxDuration {
      logger.debug("Duration clamped from \(duration)s to \(clampedDuration)s for performance")
    }
    
    let style = AudioVisualizerExportStyle(
      username: username, accentColor: accentColor, foregroundColor: foregroundColor,
      showProfileOverlay: showProfileOverlay, avatarURL: avatarURL
    )

    isGenerating = true
    progress = 0.0
    defer {
      isGenerating = false
      progress = 0.0
    }
    
    // Add overall timeout to prevent hanging
    let timeoutTask = Task {
      try await Task.sleep(nanoseconds: 60_000_000_000) // 60 seconds timeout
      throw VisualizerError.generationTimeout
    }
    defer { timeoutTask.cancel() }
    
    return try await withTaskCancellationHandler(
      operation: {
        try await self.withRetry(
          operation: {
            try await self.performVideoGeneration(
              audioURL: audioURL,
              style: style,
              duration: clampedDuration
            )
          },
          context: "Video Generation"
        )
      },
      onCancel: {
        timeoutTask.cancel()
      })
  }

  private func performVideoGeneration(
    audioURL: URL,
    style: AudioVisualizerExportStyle,
    duration: TimeInterval
  ) async throws -> URL {
    
    let startTime = Date()
    
    // Step 1: Analyze audio waveform (15% progress)
    logger.debug("Starting audio analysis for duration: \(duration)s")
    let analysisStart = Date()
    let waveformData: WaveformData
    do {
      waveformData = try await AudioWaveformAnalyzer().analyzeAudioFile(at: audioURL)
    } catch {
      throw VisualizerError.audioAnalysisFailed(underlying: error)
    }
    let analysisTime = Date().timeIntervalSince(analysisStart)
    logger.debug("Audio analysis completed in \(analysisTime)s, found \(waveformData.waveformPoints.count) waveform points")
    progress = 0.15
    
    // Configure adaptive quality based on duration
    let adaptiveVideoSize = getVideoSize(for: duration)
    let adaptiveFPS = getFPS(for: duration) 
    let adaptiveBitRate = getBitRate(for: adaptiveVideoSize, fps: adaptiveFPS)
    logger.debug("Adaptive quality: \(adaptiveVideoSize.width)x\(adaptiveVideoSize.height) @ \(adaptiveFPS)fps, bitrate: \(adaptiveBitRate)")
    
    // Step 1.5: Load profile image (20% progress)
    logger.debug("Loading profile image")
    let profileImageStart = Date()
    let frame = try await style.prepareFrame(
      duration: duration, waveformPoints: waveformData.waveformPoints, videoSize: adaptiveVideoSize,
      loadAvatar: self.loadImageFromURL
    )
    let profileImageTime = Date().timeIntervalSince(profileImageStart)
    logger.debug("Profile image loaded in \(profileImageTime)s")
    progress = 0.2
    
    // Step 2: Set up video writer (30% progress)
    logger.debug("Setting up video writer")
    let setupStart = Date()
    let outputURL = generateOutputURL()
    let assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    let videoInput = try setupVideoInput(size: adaptiveVideoSize, fps: adaptiveFPS, bitRate: adaptiveBitRate)
    let audioInput = try setupAudioInput()
    
    assetWriter.add(videoInput)
    assetWriter.add(audioInput)
    let setupTime = Date().timeIntervalSince(setupStart)
    logger.debug("Video writer setup completed in \(setupTime)s")
    progress = 0.3
    
    // Step 3: Create pixel buffer adaptor
    logger.debug("Creating pixel buffer adaptor")
    let adaptorStart = Date()
    let pixelBufferAdaptor = setupPixelBufferAdaptor(videoInput: videoInput, size: adaptiveVideoSize)
    let adaptorTime = Date().timeIntervalSince(adaptorStart)
    logger.debug("Pixel buffer adaptor created in \(adaptorTime)s")
    
    // Step 4: Start writing
    logger.debug("Starting asset writer session")
    let sessionStart = Date()
    guard assetWriter.startWriting() else {
      logger.error("Failed to start asset writer")
      throw VisualizerError.writerSetupFailed(underlying: assetWriter.error)
    }
    
    defer {
      if assetWriter.status == .writing { assetWriter.cancelWriting() }
    }

    assetWriter.startSession(atSourceTime: .zero)
    let sessionTime = Date().timeIntervalSince(sessionStart)
    logger.debug("Asset writer session started in \(sessionTime)s")
    progress = 0.4
    
    // Step 5: Generate video frames (40% to 80% progress)
    logger.debug("Starting video frame generation")
    let frameGenerationStart = Date()
    try await self.generateVideoFrames(pixelBufferAdaptor: pixelBufferAdaptor, frame: frame, fps: adaptiveFPS)
    try Task.checkCancellation()
    let frameGenerationTime = Date().timeIntervalSince(frameGenerationStart)
    logger.debug("Video frame generation completed in \(frameGenerationTime)s")
    progress = 0.8
    
    // Step 6: Add audio track (80% to 90% progress)
    logger.debug("Adding audio track")
    let audioStart = Date()
    try await addAudioTrack(audioInput: audioInput, audioURL: audioURL, duration: duration)
    let audioTime = Date().timeIntervalSince(audioStart)
    logger.debug("Audio track added in \(audioTime)s")
    progress = 0.9
    
    // Step 7: Finalize video (90% to 100% progress)
    logger.debug("Finalizing video")
    let finalizeStart = Date()
    videoInput.markAsFinished()
    audioInput.markAsFinished()
    
    await assetWriter.finishWriting()
    let finalizeTime = Date().timeIntervalSince(finalizeStart)
    logger.debug("Video finalized in \(finalizeTime)s")
    progress = 1.0
    
    guard assetWriter.status == .completed else {
      logger.error("Asset writer failed with status: \(assetWriter.status.rawValue)")
      if let error = assetWriter.error {
        logger.error("Asset writer error: \(error)")
      }
      throw VisualizerError.writingFailed(underlying: assetWriter.error)
    }
    
    let totalTime = Date().timeIntervalSince(startTime)
    logger.debug("Video generation completed in \(totalTime)s total: \(outputURL)")
    return outputURL
  }
  
  // MARK: - Video Writer Setup
  
  private func setupVideoInput(size: CGSize, fps: Int32, bitRate: Int) throws -> AVAssetWriterInput {
    let videoSettings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: Int(size.width),
      AVVideoHeightKey: Int(size.height),
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: bitRate,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel, // Main profile for better quality
        AVVideoMaxKeyFrameIntervalKey: fps * 2, // Keyframe every 2 seconds
        AVVideoExpectedSourceFrameRateKey: fps,
        AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC, // Better compression
        AVVideoAllowFrameReorderingKey: true // Allow B-frames for better compression
      ]
    ]
    
    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    videoInput.expectsMediaDataInRealTime = true // Important for proper flow control
    
    return videoInput
  }
  
  private func setupAudioInput() throws -> AVAssetWriterInput {
    let audioSettings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: 44100,
      AVNumberOfChannelsKey: 1,
      AVEncoderBitRateKey: 128000
    ]
    
    let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
    audioInput.expectsMediaDataInRealTime = false
    
    return audioInput
  }
  
  private func setupPixelBufferAdaptor(videoInput: AVAssetWriterInput, size: CGSize) -> AVAssetWriterInputPixelBufferAdaptor {
    let pixelBufferAttributes: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
      kCVPixelBufferWidthKey as String: Int(size.width),
      kCVPixelBufferHeightKey as String: Int(size.height),
      kCVPixelBufferCGImageCompatibilityKey as String: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
      // Backed by IOSurface to reduce copies and improve pool reuse
      kCVPixelBufferIOSurfacePropertiesKey as String: [:]
    ]
    
    return AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: videoInput,
      sourcePixelBufferAttributes: pixelBufferAttributes
    )
  }
  
  // MARK: - Frame Generation
  
  private struct FrameWriterState {
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    var index = 0
    var completed = false
  }

  private func generateVideoFrames(
    pixelBufferAdaptor: sending AVAssetWriterInputPixelBufferAdaptor,
    frame: AudioVisualizerStudioFrame,
    fps: Int32
  ) async throws {
    let totalFrames = Int(frame.spec.duration * Double(fps))
    let writer = Mutex(FrameWriterState(adaptor: pixelBufferAdaptor))
    let logger = self.logger
    if let memStart = self.currentMemoryUsageMB() {
      logger.debug("Memory at start of frame gen: \(memStart)MB")
    }

    // The adaptor and cursor belong to this export alone. AVFoundation invokes the
    // callback on videoQueue, including repeated calls as back pressure clears.
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      writer.withLock { state in
        state.adaptor.assetWriterInput.requestMediaDataWhenReady(on: self.videoQueue) {
          writer.withLock { current in
            guard !current.completed else { return }
            while current.index < totalFrames && current.adaptor.assetWriterInput.isReadyForMoreMediaData {
              let index = current.index
              let appended = autoreleasepool {
                Self.appendFrame(frame, at: index, fps: fps, to: current.adaptor)
              }
              guard appended else {
                current.completed = true
                continuation.resume(throwing: VisualizerError.frameAppendFailed(underlying: nil))
                return
              }
              current.index += 1
              if current.index % 15 == 0 || current.index == totalFrames {
                let fraction = Double(current.index) / Double(totalFrames)
                DispatchQueue.main.async {
                  self.progress = fraction
                }
              }
            }
            if current.index >= totalFrames {
              current.completed = true
              continuation.resume()
            }
          }
        }
      }
    }
  }

  private nonisolated static func appendFrame(
    _ frame: AudioVisualizerStudioFrame, at index: Int, fps: Int32, to adaptor: AVAssetWriterInputPixelBufferAdaptor
  ) -> Bool {
    guard let pool = adaptor.pixelBufferPool else { return false }
    var pixelBuffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
      let buffer = pixelBuffer,
      CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
    else { return false }
    do {
      defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
      guard let baseAddress = CVPixelBufferGetBaseAddress(buffer),
        let context = CGContext(
          data: baseAddress,
          width: CVPixelBufferGetWidth(buffer),
          height: CVPixelBufferGetHeight(buffer),
          bitsPerComponent: 8,
          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        )
      else { return false }
      #if os(iOS)
        context.translateBy(x: 0, y: CGFloat(CVPixelBufferGetHeight(buffer)))
        context.scaleBy(x: 1, y: -1)
      #endif
      context.drawText {
        frame.draw(in: context, at: Double(index) / Double(fps))
      }
    }
    return adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps))
  }

  // MARK: - Audio Track Addition
  
  private func addAudioTrack(audioInput: AVAssetWriterInput, audioURL: URL, duration: TimeInterval) async throws {
    let audioAsset = AVAsset(url: audioURL)
    
    guard let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
      throw VisualizerError.noAudioTrack
    }
    
    let audioReader = try AVAssetReader(asset: audioAsset)
    let audioReaderOutput = AVAssetReaderTrackOutput(
      track: audioTrack,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsNonInterleaved: false
      ]
    )
    
    audioReader.add(audioReaderOutput)
    audioReader.startReading()
    
    while audioReader.status == .reading {
      if let sampleBuffer = audioReaderOutput.copyNextSampleBuffer() {
        // Wait asynchronously until writer is ready, then append within an autoreleasepool (synchronous)
        while !audioInput.isReadyForMoreMediaData {
          // Back off very briefly to avoid busy-waiting and memory growth
          try await Task.sleep(nanoseconds: 5_000_000) // 5ms
        }
        autoreleasepool {
          _ = audioInput.append(sampleBuffer)
        }
      }
    }
  }
  
  // MARK: - Utility Methods
  
  private func generateOutputURL() -> URL {
    // The composer copies the finished video into its draft storage, so this render is
    // only an intermediate file: keep it out of Documents (and device backups).
    FileManager.default.temporaryDirectory
      .appendingPathComponent("audio_visualizer_\(UUID().uuidString).mp4")
  }
  
  private func createPixelBuffer(from cgImage: CGImage, adaptor: AVAssetWriterInputPixelBufferAdaptor) -> CVPixelBuffer? {
    guard let pixelBufferPool = adaptor.pixelBufferPool else { return nil }
    
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &pixelBuffer)
    
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
    
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    
    let context = CGContext(
      data: CVPixelBufferGetBaseAddress(buffer),
      width: CVPixelBufferGetWidth(buffer),
      height: CVPixelBufferGetHeight(buffer),
      bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
    )
    
    context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(CVPixelBufferGetWidth(buffer)), height: CGFloat(CVPixelBufferGetHeight(buffer))))
    
    return buffer
  }
  
  private func createPooledPixelBuffer(from cgImage: CGImage, adaptor: AVAssetWriterInputPixelBufferAdaptor) -> CVPixelBuffer? {
    guard let pixelBufferPool = adaptor.pixelBufferPool else { return nil }
    
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &pixelBuffer)
    
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
    
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    
    let context = CGContext(
      data: CVPixelBufferGetBaseAddress(buffer),
      width: CVPixelBufferGetWidth(buffer),
      height: CVPixelBufferGetHeight(buffer),
      bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
    )
    
    context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(CVPixelBufferGetWidth(buffer)), height: CGFloat(CVPixelBufferGetHeight(buffer))))
    
    return buffer
  }
}

// MARK: - Supporting Types

enum TextPosition {
  case topLeft, topRight, bottomLeft, bottomRight
}

enum VisualizerError: UserFacingLocalizedError {
  private static let logger = Logger(subsystem: "blue.catbird", category: "AudioVisualizerService")

  case writerSetupFailed(underlying: Error?)
  case writingFailed(underlying: Error?)
  case frameCreationFailed(underlying: Error?)
  case frameAppendFailed(underlying: Error?)
  case noAudioTrack
  case generationTimeout
  case audioAnalysisFailed(underlying: Error?)
  case profileImageLoadFailed(underlying: Error?)
  case diskSpaceInsufficient
  case memoryPressure
  case maxRetriesExceeded(attempts: Int)
  
  var errorDescription: String? {
    switch self {
    case .writerSetupFailed(let error):
      if let error {
        Self.logger.error("Visualizer writer setup failed: \(error.localizedDescription, privacy: .public)")
      }
      return String(
        localized: "Couldn’t prepare the video recorder. Try again.",
        comment: "Error when initializing the audio visualizer video writer fails")
    case .writingFailed(let error):
      if let error {
        Self.logger.error("Visualizer video writing failed: \(error.localizedDescription, privacy: .public)")
      }
      return String(
        localized: "Couldn’t save the visualizer video. Try again.",
        comment: "Error when writing the audio visualizer video fails")
    case .frameCreationFailed(let error):
      if let error {
        Self.logger.error("Visualizer frame creation failed: \(error.localizedDescription, privacy: .public)")
      }
      return String(
        localized: "Couldn’t render the visualizer video. Try again.",
        comment: "Error when rendering an audio visualizer video frame fails")
    case .frameAppendFailed(let error):
      if let error {
        Self.logger.error("Visualizer frame append failed: \(error.localizedDescription, privacy: .public)")
      }
      return String(
        localized: "Couldn’t finish encoding the visualizer video. Try again.",
        comment: "Error when appending a rendered frame to the audio visualizer video fails")
    case .noAudioTrack:
      return String(localized: "No audio track found in recording", comment: "Error when recorded audio file has no audio track")
    case .generationTimeout:
      return String(localized: "Video generation timed out", comment: "Error when audio visualizer video generation exceeds the time limit")
    case .audioAnalysisFailed(let error):
      if let error {
        Self.logger.error("Visualizer audio analysis failed: \(error.localizedDescription, privacy: .public)")
      }
      return String(
        localized: "Couldn’t analyze the audio waveform. Try again.", comment: "Error when waveform analysis fails")
    case .profileImageLoadFailed(let error):
      if let error {
        Self.logger.error("Visualizer profile image load failed: \(error.localizedDescription, privacy: .public)")
      }
      return String(
        localized: "Couldn’t load the profile image for the visualizer. Try again.",
        comment: "Error when loading the avatar image for the audio visualizer fails")
    case .diskSpaceInsufficient:
      return String(localized: "Insufficient disk space for video generation", comment: "Error when device does not have enough free storage to generate visualizer video")
    case .memoryPressure:
      return String(localized: "System memory pressure - please close other apps and try again", comment: "Error when device memory is too low to generate visualizer video")
    case .maxRetriesExceeded(let attempts):
      return String(localized: "Video generation failed after \(attempts) attempts", comment: "Error shown when audio visualizer video generation fails after multiple retry attempts")
    }
  }
  
  /// Whether this error type should be retried
  var isRetryable: Bool {
    switch self {
    case .writerSetupFailed, .writingFailed, .frameCreationFailed, .frameAppendFailed:
      return true
    case .audioAnalysisFailed, .profileImageLoadFailed:
      return true
    case .memoryPressure:
      return true // Can retry after memory pressure subsides
    case .noAudioTrack, .generationTimeout, .diskSpaceInsufficient, .maxRetriesExceeded:
      return false
    }
  }
}
