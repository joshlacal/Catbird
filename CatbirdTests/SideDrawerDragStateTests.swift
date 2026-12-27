#if os(iOS)
import CoreGraphics
import Testing
import UIKit
@testable import Catbird

/// A cancelled or failed drawer pan, or a dismissal mid-drag, must return the
/// drawer to rest. A leftover offset keeps the scrim hit-testable over the
/// whole screen and freezes the Home feed and tab bar.
@Suite("Side drawer drag recovery")
@MainActor
struct SideDrawerDragStateTests {
  private final class Calls {
    var changed: [CGFloat] = []
    var ended: [(CGFloat, CGFloat)] = []
      var cancelled = 0
    }

    private func makeCoordinator(canOpen: @escaping () -> Bool, calls: Calls) -> DrawerPanGestureCoordinator {
      DrawerPanGestureCoordinator(
        onChanged: { calls.changed.append($0) },
        onEnded: { calls.ended.append(($0, $1)) },
        onCancelled: { calls.cancelled += 1 },
        canOpen: canOpen,
        isDrawerOpen: { false }
      )
    }

  @Test("Tracking clamps toward the allowed direction")
  func trackClamps() {
    var state = SideDrawerDragState()
    state.track(translation: -40, isDrawerOpen: false)
    #expect(state.isDragging)
    #expect(state.dragOffset == 0)

    state.track(translation: 80, isDrawerOpen: false)
    #expect(state.dragOffset == 80)

    state.track(translation: 30, isDrawerOpen: true)
    #expect(state.dragOffset == 0)
    state.track(translation: -50, isDrawerOpen: true)
    #expect(state.dragOffset == -50)
  }

  @Test("Settling clears a partial drag")
  func settleClears() {
    var state = SideDrawerDragState()
    state.track(translation: 120, isDrawerOpen: false)
    state.settle()
    #expect(state == SideDrawerDragState())
  }

  @Test("Cancelled and failed pans reach onCancelled, never onEnded", arguments: [
    UIGestureRecognizer.State.cancelled,
    UIGestureRecognizer.State.failed
  ])
  func cancelRoutes(state: UIGestureRecognizer.State) {
    let calls = Calls()
    let coordinator = makeCoordinator(canOpen: { true }, calls: calls)
    coordinator.handle(state: .changed, translation: 60, velocity: 0)
    coordinator.handle(state: state, translation: 60, velocity: 0)

    #expect(calls.changed == [60])
    #expect(calls.cancelled == 1)
    #expect(calls.ended.isEmpty)
  }

  @Test("Cancellation is delivered even when the drawer can no longer open", arguments: [
    UIGestureRecognizer.State.cancelled,
    UIGestureRecognizer.State.failed
  ])
  func cancelIgnoresCanOpen(state: UIGestureRecognizer.State) {
    let calls = Calls()
    var allowed = true
    let coordinator = makeCoordinator(canOpen: { allowed }, calls: calls)
    coordinator.handle(state: .changed, translation: 60, velocity: 0)
    allowed = false
    coordinator.handle(state: state, translation: 60, velocity: 0)

    #expect(calls.cancelled == 1)
    #expect(calls.ended.isEmpty)
  }

  @Test("Ended pans still reach onEnded while the drawer is allowed")
  func endedRoutes() {
    let calls = Calls()
    let coordinator = makeCoordinator(canOpen: { true }, calls: calls)
    coordinator.handle(state: .ended, translation: 90, velocity: 300)

    #expect(calls.ended.count == 1)
    #expect(calls.ended.first?.0 == 90)
    #expect(calls.ended.first?.1 == 300)
    #expect(calls.cancelled == 0)
  }

  @Test("Changed pans are dropped once the drawer can no longer open")
  func changedGated() {
    let calls = Calls()
    let coordinator = makeCoordinator(canOpen: { false }, calls: calls)
    coordinator.handle(state: .changed, translation: 40, velocity: 0)
    #expect(calls.changed.isEmpty)
  }
}
#endif
