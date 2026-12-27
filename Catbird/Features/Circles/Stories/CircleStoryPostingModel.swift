import Foundation
import Observation
import Petrel

/// Posting one picture. The editor's cover stays up until `.posted`, so a
/// failure loses no work.
@MainActor
@Observable
final class CircleStoryPostingModel {
  enum State: Equatable {
    case idle
    case posting
    /// Waiting for `resolve(postWithoutThem:)`.
    case confirming(CircleStoryExclusions)
    case posted
    case failed(String)
  }

  private(set) var state: State = .idle
  private struct Unconfirmed {
    let story: ATProtocolURI
    let space: SpaceRef
    let jpeg: Data
    let alt: String?
  }

  /// False when trying again could post the same picture twice.
  private(set) var canRetry = true

  @ObservationIgnored private let service: CircleStoryService
  @ObservationIgnored private var decision: CheckedContinuation<Bool, Never>?
  @ObservationIgnored private var task: Task<Void, Never>?
  /// A write that may have landed. Settled before anything else is posted.
  @ObservationIgnored private var unconfirmed: Unconfirmed?

  init(service: CircleStoryService) {
    self.service = service
  }

  var isBusy: Bool {
    switch state {
    case .posting, .confirming, .posted: true
    case .idle, .failed: false
    }
  }

  /// Ignored while a post is under way or done.
  func post(jpeg: Data, width: Int, height: Int, alt: String? = nil, to circle: CircleSummary) {
    guard !isBusy else { return }
    state = .posting
    let normalizedAlt = Self.normalizedAlt(alt)
    let ask: @Sendable (CircleStoryExclusions) async -> Bool = { [weak self] exclusions in
      await self?.confirm(exclusions) ?? false
    }
    let remember: @Sendable (ATProtocolURI) async -> Void = { [weak self] story in
      await self?.remember(story, in: circle.uri, jpeg: jpeg, alt: normalizedAlt)
    }
    let token = service.currentGeneration
    task = Task { [service] in
      do {
        if let earlier = unconfirmed {
          guard let posted = try await service.settle(unconfirmed: earlier.story, in: earlier.space) else {
            throw CircleStoryError.postUnconfirmed
          }
          unconfirmed = nil
          if posted {
            let isSameSubmission = jpeg == earlier.jpeg && normalizedAlt == earlier.alt
            if isSameSubmission { state = .posted }
            await show(earlier.story, since: token)
            if !isSameSubmission { reportEarlierPosted() }
            return
          }
        }
        let result = try await service.post(
          jpeg: jpeg, width: width, height: height, alt: normalizedAlt, to: circle, confirm: ask, unconfirmed: remember)
        switch result {
        case .posted(let story):
          state = .posted
          await show(story, since: token)
        case .cancelled:
          state = .idle
        }
      } catch is CancellationError {
        state = .idle
      } catch {
        canRetry = error as? CircleStoryError != .postUnconfirmed
        state = .failed(
          CircleStoryError.message(for: error, action: String(localized: "post your story")))
      }
    }
  }

  /// Back to the editor, with the picture still there.
  func dismissFailure() {
    if case .failed = state { state = .idle }
  }

  func resolve(postWithoutThem: Bool) {
    guard let decision else { return }
    self.decision = nil
    state = .posting
    decision.resume(returning: postWithoutThem)
  }

  /// The editor was closed.
  func cancel() {
    resolve(postWithoutThem: false)
    task?.cancel()
  }

  // periphery:ignore - for tests: returns once the current post has finished.
  func settle() async {
    await task?.value
  }

  /// The search for a story that is not listed yet outlives the editor.
  private func show(_ story: ATProtocolURI, since token: UInt64) async {
    guard service.currentGeneration == token else { return }
    _ = try? await service.refresh()
    Task { [service] in await service.lookFor(story, since: token) }
  }

  /// What landed is not the picture now in the editor, which was not sent.
  private func reportEarlierPosted() {
    canRetry = true
    state = .failed(
      String(
        localized: "Your earlier picture was posted; this change was not.",
        comment: "Shown when an edited story picture was not sent because the one before the edit had been posted."))
  }

  private func remember(_ story: ATProtocolURI, in space: SpaceRef, jpeg: Data, alt: String?) {
    unconfirmed = Unconfirmed(story: story, space: space, jpeg: jpeg, alt: alt)
  }

  private static func normalizedAlt(_ alt: String?) -> String? {
    guard let trimmed = alt?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private func confirm(_ exclusions: CircleStoryExclusions) async -> Bool {
    guard !Task.isCancelled else { return false }
    return await withCheckedContinuation { continuation in
      decision = continuation
      state = .confirming(exclusions)
    }
  }
}
