import AVFoundation
import CatbirdMLSCore
import OSLog
import Petrel
import PetrelCatbird

private let voiceLoaderLogger = Logger(subsystem: "blue.catbird", category: "VoicePlayer")

enum VoiceMessageAudioLoadOutcome {
  case loaded(AVAudioPlayer)
  case cancelled
  case failed(String)
}

enum VoiceMessageAudioLoader {
  @MainActor
  static func loadPlayer(
    audioData: AudioEmbedData,
    conversationID: String?,
    appState: AppState
  ) async -> VoiceMessageAudioLoadOutcome {
    let encryptedResult = await fetchEncryptedAudio(
      audioData: audioData,
      conversationID: conversationID,
      appState: appState
    )
    let encryptedData: Data
    switch encryptedResult {
    case .success(let data):
      encryptedData = data
    case .cancelled:
      return .cancelled
    case .failed(let message):
      return .failed(message)
    }

    let decryptedResult = await decryptAudio(encryptedData, audioData: audioData)
    let decryptedData: Data
    switch decryptedResult {
    case .success(let data):
      decryptedData = data
    case .cancelled:
      return .cancelled
    case .failed(let message):
      return .failed(message)
    }

    do {
      let player = try await buildAudioPlayer(from: decryptedData, audioData: audioData)
      return .loaded(player)
    } catch {
      voiceLoaderLogger.error("[play] AVAudioPlayer init failed: \(error)")
      return failedOutcome(
        for: error,
        action: String(
          localized: "play this voice message",
          comment: "Action phrase when playing a voice message fails"
        )
      )
    }
  }

  private enum DataStepOutcome {
    case success(Data)
    case cancelled
    case failed(String)
  }

  @MainActor
  private static func fetchEncryptedAudio(
    audioData: AudioEmbedData,
    conversationID: String?,
    appState: AppState
  ) async -> DataStepOutcome {
    voiceLoaderLogger.info("[play] fetching space blob \(audioData.blobId)")
    do {
      let fetchResult = try await MLSSpaceBlobLocator.fetchEncryptedBlob(
        blobId: audioData.blobId,
        using: appState.client,
        actorDeviceId: appState.resolvedMLSDeviceID(),
        coordinator: appState.mlsCoordinator,
        conversationID: conversationID,
        environment: MLSSpaceBlobLocator.mlsEnvironment(for: appState.userDID)
      )
      guard !Task.isCancelled else { return .cancelled }
      guard (200..<300).contains(fetchResult.responseCode), let data = fetchResult.data else {
        voiceLoaderLogger.error("[play] blob fetch failed: HTTP \(fetchResult.responseCode)")
        return .failed(
          String(
            localized: "Couldn’t load audio (HTTP \(fetchResult.responseCode))",
            comment:
              "Error when fetching an encrypted voice message fails. %lld is the HTTP status code."
          )
        )
      }
      voiceLoaderLogger.info("[play] blob fetched: \(data.count) bytes")
      return .success(data)
    } catch is CancellationError {
      return .cancelled
    } catch {
      guard !Task.isCancelled else { return .cancelled }
      voiceLoaderLogger.error(
        "[play] blob fetch failed: \(error.localizedDescription, privacy: .public)"
      )
      return failedStep(
        for: error,
        action: String(
          localized: "load this voice message",
          comment: "Action phrase when downloading an encrypted voice message fails"
        )
      )
    }
  }

  private static func decryptAudio(
    _ encryptedData: Data,
    audioData: AudioEmbedData
  ) async -> DataStepOutcome {
    voiceLoaderLogger.info(
      "[play] decrypt: key=\(audioData.key.count)B iv=\(audioData.iv.count)B sha256=\(audioData.sha256.prefix(16))..."
    )
    do {
      let decrypted = try await BlobCrypto.decryptAsync(
        ciphertext: encryptedData,
        key: audioData.key,
        iv: audioData.iv,
        expectedSHA256: audioData.sha256
      )
      guard !Task.isCancelled else { return .cancelled }
      voiceLoaderLogger.info("[play] decrypted: \(decrypted.count) bytes")
      return .success(decrypted)
    } catch is CancellationError {
      return .cancelled
    } catch {
      voiceLoaderLogger.error("[play] decrypt failed: \(error)")
      return failedStep(
        for: error,
        action: String(
          localized: "verify this voice message",
          comment: "Action phrase when decrypting a voice message fails"
        )
      )
    }
  }

  private static func failedOutcome(for error: Error, action: String) -> VoiceMessageAudioLoadOutcome {
    guard let message = UserFacingError.message(for: error, action: action) else {
      return .cancelled
    }
    return .failed(message)
  }

  private static func failedStep(for error: Error, action: String) -> DataStepOutcome {
    guard let message = UserFacingError.message(for: error, action: action) else {
      return .cancelled
    }
    return .failed(message)
  }

  private static func buildAudioPlayer(
    from decrypted: Data,
    audioData: AudioEmbedData
  ) async throws -> AVAudioPlayer {
    let lowerMime = audioData.contentType.lowercased()
    let isOggOpus =
      lowerMime.contains("opus")
      || lowerMime.contains("ogg")
      || decrypted.starts(with: Data("OggS".utf8))
    let playableData =
      isOggOpus
      ? try await MLSClientCoordinator.decodeOpusToWav(opusData: decrypted)
      : decrypted

    if let initialized = try? AVAudioPlayer(data: playableData) {
      return initialized
    }
    if !isOggOpus {
      let wavFallback = try await MLSClientCoordinator.decodeOpusToWav(opusData: decrypted)
      return try AVAudioPlayer(data: wavFallback)
    }
    return try AVAudioPlayer(data: playableData)
  }
}
