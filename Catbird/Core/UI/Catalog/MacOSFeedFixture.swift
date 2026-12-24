// Runs only in the offline macOS QA window. Use --macos-shell-qa --feed-perf-count=400
// to explore the timeline or add --feed-perf-autoscroll for a down-and-back sample.
#if DEBUG && os(macOS)
  import AppKit
  import Petrel
  import QuartzCore

  @MainActor
  enum MacOSFeedFixture {
    /// Keep the one-minute background check from replacing the sample with the short catalog page.
    private(set) static weak var fixedTimeline: FeedStateManager?

    static func preserveMacSample(_ manager: FeedStateManager) {
      fixedTimeline = manager
      manager.setAutomaticRefreshEligible(false)
    }

    static func seedIfRequested(in appState: AppState) async throws {
      let prefix = "--feed-perf-count="
      let arguments = ProcessInfo.processInfo.arguments
      let countArgument = arguments.first { $0.hasPrefix(prefix) }
      guard countArgument != nil || arguments.contains("--feed-perf-autoscroll") else { return }
      let rawCount = countArgument.map { String($0.dropFirst(prefix.count)) } ?? "400"
      guard let count = Int(rawCount), (1...5_000).contains(count),
        let data = PreviewFixtures.rawData(forXRPCMethod: "app.bsky.feed.getTimeline"),
        let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let items = payload["feed"] as? [[String: Any]], !items.isEmpty
      else { throw CocoaError(.fileReadCorruptFile) }

      // Give each repeat its own post URI so List, post shadows and row caches agree on identity.
      let decoder = JSONDecoder()
      let rows = try (0..<count).map { index -> CachedFeedViewPost in
        var item = items[index % items.count]
        guard var post = item["post"] as? [String: Any], let uri = post["uri"] as? String else {
          throw CocoaError(.fileReadCorruptFile)
        }
        post["uri"] = "\(uri)-\(index)"
        item["post"] = post
        let entry = try decoder.decode(
          AppBskyFeedDefs.FeedViewPost.self, from: JSONSerialization.data(withJSONObject: item))
        guard let row = CachedFeedViewPost(from: entry, feedType: "timeline", feedOrder: index) else {
          throw CocoaError(.fileReadCorruptFile)
        }
        return row
      }
      let manager = FeedStateStore.shared.stateManager(for: .timeline, appState: appState)
      await manager.restorePersistedPosts(rows, cursor: nil)
      manager.hasReachedEnd = true
      preserveMacSample(manager)
      print("MAC_FEED_READY posts=\(manager.posts.count)")
      fflush(stdout)
    }
  }

  /// Sample main-run-loop delivery on the display driving this window, not GPU presentation time.
  @MainActor
  final class MacOSFeedScrollSample: NSObject {
    private weak var scrollView: NSScrollView?
    private var link: CADisplayLink?
    private var started: TimeInterval?
    private var layoutRetries = 0
    private var previous: TimeInterval = 0
    private var intervals: [Double] = []
    private var top: CGFloat = 0
    private var furthest: CGFloat = 0
    private let distance: CGFloat = 9_600
    private let secondsPerPass: Double = 4

    func runIfRequested() async {
      guard ProcessInfo.processInfo.arguments.contains("--feed-perf-autoscroll") else { return }
      do {
        try await Task.sleep(for: .seconds(2))
        guard let feed = try await waitForFeed() else {
          print("MAC_FEED_FAILED no visible scrollable timeline")
          fflush(stdout)
          return
        }
        scrollView = feed
        top = feed.contentView.bounds.minY
        let displayLink = feed.displayLink(target: self, selector: #selector(tick))
        link = displayLink
        displayLink.add(to: .main, forMode: .common)
        defer { stop() }
        try await Task.sleep(for: .seconds(2 * secondsPerPass + 3))
        if link != nil {
          print("MAC_FEED_FAILED scroll timed out")
          fflush(stdout)
        }
      } catch {
        stop()
      }
    }

    // The seed can finish before AppKit has a main window or SwiftUI has sized its
    // document. Keep the two-second settle common to both builds and time only the scroll.
    private func waitForFeed() async throws -> NSScrollView? {
      let deadline = ContinuousClock.now + .seconds(8)
      repeat {
        try Task.checkCancellation()
        if let window = NSApp.mainWindow ?? NSApp.keyWindow, window.occlusionState.contains(.visible),
          let root = window.contentView, let feed = findFeed(in: root)
        {
          return feed
        }
        layoutRetries += 1
        try await Task.sleep(for: .milliseconds(100))
      } while ContinuousClock.now < deadline
      return nil
    }

    private func findFeed(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView, scroll.bounds.width > 400, scroll.bounds.height > 0,
        let document = scroll.documentView, document.bounds.height > scroll.bounds.height + distance
      {
        return scroll
      }
      for child in view.subviews {
        if let feed = findFeed(in: child) { return feed }
      }
      return nil
    }

    private func stop() {
      link?.invalidate()
      link = nil
    }

    @objc private func tick(_ sender: CADisplayLink) {
      guard let scrollView, scrollView.window?.occlusionState.contains(.visible) == true else {
        stop()
        print("MAC_FEED_FAILED timeline closed or obscured")
        fflush(stdout)
        return
      }
      let now = CACurrentMediaTime()
      if started == nil {
        started = now
        previous = now
        return
      }
      guard let started else { return }
      intervals.append((now - previous) * 1_000)
      previous = now
      let progress = min(2, (now - started) / secondsPerPass)
      let clip = scrollView.contentView
      let offset = top + distance * (1 - abs(1 - progress))
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: offset))
      scrollView.reflectScrolledClipView(clip)
      furthest = max(furthest, clip.bounds.minY - top)
      guard progress >= 2 else { return }
      stop()
      let sorted = intervals.sorted()
      let summary: [String: Double] = [
        "elapsed_s": now - started, "samples": Double(intervals.count),
        "median_ms": sorted[sorted.count / 2], "p95_ms": sorted[Int(Double(sorted.count) * 0.95)],
        "worst_ms": sorted[sorted.count - 1], "over_25_ms": Double(sorted.filter { $0 > 25 }.count),
        "max_offset": furthest, "end_offset": clip.bounds.minY - top, "viewport_width": clip.bounds.width,
        "viewport_height": clip.bounds.height, "layout_retries": Double(layoutRetries)
      ]
      if let data = try? JSONSerialization.data(withJSONObject: summary, options: .sortedKeys),
        let json = String(data: data, encoding: .utf8)
      {
        print("MAC_FEED_RESULT \(json)")
        fflush(stdout)
      }
    }
  }
#endif
