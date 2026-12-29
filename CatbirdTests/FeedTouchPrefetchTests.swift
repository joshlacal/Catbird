//
//  FeedTouchPrefetchTests.swift
//  CatbirdTests
//

import CoreGraphics
import Foundation
import Petrel
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Feed 60ms touch-down thread prefetch")
struct FeedTouchPrefetchTests {
  private static func makeURI(_ rkey: String) throws -> ATProtocolURI {
    try ATProtocolURI(uriString: "at://did:plc:prefetchauthor/app.bsky.feed.post/\(rkey)")
  }

  private static func makeKey(_ rkey: String, userDID: String = "did:plc:viewer1") throws -> ThreadPrefetchKey {
    ThreadPrefetchKey(
      userDID: userDID,
      uri: try makeURI(rkey),
      fetchDepth: 6,
      fetchBranchingFactor: 10,
      sort: "top"
    )
  }

  // MARK: - Stationary Dwell Controller Tests

  @Test("Stationary touch triggers prefetch once 60ms dwell elapses")
  @MainActor
  func stationaryTouchTriggersPrefetch() async throws {
    let gate = SleepGate()
    var triggered: [ATProtocolURI] = []
    let controller = FeedTouchPrefetchController(
      dwellDuration: .milliseconds(60),
      maxTranslation: 5.0,
      sleep: { duration in
        #expect(duration == .milliseconds(60))
        try await gate.wait()
      },
      onTriggerPrefetch: { triggered.append($0) }
    )

    let uri = try Self.makeURI("stationary")
    controller.touchBegan(at: CGPoint(x: 100, y: 200), uri: uri)
    #expect(controller.isArmed)

    // Small stationary jitter (<= 5pt cumulative) does not abort.
    controller.touchMoved(to: CGPoint(x: 102, y: 201))
    controller.touchMoved(to: CGPoint(x: 103, y: 202))
    #expect(controller.isArmed)
    #expect(triggered.isEmpty)

    gate.resume()
    let deadline = ContinuousClock.now + .seconds(1)
    while triggered.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }

