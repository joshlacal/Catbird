#if os(iOS)
import CatbirdBrand
import CoreText
import Foundation
import Observation
import OSLog
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("CoreStateAndThemePerformanceTests", .serialized)
@MainActor
struct CoreStateAndThemePerformanceTests {
  private static let logger = Logger(subsystem: "blue.catbird.tests", category: "CoreStatePerf")

  private static func microseconds(_ duration: Duration) -> Double {
    let c = duration.components
    return Double(c.seconds) * 1_000_000.0 + Double(c.attoseconds) / 1_000_000_000_000.0
  }

  private static func percentile(_ samples: [Double], p: Double) -> Double {
    guard !samples.isEmpty else { return 0 }
    let sorted = samples.sorted()
    let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
    return sorted[idx]
  }

  private static func measureMicros(
    warmup: Int = 3,
    iterations: Int = 25,
    block: () -> Void
  ) -> (p50: Double, p95: Double, min: Double) {
    let clock = ContinuousClock()
    for _ in 0..<warmup {
      block()
    }
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
      let elapsed = clock.measure {
        block()
      }
      samples.append(microseconds(elapsed))
    }
    let sorted = samples.sorted()
    return (
      p50: percentile(sorted, p: 0.50),
      p95: percentile(sorted, p: 0.95),
      min: sorted.first ?? 0
    )
  }

  // MARK: - (a) 10,000 AppUIFont + FontManager Lookups Benchmark & Correctness

  @Test("Benchmark 10,000 AppUIFont.font and FontManager role lookups")
  func benchmarkTypographyHotPath10k() {
    let fontManager = FontManager()
    fontManager.applyFontSettings(
      fontStyle: "system",
      fontSize: "default",
      lineSpacing: "tight",
      letterSpacing: "normal",
      dynamicTypeEnabled: true,
        maxDynamicTypeSize: "accessibility1",
        effectiveBoldText: false
    )

    var uiFontSink: CGFloat = 0
    let uiFontStats = Self.measureMicros {
      var acc: CGFloat = 0
      // 2,000 loops * 5 feed-cell font lookups = 10,000 AppUIFont.font(...) calls
      for _ in 0..<2_000 {
        let body = AppUIFont.font(fontManager, size: Typography.Size.body, weight: .regular, textStyle: .body)
        let name = AppUIFont.font(fontManager, size: Typography.Size.headline, weight: .semibold, textStyle: .headline)
        let sub = AppUIFont.font(fontManager, size: Typography.Size.subheadline, weight: .regular, textStyle: .subheadline)
        let counts = AppUIFont.font(
          fontManager,
          size: Typography.Size.footnote,
          weight: .medium,
          textStyle: .footnote,
          monospacedDigits: true
        )
        let micro = AppUIFont.font(fontManager, size: Typography.Size.micro, weight: .medium, textStyle: .caption2)
        acc += body.pointSize + name.pointSize + sub.pointSize + counts.pointSize + micro.pointSize
      }
      uiFontSink = acc
    }

    let roles: [AppTextRole] = [
      .body,
      .headline,
      .subheadline.weight(.semibold),
      .caption.monospacedDigits(),
      .display,
    ]
    var roleFontSink = 0
    let roleStats = Self.measureMicros {
      var count = 0
      // 2,000 loops * 5 role + metric lookups = 10,000 FontManager role lookups
      for _ in 0..<2_000 {
        for role in roles {
          let font = fontManager.fontForTextRole(role)
          let spacing = fontManager.lineSpacing(for: role)
          let tracking = fontManager.letterSpacingValue
          let factor = fontManager.lineHeightFactor ?? 0
          if spacing + tracking + factor >= -100 {
            count &+= font.hashValue & 1
          }
        }
      }
      roleFontSink = count
    }

    #expect(uiFontSink > 0)
    #expect(roleFontSink >= 0)
    let summary = String(
      format: "[PERF-CORE-STATE] appUIFont_10k p50=%.1fus p95=%.1fus | fontManagerRole_10k p50=%.1fus p95=%.1fus",
      uiFontStats.p50,
      uiFontStats.p95,
      roleStats.p50,
      roleStats.p95
    )
    print(summary)
    Self.logger.notice("\(summary, privacy: .public)")
  }

  @Test("AppUIFont and FontManager caches invalidate immediately across design, scale, limit, and trait overrides")
  func typographyCacheCorrectnessAndInvalidation() {
    let manager = FontManager()
    let systemBody = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body)
    let monoDigits = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body, monospacedDigits: true)
    #expect(systemBody.fontDescriptor != monoDigits.fontDescriptor)

    manager.fontStyle = "serif"
    let serifBody = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body)
    #expect(serifBody.fontName != systemBody.fontName)

    manager.fontStyle = "rounded"
    let roundedBody = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body)
    #expect(roundedBody.fontName != serifBody.fontName)

    manager.fontStyle = "monospaced"
    let monoBody = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body)
    #expect(monoBody.fontName != roundedBody.fontName)

    manager.dynamicTypeEnabled = false
    manager.fontSize = "small"
    let smallFixed = AppUIFont.font(manager, size: 20, weight: .regular, textStyle: .body)
    manager.fontSize = "extraLarge"
    let largeFixed = AppUIFont.font(manager, size: 20, weight: .regular, textStyle: .body)
    #expect(abs(smallFixed.pointSize - 17.0) < 0.01)
    #expect(abs(largeFixed.pointSize - 26.0) < 0.01)

    // Trait collection override via performAsCurrent must resolve distinct scaled point sizes immediately.
    manager.dynamicTypeEnabled = true
    manager.fontSize = "default"
    manager.maxDynamicTypeSize = AppTextSizeLimit.fullSystemRange
    var xsPointSize: CGFloat = 0
    var ax3PointSize: CGFloat = 0
    UITraitCollection(preferredContentSizeCategory: .extraSmall).performAsCurrent {
      xsPointSize = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body).pointSize
    }
    UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge).performAsCurrent {
      ax3PointSize = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body).pointSize
    }
    #expect(ax3PointSize > xsPointSize + 8)

    // Dynamic Type cap must clamp oversized accessibility traits.
    manager.maxDynamicTypeSize = "xxLarge"
    var cappedPointSize: CGFloat = 0
    UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge).performAsCurrent {
      cappedPointSize = AppUIFont.font(manager, size: 17, weight: .regular, textStyle: .body).pointSize
    }
    #expect(cappedPointSize < ax3PointSize)
  }

  // MARK: - (b) 10,000 CatbirdThemeColors Lookups Benchmark & Parity

  @Test("Benchmark 10,000 CatbirdThemeColors surface, text, border, accent, and gradient lookups")
  func benchmarkThemeColorsHotPath10k() {
    let fontManager = FontManager()
    let themeManager = ThemeManager(fontManager: fontManager)
    let accents = AccentColorOption.allCases
    let schemes: [ColorScheme] = [.light, .dark]
    let darkModes: [ThemeManager.DarkThemeMode] = [.dim, .black]
    let contrasts: [ColorSchemeContrast] = [.standard, .increased]

    var colorHashSink = 0
    let themeStats = Self.measureMicros {
      var acc = 0
      // 1,000 loops * 10 semantic color + gradient lookups = 10,000 theme token lookups
      for i in 0..<1_000 {
        themeManager.currentAccentColor = accents[i % accents.count]
        themeManager.darkThemeMode = darkModes[(i / 7) % darkModes.count]
        let scheme = schemes[i & 1]
        let contrast = contrasts[(i >> 1) & 1]
        let theme = CatbirdThemeColors.resolve(
          themeManager: themeManager,
          colorScheme: scheme,
          contrast: contrast
        )

        let c1 = theme.surface(.canvas)
        let c2 = theme.surface(.card)
        let c3 = theme.surface(.elevated)
        let c4 = theme.text(.primary)
        let c5 = theme.text(.secondary)
        let c6 = theme.border(.subtle)
        let c7 = theme.accentChrome
        let c8 = theme.accentText
        let c9 = theme.onAccent
        let grad = BrandGradient.colors(
          for: theme.accentOption,
          scheme: theme.colorScheme,
          isHighContrast: theme.isHighContrast
        )
        acc &+= c1.hashValue &+ c2.hashValue &+ c3.hashValue &+ c4.hashValue &+ c5.hashValue
        acc &+= c6.hashValue &+ c7.hashValue &+ c8.hashValue &+ c9.hashValue &+ grad.start.hashValue
      }
      colorHashSink = acc
    }

    Self.logger.debug("Theme lookup checksum: \(colorHashSink)")
    let summary = String(
      format: "[PERF-CORE-STATE] themeColors_10k p50=%.1fus p95=%.1fus",
      themeStats.p50,
      themeStats.p95
    )
    print(summary)
    Self.logger.notice("\(summary, privacy: .public)")
  }

  @Test("All 56 precomputed CatbirdThemeColors states preserve WCAG contrast and hex parsing parity")
  func all56ThemeStatesAndHexParserParity() {
    #expect(CatbirdSRGBColor(hex: "#5192FF") == CatbirdSRGBColor(hex: "  5192ff "))
    #expect(CatbirdSRGBColor(hex: "\t#5192FF\n") == CatbirdSRGBColor(hex: "#5192FF"))
    #expect(CatbirdSRGBColor(hex: "ZZZZZZ") == nil)
    #expect(CatbirdSRGBColor(hex: "#12345") == nil)

    for accent in AccentColorOption.allCases {
      for scheme in [ColorScheme.light, .dark] {
        for darkMode in ThemeManager.DarkThemeMode.allCases {
          for isHighContrast in [false, true] {
            let theme = CatbirdThemeColors.resolve(
              colorScheme: scheme,
              darkThemeMode: darkMode,
              accent: accent,
              isHighContrast: isHighContrast
            )
            let onAccentRatio = theme.onAccentSRGB.contrastRatio(with: theme.accentChromeSRGB)
            #expect(onAccentRatio >= (isHighContrast ? 4.45 : 3.0))

            let stops = BrandGradient.srgbStops(
              for: accent,
              scheme: scheme,
              isHighContrast: isHighContrast
            )
            #expect(stops.start == theme.accentChromeSRGB)
            if theme.isTrueBlack {
              #expect(theme.surfaceSRGB(.canvas) == .trueBlackBackground)
              #expect(theme.shadowColor() == .clear)
            }
          }
        }
      }
    }
  }

  // MARK: - (c) StateInvalidationBus & AppState Observation Isolation

  private final class BenchmarkSubscriber: StateInvalidationSubscriber {
    var handledCount = 0
    let targetDID: String?

    init(targetDID: String? = nil) {
      self.targetDID = targetDID
    }

    func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
      guard let targetDID else { return false }
      if case .profileUpdated(let did) = event {
        return did == targetDID
      }
      return false
    }

    func handleStateInvalidation(_ event: StateInvalidationEvent) async {
      handledCount += 1
    }
  }

  @Test("Benchmark StateInvalidationBus fan-out and AppState no-op / scoped mutation counts")
  func benchmarkInvalidationBusAndAppStateScopedObservation() async {
    let bus = StateInvalidationBus()
    var subscribers: [BenchmarkSubscriber] = []
    for i in 0..<32 {
      let sub = BenchmarkSubscriber(targetDID: i == 0 ? "did:plc:interested" : nil)
      subscribers.append(sub)
      bus.subscribe(sub)
    }

    let busStats = Self.measureMicros {
      for i in 0..<1_000 {
        bus.notify(.profileUpdated(did: "did:plc:user-\(i & 15)"))
      }
      bus.clearThrottleCache()
    }

    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:perf-core-state", client: client)
    defer { appState.cleanup() }

    // Count redundant @Observable invalidations from identical-value writes.
    var noOpInvalidations = 0
    func countObservation<T>(_ read: () -> T, mutate: () -> Void) -> Int {
      let box = LockCounter()
      _ = withObservationTracking {
        read()
      } onChange: {
        box.increment()
      }
      mutate()
      return box.value
    }

    noOpInvalidations += countObservation(
      { appState.isTransitioningAccounts },
      mutate: { appState.isTransitioningAccounts = false }
    )
    noOpInvalidations += countObservation(
      { appState.chatMode },
      mutate: { appState.chatMode = appState.chatMode }
    )
    noOpInvalidations += countObservation(
      { appState.chatUnreadCount },
      mutate: { appState.chatUnreadCount = 0 }
    )
    noOpInvalidations += countObservation(
      { appState.mlsUnreadCount },
      mutate: { appState.mlsUnreadCount = 0 }
    )
    noOpInvalidations += countObservation(
      { appState.themeManager.currentAccentColor },
      mutate: {
        appState.themeManager.applyTheme(
          theme: appState.appSettings.theme,
          darkThemeMode: appState.appSettings.darkThemeMode,
          accentColor: appState.appSettings.accentColor
        )
      }
    )
    noOpInvalidations += countObservation(
      { appState.fontManager.generation },
      mutate: {
        appState.fontManager.fontStyle = appState.fontManager.fontStyle
      }
    )

    let monitor = NetworkMonitor(startMonitoring: false)
    monitor.apply(.init(isConnected: true, connectionType: .wifi))
    noOpInvalidations += countObservation(
      { monitor.isConnected },
      mutate: { monitor.apply(.init(isConnected: true, connectionType: .wifi)) }
    )

    // Verify scoped mutation: changing chatUnreadCount invalidates totalMessagesUnreadCount,
    // NOT moderationPolicy.
    let badgeFired = countObservation(
      { appState.totalMessagesUnreadCount },
      mutate: { appState.chatUnreadCount = 3 }
    )
    let unrelatedPolicyFired = countObservation(
      { appState.moderationPolicy },
      mutate: { appState.chatUnreadCount = 4 }
    )
    #expect(badgeFired == 1)
    #expect(unrelatedPolicyFired == 0)
    #expect(noOpInvalidations == 0)

    let summary = String(
      format: "[PERF-CORE-STATE] invalidationBus_1k p50=%.1fus p95=%.1fus | noOpInvalidations=%d",
      busStats.p50,
      busStats.p95,
      noOpInvalidations
    )
    print(summary)
    Self.logger.notice("\(summary, privacy: .public)")
  }

  // MARK: - (d) Tab-Switch & Per-Tab NavigationPath Isolation

  @Test("Replacing saved tab paths removes omitted stacks and preserves existing bindings")
  func replacingTabPaths() {
    let navigation = AppNavigationManager()
    let extra = navigation.pathBinding(for: 7)
    #expect(navigation.tabPaths[7] == nil)
    extra.wrappedValue.append(NavigationDestination.hashtag("first"))
    #expect(navigation.tabPaths[7]?.count == 1)

    navigation.tabPaths = [:]
    #expect(navigation.tabPaths.isEmpty)
    #expect(extra.wrappedValue.isEmpty)
    extra.wrappedValue.append(NavigationDestination.hashtag("next"))
    #expect(navigation.tabPaths[7]?.count == 1)
  }

  @Test("Benchmark tab-switch isolation and per-tab NavigationPath invalidation")
  func benchmarkTabSwitchAndPathIsolation() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:perf-tab-switch", client: client)
    let context = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer {
      context.invalidate()
      appState.cleanup()
    }

    let nav = context.navigationManager

    // Measure how many inactive tabs' pathBinding observers are invalidated when Tab 0 pushes a route.
    let inactiveCounters = (1...4).map { _ in LockCounter() }
    for (idx, tabIndex) in (1...4).enumerated() {
      let counter = inactiveCounters[idx]
      _ = withObservationTracking {
        nav.pathBinding(for: tabIndex).wrappedValue.count
      } onChange: {
        counter.increment()
      }
    }
    nav.navigate(to: .hashtag("promotion120hz"), in: 0)
    let crossTabInvalidations = inactiveCounters.reduce(0) { $0 + $1.value }

    // Measure no-op updateCurrentTab(sameIndex) invalidations.
    nav.updateCurrentTab(2)
    let sameTabCounter = LockCounter()
    _ = withObservationTracking {
      nav.currentTabIndex
    } onChange: {
      sameTabCounter.increment()
    }
    nav.updateCurrentTab(2)
    let sameTabInvalidations = sameTabCounter.value

    var pathCountSink = 0
    let tabSwitchStats = Self.measureMicros {
      var sum = 0
      for i in 0..<1_000 {
        let nextTab = i % 5
        nav.updateCurrentTab(nextTab)
        sum &+= nav.pathBinding(for: nextTab).wrappedValue.count
      }
      pathCountSink = sum
    }
    #expect(pathCountSink >= 0)
    #expect(crossTabInvalidations == 0)
    #expect(sameTabInvalidations == 0)

    let summary = String(
      format: "[PERF-CORE-STATE] tabSwitch_1k p50=%.1fus p95=%.1fus | crossTabPathInvalidations=%d | sameTabInvalidations=%d",
      tabSwitchStats.p50,
      tabSwitchStats.p95,
      crossTabInvalidations,
      sameTabInvalidations
    )
    print(summary)
    Self.logger.notice("\(summary, privacy: .public)")
  }
}

private final class LockCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = 0

  func increment() {
    lock.lock()
    storage += 1
    lock.unlock()
  }

  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}
#endif
