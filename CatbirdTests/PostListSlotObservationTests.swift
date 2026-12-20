#if os(iOS)
  import Observation
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("Post list slot observation and scenePhase")
  @MainActor
  struct PostListSlotObservationTests {
    /// SwiftUI tracks `@Observable` property accesses inside `UIViewControllerRepresentable.updateUIViewController`.
    /// Reading and mutating `PostListSlotState` during an update self-invalidates `PlatformViewChild` and locks
    /// the main thread in an infinite AttributeGraph loop (Build #451 Profile hang).
    @Test("SwiftUI controller updates do not self-subscribe to PostListSlotState under observation tracking")
    func swiftUIUpdateDoesNotSelfSubscribeToSlotState() throws {
      let controller = PostListCollectionController()
      controller.headerView = AnyView(Color.clear.frame(height: 100))
      controller.pinnedHeaderView = AnyView(Color.clear.frame(height: 44))
      controller.emptyView = AnyView(Color.clear.frame(height: 80))
      controller.footerView = AnyView(Color.clear.frame(height: 40))
      controller.loadViewIfNeeded()
      controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
      controller.setEntries([], hasMore: false, isLoadingMore: false, footerState: .hidden)
      controller.view.layoutIfNeeded()
      defer { controller.cancelTasks() }

      var environment = controller.hostingEnvironment
      environment.scenePhase = .active

      var subscribedToSlots = false
      withObservationTracking {
        controller.applySwiftUIUpdate {
          controller.hostingEnvironment = environment
          controller.headerView = AnyView(Color.clear.frame(height: 100))
          controller.pinnedHeaderView = AnyView(Color.clear.frame(height: 44))
          controller.emptyView = AnyView(Color.clear.frame(height: 80))
          controller.footerView = AnyView(Color.clear.frame(height: 40))
          controller.setEntries([], hasMore: false, isLoadingMore: false, footerState: .hidden)
        }
      } onChange: {
        subscribedToSlots = true
      }

      // A second update (simulating the next SwiftUI updateUIViewController pass) must not
      // fire any observation subscription recorded during the first pass.
      controller.applySwiftUIUpdate {
        controller.hostingEnvironment = environment
        controller.headerView = AnyView(Color.clear.frame(height: 120))
        controller.pinnedHeaderView = AnyView(Color.clear.frame(height: 44))
        controller.emptyView = AnyView(Color.clear.frame(height: 80))
        controller.footerView = AnyView(Color.clear.frame(height: 40))
        controller.setEntries([], hasMore: false, isLoadingMore: false, footerState: .hidden)
      }

      #expect(!subscribedToSlots, "updateUIViewController must not subscribe to PostListSlotState and self-invalidate")
    }

    @Test("Coalesced SwiftUI header updates preserve the latest scroll position and the mounted rows")
    func headerUpdatesPreserveViewport() async throws {
      let probe = PostListTestSupport.SlotProbeBox()
      func header(_ height: Int) -> AnyView {
        AnyView(PostListTestSupport.SlotProbeView(title: String(height), height: CGFloat(height), box: probe))
      }
      let list = try await PostListTestSupport.makePinnedProfileList(header: header(300))
      let controller = list.controller
      let collection = list.collection
      defer { controller.cancelTasks() }
      try await PostListTestSupport.scrollAndLayout(collection, to: 100)
      let entries = controller.entries
      let revision = controller.snapshotRevision
      let headerPath = IndexPath(item: 0, section: 0)
      let rowPath = IndexPath(item: 0, section: 1)
      let row = try #require(collection.cellForItem(at: rowPath))
      let content = row.contentView
      func update(_ height: Int) {
        controller.applySwiftUIUpdate {
          controller.headerView = header(height)
          controller.setEntries(entries, hasMore: false, isLoadingMore: false, footerState: .hidden)
        }
      }

      for step in 1...20 { update(300 + step * 6) }
      try await PostListTestSupport.waitUntil(window: list.window) {
        probe.latestTitle == "420" && abs((collection.cellForItem(at: headerPath)?.frame.height ?? 0) - 420) < 1
      }
      try await PostListTestSupport.expectOffset(100, in: controller)
      #expect(abs(try PostListTestSupport.headerScreenY(in: collection) - 320) < 1)
      #expect(!controller.isHeaderPinned)
      #expect(controller.snapshotRevision == revision)
      #expect(collection.cellForItem(at: rowPath) === row)
      #expect(row.contentView === content)
      let settledCount = probe.bodyEvalCount
      try await Task.sleep(for: .milliseconds(150))
      list.window.layoutIfNeeded()
      #expect(probe.bodyEvalCount == settledCount)

      // A scroll between scheduling and publishing the next header must win.
      update(300)
      try await PostListTestSupport.scrollAndLayout(collection, to: 75)
      try await PostListTestSupport.waitUntil(window: list.window) { probe.latestTitle == "300" }
      try await PostListTestSupport.expectOffset(75, in: controller)
      #expect(abs(try PostListTestSupport.headerScreenY(in: collection) - 225) < 1)
    }

    @Test("Reassigning an unchanged hostingEnvironment does not re-evaluate mounted slot bodies")
    func unchangedHostingEnvironmentDoesNotReevaluateHeaderSlot() async throws {
      let probe = PostListTestSupport.SlotProbeBox()
      let controller = PostListCollectionController()
      var initialEnv = EnvironmentValues()
      initialEnv.colorScheme = .light
      initialEnv.scenePhase = .active
      controller.hostingEnvironment = initialEnv
      controller.headerView = AnyView(PostListTestSupport.SlotProbeView(title: "Stable", height: 100, box: probe))
      defer { controller.cancelTasks() }

      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 640))
      window.overrideUserInterfaceStyle = .light
      window.rootViewController = controller
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      controller.setEntries([], hasMore: false, isLoadingMore: false, footerState: .hidden)
      try await PostListTestSupport.waitUntil(window: window) {
        probe.latestTitle == "Stable" && probe.bodyEvalCount > 0
      }
      try await Task.sleep(for: .milliseconds(50))
      window.layoutIfNeeded()
      let settledCount = probe.bodyEvalCount

      for _ in 0..<3 {
        controller.hostingEnvironment = initialEnv
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
      }

      #expect(probe.bodyEvalCount == settledCount)
      #expect(probe.lastScenePhase == .active)
    }

    @Test("Mounted PostListCollectionView with header, pinned header, and empty slots settles cleanly")
    func postListCollectionViewWithHeaderAndPinnedHeaderSettlesInWindow() async throws {
      let headerProbe = PostListTestSupport.SlotProbeBox()
      let pinnedProbe = PostListTestSupport.SlotProbeBox()
      let emptyProbe = PostListTestSupport.SlotProbeBox()

      let listView = PostListCollectionView(
        entries: [],
        headerView: AnyView(PostListTestSupport.SlotProbeView(title: "Header", height: 140, box: headerProbe)),
        pinnedHeaderView: AnyView(PostListTestSupport.SlotProbeView(title: "Tabs", height: 44, box: pinnedProbe)),
        rowView: { _ in AnyView(Color.clear.frame(height: 60)) },
        emptyView: AnyView(PostListTestSupport.SlotProbeView(title: "Empty", height: 100, box: emptyProbe))
      )
      .environment(\.scenePhase, .active)

      let hosting = UIHostingController(rootView: listView)
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = hosting
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      try await PostListTestSupport.waitUntil(window: window) {
        headerProbe.latestTitle == "Header"
          && pinnedProbe.latestTitle == "Tabs"
          && emptyProbe.latestTitle == "Empty"
      }

      try await Task.sleep(for: .milliseconds(250))
      window.layoutIfNeeded()
      let countAfterSettle = headerProbe.bodyEvalCount
      try await Task.sleep(for: .milliseconds(150))
      window.layoutIfNeeded()

      #expect(headerProbe.bodyEvalCount == countAfterSettle, "Header slot must settle without continuous re-evaluation")
      #expect(headerProbe.bodyEvalCount <= 10, "Header slot evaluated \(headerProbe.bodyEvalCount) times")
      #expect(headerProbe.lastScenePhase == .active)
      #expect(emptyProbe.lastScenePhase == .active)
    }
  }
#endif
