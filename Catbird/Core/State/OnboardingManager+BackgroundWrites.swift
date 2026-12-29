import Foundation
import Petrel

struct OnboardingBackgroundCommitRequest: Sendable {
  let userDID: String
  let followChunks: [[String]]
  let pinnedFeedURIs: [String]
  let atProtoClient: ATProtoClient?
  let feedLibraryActions: FeedLibraryActions?
  let customBatchExecutor: (@Sendable ([String], String) async throws -> Void)?
  let customFeedPinExecutor: (@Sendable (String) async throws -> Void)?
  let isRetry: Bool
}

struct OnboardingBackgroundWriteOutcome: Sendable {
  var failedFollowDIDs: [String] = []
  var failedPinnedFeedURIs: [String] = []
  var anyFollowChunkSucceeded = false
}

extension OnboardingManager {
  nonisolated static func executeBackgroundWrites(
    _ request: OnboardingBackgroundCommitRequest
  ) async -> OnboardingBackgroundWriteOutcome {
    var outcome = OnboardingBackgroundWriteOutcome()
    var signaledInitialSuccess = false

    for (index, chunk) in request.followChunks.enumerated() {
      guard !Task.isCancelled else { return outcome }
      let succeeded = await applyFollowChunkWithRetry(
        dids: chunk,
        userDID: request.userDID,
        client: request.atProtoClient,
        customBatchExecutor: request.customBatchExecutor
      )
      guard !Task.isCancelled else { return outcome }
      if succeeded {
        outcome.anyFollowChunkSucceeded = true
        if index == 0 {
          signaledInitialSuccess = true
          await MainActor.run {
            OnboardingHaptics.success()
            NotificationCenter.default.post(name: .onboardingFirstFollowBatchApplied, object: request.userDID)
          }
        }
      } else {
        outcome.failedFollowDIDs.append(contentsOf: chunk)
      }
    }

    if !request.pinnedFeedURIs.isEmpty {
      guard !Task.isCancelled else { return outcome }
      outcome.failedPinnedFeedURIs = await pinFeedURIs(
        request.pinnedFeedURIs,
        feedLibraryActions: request.feedLibraryActions,
        customFeedPinExecutor: request.customFeedPinExecutor
      )
    }

    await emitFeedOnlySuccessIfNeeded(
      signaledInitialSuccess: signaledInitialSuccess,
      request: request,
      outcome: outcome
    )
    return outcome
  }

  private nonisolated static func emitFeedOnlySuccessIfNeeded(
    signaledInitialSuccess: Bool,
    request: OnboardingBackgroundCommitRequest,
    outcome: OnboardingBackgroundWriteOutcome
  ) async {
    let shouldEmit =
      !signaledInitialSuccess
      && request.followChunks.isEmpty
      && !request.pinnedFeedURIs.isEmpty
      && outcome.failedPinnedFeedURIs.isEmpty
      && !Task.isCancelled
    if shouldEmit {
      await MainActor.run { OnboardingHaptics.success() }
    }
  }

  private nonisolated static func pinFeedURIs(
    _ uriStrings: [String],
    feedLibraryActions: FeedLibraryActions?,
    customFeedPinExecutor: (@Sendable (String) async throws -> Void)?
  ) async -> [String] {
    var seen = Set<String>()
    let parsedFeedURIs: [ATProtocolURI] = uriStrings.compactMap { uriString in
      guard let uri = try? ATProtocolURI(uriString: uriString) else { return nil }
      guard seen.insert(uri.uriString()).inserted else { return nil }
      return uri
    }
    guard !parsedFeedURIs.isEmpty else { return [] }

    if let customFeedPinExecutor {
      var failed: [String] = []
      for uri in parsedFeedURIs {
        guard !Task.isCancelled else { return failed }
        let canonical = uri.uriString()
        do {
          try await customFeedPinExecutor(canonical)
        } catch {
          failed.append(canonical)
        }
      }
      return failed
    }

    guard let feedLibraryActions else { return [] }
    do {
      _ = try await feedLibraryActions.add(parsedFeedURIs, to: .pinned)
      return []
    } catch {
      return parsedFeedURIs.map { $0.uriString() }
    }
  }

  @discardableResult
  nonisolated static func applyFollowChunkWithRetry(
    dids: [String],
    userDID: String,
    client: ATProtoClient?,
    customBatchExecutor: (@Sendable ([String], String) async throws -> Void)? = nil
  ) async -> Bool {
    guard !dids.isEmpty, !userDID.isEmpty else { return false }
    let bounded = Array(dids.prefix(maxFollowWriteBatchSize))

    for attempt in 0..<3 {
      guard !Task.isCancelled else { return false }
      do {
        return try await applyFollowChunkAttempt(
          bounded: bounded,
          userDID: userDID,
          client: client,
          customBatchExecutor: customBatchExecutor
        )
      } catch {
        if attempt < 2 && !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
        }
      }
    }
    return false
  }

  private nonisolated static func applyFollowChunkAttempt(
    bounded: [String],
    userDID: String,
    client: ATProtoClient?,
    customBatchExecutor: (@Sendable ([String], String) async throws -> Void)?
  ) async throws -> Bool {
    if let customBatchExecutor {
      try await customBatchExecutor(bounded, userDID)
      return true
    }
    guard let client else { return false }
    let parsedDIDs = bounded.compactMap { try? DID(didString: $0) }
    guard !parsedDIDs.isEmpty else { return false }
    _ = try await StarterPackService.shared.bulkFollow(
      client: client,
      dids: parsedDIDs,
      via: nil,
      accountDID: userDID,
      batchSize: maxFollowWriteBatchSize
    )
    return true
  }
}