    #expect(triggered == [uri])
    #expect(!controller.isArmed)
  }

  @Test("Touch translation exceeding 5pt aborts armed prefetch immediately")
  @MainActor
  func translationExceedingFivePointsAborts() async throws {
    let gate = SleepGate()
    var triggered: [ATProtocolURI] = []
    let controller = FeedTouchPrefetchController(
      sleep: { _ in try await gate.wait() },
      onTriggerPrefetch: { triggered.append($0) }
    )

    let uri = try Self.makeURI("drag-abort")
    controller.touchBegan(at: CGPoint(x: 50, y: 50), uri: uri)
    #expect(controller.isArmed)

    // Cumulative jitter summing > 5pt (3pt right + 3pt left = 6pt cumulative even though net is 0pt).
    controller.touchMoved(to: CGPoint(x: 53, y: 50))
    #expect(controller.isArmed)
    controller.touchMoved(to: CGPoint(x: 50, y: 50))
    #expect(!controller.isArmed)

    gate.resume()
    await Task.yield()
    await Task.yield()
    #expect(triggered.isEmpty)
  }

  @Test("Scroll dragging/decelerating aborts armed prefetch and prevents arming")
  @MainActor
  func scrollActivityAbortsAndPreventsPrefetch() async throws {
    let gate = SleepGate()
    var isScrolling = false
    var triggered: [ATProtocolURI] = []
    let controller = FeedTouchPrefetchController(
      sleep: { _ in try await gate.wait() },
      isScrollActive: { isScrolling },
      onTriggerPrefetch: { triggered.append($0) }
    )

    let uri1 = try Self.makeURI("scroll-abort-1")
    controller.touchBegan(at: CGPoint(x: 40, y: 80), uri: uri1)
    #expect(controller.isArmed)

    isScrolling = true
    controller.scrollDidStart()
    #expect(!controller.isArmed)

    // New touch while scroll view is still decelerating must not arm.
    let uri2 = try Self.makeURI("scroll-abort-2")
    controller.touchBegan(at: CGPoint(x: 40, y: 80), uri: uri2)
    #expect(!controller.isArmed)

    gate.resume()
    await Task.yield()
    await Task.yield()
    #expect(triggered.isEmpty)
  }

  @Test("Context-menu long-press activation aborts armed prefetch immediately")
  @MainActor
  func contextMenuActivationAbortsPrefetch() async throws {
    let gate = SleepGate()
    var contextMenuActive = false
    var triggered: [ATProtocolURI] = []
    let controller = FeedTouchPrefetchController(
      sleep: { _ in try await gate.wait() },
      isContextMenuActive: { contextMenuActive },
      onTriggerPrefetch: { triggered.append($0) }
    )

    let uri = try Self.makeURI("context-menu")
    controller.touchBegan(at: CGPoint(x: 20, y: 20), uri: uri)
    #expect(controller.isArmed)

    contextMenuActive = true
    controller.contextMenuDidActivate()
    #expect(!controller.isArmed)

    gate.resume()
    await Task.yield()
    await Task.yield()
    #expect(triggered.isEmpty)
  }

  @Test("Touch ending before 60ms cancels arming without dispatching prefetch")
  @MainActor
  func earlyTouchEndCancelsArming() async throws {
    let gate = SleepGate()
    var triggered: [ATProtocolURI] = []
    let controller = FeedTouchPrefetchController(
      sleep: { _ in try await gate.wait() },
      onTriggerPrefetch: { triggered.append($0) }
    )

    controller.touchBegan(at: .zero, uri: try Self.makeURI("fast-tap"))
    #expect(controller.isArmed)
    controller.touchEnded()
    #expect(!controller.isArmed)

    gate.resume()
    await Task.yield()
    await Task.yield()
    #expect(triggered.isEmpty)
  }

  // MARK: - Bounded Deduplicating ThreadPrefetchCache Tests

  @Test("Deduplicates concurrent prefetch calls and lets consumer await the exact in-flight Task")
  func deduplicatesInFlightPrefetchAndConsumesDirectly() async throws {
    let clock = ManualMonotonicClock()
    let cache = ThreadPrefetchCache(maxEntries: 8, ttl: .seconds(20), nowProvider: { clock.now })
    let key = try Self.makeKey("dedup-post")
    let requestGate = SleepGate()
    let invocations = AtomicCounter()
    let expectedOutput = AppBskyUnspeccedGetPostThreadV2.Output(thread: [], hasOtherReplies: false)

    let firstTask = cache.prefetch(for: key) {
      invocations.increment()
      try? await requestGate.wait()
      return .loaded(expectedOutput)
    }

    let secondTask = cache.prefetch(for: key) {
      invocations.increment()
      return .httpStatus(500)
    }

    // Consume while the speculative XRPC is still in-flight (simulating tap-up before server responds).
    let consumedTask = try #require(cache.consume(for: key))
    #expect(cache.consume(for: key) == nil, "Consuming a prefetched task is single-use")

    requestGate.resume()
    let firstResult = await firstTask.value
    let secondResult = await secondTask.value
    let consumedResult = await consumedTask.value

    #expect(invocations.count == 1)
    if case .loaded = firstResult, case .loaded = secondResult, case .loaded = consumedResult {
      // All three observers awaited the exact same single XRPC task.
    } else {
      Issue.record("Expected all tasks to observe the single .loaded result")
    }
  }

  @Test("Enforces bounded 8-entry LRU capacity and cancels evicted in-flight tasks")
  func enforcesEightEntryBoundedCache() async throws {
    let clock = ManualMonotonicClock()
    let cache = ThreadPrefetchCache(maxEntries: 8, ttl: .seconds(20), nowProvider: { clock.now })
    let gate = SleepGate()
    defer { gate.resume() }

    var tasks: [Task<ThreadPrefetchResult, Never>] = []
    var keys: [ThreadPrefetchKey] = []
    for index in 0..<9 {
      let key = try Self.makeKey("bounded-\(index)")
      keys.append(key)
      let task = cache.prefetch(for: key) {
        try? await gate.wait()
        return Task.isCancelled ? .cancelled : .httpStatus(200)
      }
      tasks.append(task)
    }

    #expect(cache.consume(for: keys[0]) == nil, "Oldest entry must be evicted once capacity exceeds 8")
    #expect(tasks[0].isCancelled, "Evicted in-flight prefetch task must be cancelled")
    for index in 1..<9 {
      #expect(cache.consume(for: keys[index]) == tasks[index])
      #expect(cache.consume(for: keys[index]) == nil)
    }
  }

  @Test("Expires cached prefetches after 20s monotonic TTL")
  func expiresAfterTwentySecondTTL() async throws {
    let clock = ManualMonotonicClock()
    let cache = ThreadPrefetchCache(maxEntries: 8, ttl: .seconds(20), nowProvider: { clock.now })
    let key = try Self.makeKey("ttl-post")
    let expected = AppBskyUnspeccedGetPostThreadV2.Output(thread: [], hasOtherReplies: false)

    let freshKey = try Self.makeKey("ttl-fresh")
    let freshTask = cache.prefetch(for: freshKey) { .loaded(expected) }
    _ = cache.prefetch(for: key) { .loaded(expected) }

    clock.advance(by: .milliseconds(19_900))
    #expect(cache.consume(for: freshKey) == freshTask)

    clock.advance(by: .milliseconds(100))
    #expect(cache.consume(for: key) == nil)
  }

  #if os(iOS)
    @Test("UIKit touch prefetch observer is non-interfering and hit filter excludes inner interactive controls")
    @MainActor
    func uiKitObserverIsNonInterferingAndExcludesControls() {
      let controller = FeedTouchPrefetchController(onTriggerPrefetch: { _ in })
      let recognizer = FeedTouchPrefetchGestureRecognizer(controller: controller) { _, _, _ in nil }
      #expect(recognizer.cancelsTouchesInView == false)
      #expect(recognizer.delaysTouchesBegan == false)
      #expect(recognizer.delaysTouchesEnded == false)

      let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
      let plainBodyLabel = UILabel(frame: CGRect(x: 16, y: 16, width: 200, height: 40))
      let likeButton = UIButton(frame: CGRect(x: 16, y: 70, width: 44, height: 44))
      let avatarImage = UIImageView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
      avatarImage.accessibilityIdentifier = "post.avatar"
      let linkView = UIView(frame: CGRect(x: 80, y: 70, width: 100, height: 30))
      linkView.accessibilityTraits = [.link]

      container.addSubview(plainBodyLabel)
      container.addSubview(likeButton)
      container.addSubview(avatarImage)
      container.addSubview(linkView)

      #expect(!FeedTouchPrefetchHitFilter.isExcludedInteractiveSubcontrol(hitView: plainBodyLabel, within: container))
      #expect(FeedTouchPrefetchHitFilter.isExcludedInteractiveSubcontrol(hitView: likeButton, within: container))
      #expect(FeedTouchPrefetchHitFilter.isExcludedInteractiveSubcontrol(hitView: avatarImage, within: container))
      #expect(FeedTouchPrefetchHitFilter.isExcludedInteractiveSubcontrol(hitView: linkView, within: container))
    }
  #endif
}

