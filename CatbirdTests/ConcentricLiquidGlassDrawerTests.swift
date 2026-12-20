//
//  ConcentricLiquidGlassDrawerTests.swift
//  CatbirdTests
//

import CoreGraphics
import Testing
import UIKit

@testable import Catbird

#if os(iOS)
  @Suite("Concentric Liquid Glass Drawer", .serialized)
  struct ConcentricLiquidGlassDrawerTests {
    @Test("panel frame keeps every outlined edge inside the display")
    func panelFrameKeepsOutlineInsideDisplay() {
      let metrics = ConcentricDrawerLayoutMetrics(panelInset: 10)
      let container = CGRect(x: 0, y: 0, width: 402, height: 874)

      let frame = metrics.panelFrame(in: container, drawerWidth: 320)

      #expect(frame == CGRect(x: 10, y: 10, width: 310, height: 854))
    }

    @Test("hosted content fills the outlined glass panel")
    func contentFrameFillsPanel() {
      let metrics = ConcentricDrawerLayoutMetrics(panelInset: 10)
      let panel = CGRect(x: 10, y: 10, width: 310, height: 854)

      let frame = metrics.contentFrame(in: panel)

      #expect(frame == panel)
    }

    @Test("panel width never grows past the available display width")
    func panelWidthCapsToContainer() {
      let metrics = ConcentricDrawerLayoutMetrics(panelInset: 12)
      let container = CGRect(x: 0, y: 0, width: 300, height: 700)

      let frame = metrics.panelFrame(in: container, drawerWidth: 360)

      #expect(frame == CGRect(x: 12, y: 12, width: 276, height: 676))
    }

    @Test("section layout creates separate header and feeds panels")
    func sectionLayoutCreatesSeparateHeaderAndFeedsPanels() {
      let metrics = ConcentricDrawerSectionLayoutMetrics(
        panelInset: 10,
        panelGap: 10,
        headerHeight: 150
      )
      let container = CGRect(x: 0, y: 0, width: 320, height: 720)

      let frames = metrics.sectionFrames(in: container)

      #expect(frames.header == CGRect(x: 10, y: 10, width: 300, height: 150))
      #expect(frames.feeds == CGRect(x: 10, y: 170, width: 300, height: 540))
    }

    @Test("backdrop tuning scrubs a real backdrop blur with a light scrim")
    func backdropTuningScrubsBackdropBlurWithLightScrim() {
      let metrics = ConcentricDrawerBackdropMetrics()

      #expect(metrics.blurFraction(for: 0) == 0)
      #expect(metrics.blurFraction(for: 0.5) == 0.5)
      #expect(metrics.blurFraction(for: 1) == 1.0)
      #expect(metrics.scrimOpacity(for: 1) == 0.18)
    }

    @MainActor
    @Test("active backdrop animator stops before background scene teardown")
    func activeBackdropAnimatorStopsBeforeBackgroundSceneTeardown() throws {
      guard !UIAccessibility.isReduceTransparencyEnabled else { return }
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
      let blurView = ProgressiveBlurUIView(frame: window.bounds)
      window.addSubview(blurView)
      window.isHidden = false
      defer { window.isHidden = true }
      blurView.fraction = 0.5

      let storedAnimator = try #require(
        Mirror(reflecting: blurView).children.first { $0.label == "animator" }?.value
      )
      let animator = try #require(
        Mirror(reflecting: storedAnimator).children.first?.value as? UIViewPropertyAnimator
      )
      #expect(animator.state == .active)

      NotificationCenter.default.post(
        name: UIApplication.willResignActiveNotification,
        object: nil
      )

      // Control Center and the switcher leave the drawer visible. Only a
      // background transition should dismantle a paused gesture.
      #expect(animator.state == .active)
      NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
      #expect(animator.state == .inactive)
      NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
      blurView.removeFromSuperview()
    }

    @MainActor
    @Test("Each drawer open replaces the scrubbed effect with an independent full blur")
    func repeatedDrawerOpen() throws {
      guard !UIAccessibility.isReduceTransparencyEnabled else { return }
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
      let backdrop = SideDrawerBackdropView(frame: window.bounds)
      let environment = CatbirdShellEnvironment()
      window.addSubview(backdrop)
      window.isHidden = false
      defer { window.isHidden = true }

      for _ in 0..<3 {
        backdrop.update(progress: 0.4, environment: environment)
        let transient = try #require(backdrop.blur)
        backdrop.settle(open: true, animated: false) {
          backdrop.update(progress: 1, environment: environment)
        }
        let resting = try #require(backdrop.blur)
        #expect(resting !== transient)
        #expect(transient.superview == nil)
        #expect(resting.frame == backdrop.bounds)
        #expect(resting.fraction == 1)
        #expect(resting.subviews.compactMap { $0 as? UIVisualEffectView }.first?.effect is UIBlurEffect)
        backdrop.settle(open: false, animated: false) {
          backdrop.update(progress: 0, environment: environment)
        }
        #expect(backdrop.blur == nil)
      }
    }

    @MainActor
    @Test("An interrupted close cannot remove the next open or replace an active drag")
    func interruptedDrawerClose() async throws {
      guard !UIAccessibility.isReduceTransparencyEnabled else { return }
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
      let backdrop = SideDrawerBackdropView(frame: window.bounds)
      let environment = CatbirdShellEnvironment()
      window.addSubview(backdrop)
      window.isHidden = false
      defer { window.isHidden = true }
      backdrop.update(progress: 1, environment: environment)
      backdrop.settle(open: false, animated: true) {
        backdrop.update(progress: 0, environment: environment)
      }
      backdrop.settle(open: true, animated: false) {
        backdrop.update(progress: 1, environment: environment)
      }
      let reopened = try #require(backdrop.blur)
      try await Task.sleep(for: .milliseconds(500))
      #expect(backdrop.blur === reopened)
      #expect(reopened.subviews.compactMap { $0 as? UIVisualEffectView }.first?.effect is UIBlurEffect)

      backdrop.settle(open: false, animated: true) {
        backdrop.update(progress: 0, environment: environment)
      }
      backdrop.interrupt()
      backdrop.update(progress: 0.65, environment: environment)
      let dragging = try #require(backdrop.blur)
      try await Task.sleep(for: .milliseconds(500))
      #expect(backdrop.blur === dragging)
      #expect(dragging.fraction == 0.65)
      backdrop.removeFromSuperview()
    }

    @MainActor
    @Test("Reduce Transparency covers the full timeline instead of dimming legible text")
    func reducedTransparencyCoversTimeline() {
      let backdrop = SideDrawerBackdropView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
      let environment = CatbirdShellEnvironment(accessibilityReduceTransparency: true)
      backdrop.settle(open: true, animated: false) {
        backdrop.update(progress: 1, environment: environment)
      }
      #expect(backdrop.blur == nil)
      #expect(backdrop.subviews.last?.alpha == 1)
      #expect(backdrop.subviews.last?.backgroundColor != nil)
    }

    @MainActor
    @Test("Animated settle from partial scrub does not clear the blur animator synchronously")
    func animatedSettleFromPartialScrubPreservesBlurMidFlight() throws {
      guard !UIAccessibility.isReduceTransparencyEnabled else { return }
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
      let backdrop = SideDrawerBackdropView(frame: window.bounds)
      let environment = CatbirdShellEnvironment()
      window.addSubview(backdrop)
      window.isHidden = false
      defer { window.isHidden = true }

      backdrop.update(progress: 0.45, environment: environment)
      let scrubbed = try #require(backdrop.blur)
      backdrop.settle(open: false, animated: true) {
        backdrop.update(progress: 0, environment: environment)
      }
      // Mid-flight, the blur view remains mounted and animated instead of snapping away synchronously.
      #expect(backdrop.blur === scrubbed)
      let animatorValue = Mirror(reflecting: scrubbed).children.first { $0.label == "animator" }?.value
      let animator = animatorValue.flatMap { Mirror(reflecting: $0).children.first?.value as? UIViewPropertyAnimator }
      #expect(animator?.state == .active)
      backdrop.interrupt()
      backdrop.removeFromSuperview()
    }

    @Test("readability tuning lets system glass carry the surface")
    func readabilityTuningLetsSystemGlassCarrySurface() {
      let metrics = ConcentricDrawerReadabilityMetrics()

      #expect(metrics.veilOpacity == 0)
      #expect(metrics.textShadowOpacity == 0)
      #expect(metrics.textShadowRadius == 2)
      #expect(metrics.textShadowYOffset == 1)
    }
  }
#endif