private final class SleepGate: @unchecked Sendable {
  private let lock = NSLock()
  private var isReleased = false
  private var continuations: [UUID: CheckedContinuation<Void, Error>] = [:]

  func wait() async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        let shouldResumeImmediately: Bool = lock.withLock {
          if isReleased { return true }
          continuations[id] = continuation
          return false
        }
        if shouldResumeImmediately {
          continuation.resume()
        }
      }
    } onCancel: {
      let cancelled = self.lock.withLock { self.continuations.removeValue(forKey: id) }
      cancelled?.resume(throwing: CancellationError())
    }
  }

  func resume() {
    let pending: [CheckedContinuation<Void, Error>] = lock.withLock {
      isReleased = true
      let all = Array(continuations.values)
      continuations.removeAll()
      return all
    }
    for continuation in pending {
      continuation.resume()
    }
  }
}

private final class ManualMonotonicClock: @unchecked Sendable {
  private let lock = NSLock()
  private var instant = ContinuousClock.now

  var now: ContinuousClock.Instant {
    lock.withLock { instant }
  }

  func advance(by duration: Duration) {
    lock.withLock { instant = instant.advanced(by: duration) }
  }
}

private final class AtomicCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  var count: Int {
    lock.withLock { value }
  }

  func increment() {
    lock.withLock { value += 1 }
  }
}
