#if os(iOS)
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("Live theme reactivity and Dim list backgrounds", .serialized)
@MainActor
struct LiveThemeReactivityTests {

  @Test("PostListCollectionController reacts live to window Light ↔ Dark toggles without updateUIViewController")
  func postListReactsToLiveWindowAppearanceToggle() async throws {
    let appState = try await Self.makeTestAppState(did: "did:plc:livethemepostlist")
    let themeManager = appState.themeManager
    let previous = (themeManager.colorSchemeOverride, themeManager.darkThemeMode, themeManager.currentAccentColor)
    defer {
      themeManager.colorSchemeOverride = previous.0
      themeManager.darkThemeMode = previous.1
      themeManager.currentAccentColor = previous.2
      appState.cleanup()
    }

    themeManager.applyTheme(theme: "system", darkThemeMode: "dim", accentColor: "default")

    let probe = LiveThemeObservationBox()
    let controller = PostListCollectionController()
    var initialEnv = EnvironmentValues()
    initialEnv.colorScheme = .light
    controller.hostingEnvironment = initialEnv
    controller.appState = appState
    controller.rowViewBuilder = { _ in
      AnyView(ThemeProbeRow(box: probe))
    }
    defer {
      controller.stopThemeObserver()
      controller.cancelTasks()
    }

    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    window.overrideUserInterfaceStyle = .light
    window.rootViewController = controller
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let entries = try PostListTestSupport.bookmarkEntries(count: 3)
    controller.setEntries(entries, hasMore: false, isLoadingMore: false, footerState: .hidden)

    try await Self.waitUntil {
      window.layoutIfNeeded()
      return probe.lastColorScheme == .light && probe.lastTheme?.isDark == false
    }
    #expect(probe.lastColorScheme == .light)
    #expect(probe.lastTheme?.isDark == false)
    try await Task.sleep(for: .milliseconds(80))
    let lightSnap = try Self.snapshot(window: window)
    Attachment.record(lightSnap.png, named: "post-list-live-1-light.png")

    // Simulate iOS Control Center flipping Light → Dark live WITHOUT calling
    // updateUIViewController or updating controller.hostingEnvironment.
    window.overrideUserInterfaceStyle = .dark
    try await Self.waitUntil {
      window.layoutIfNeeded()
      return probe.lastColorScheme == .dark && probe.lastTheme?.isDark == true && probe.lastTheme?.isTrueBlack == false
    }
    #expect(probe.lastColorScheme == .dark)
    #expect(probe.lastTheme?.isDark == true)
    #expect(probe.lastTheme?.isTrueBlack == false)
    try await Task.sleep(for: .milliseconds(80))
    let darkDimSnap = try Self.snapshot(window: window)
    Attachment.record(darkDimSnap.png, named: "post-list-live-2-dark-dim.png")
    let darkDimCanvas = try Self.pixel(darkDimSnap.cgImage, x: 360, y: 120)
    let expectedDimRGB = Self.rgb(CatbirdSRGBColor.dimBackground.swiftUIColor, UITraitCollection(userInterfaceStyle: .dark))
    #expect(
      Self.maxChannelDelta(darkDimCanvas, expectedDimRGB) <= 4,
      "Expected Dim canvas \(expectedDimRGB) inside PostListCollectionController after live Light → Dark, got \(darkDimCanvas)"
    )

    // Simulate in-app Dim → True Black and Accent Color updates while visible.
    themeManager.applyTheme(theme: "dark", darkThemeMode: "black", accentColor: "sunrise")
    try await Self.waitUntil {
      window.layoutIfNeeded()
      return probe.lastTheme?.isTrueBlack == true && probe.lastTheme?.accentOption == .sunrise
    }
    #expect(probe.lastTheme?.isTrueBlack == true)
    #expect(probe.lastTheme?.accentOption == .sunrise)
    try await Task.sleep(for: .milliseconds(80))
    let trueBlackSnap = try Self.snapshot(window: window)
    Attachment.record(trueBlackSnap.png, named: "post-list-live-3-true-black-sunrise.png")

    // Simulate flipping back to System + Light live.
    themeManager.applyTheme(theme: "system", darkThemeMode: "dim", accentColor: "default")
    window.overrideUserInterfaceStyle = .light
    try await Self.waitUntil {
      window.layoutIfNeeded()
      return probe.lastColorScheme == .light && probe.lastTheme?.isDark == false && probe.lastTheme?.accentOption == .catbird
    }
    #expect(probe.lastColorScheme == .light)
    #expect(probe.lastTheme?.isDark == false)
    #expect(probe.lastTheme?.accentOption == .catbird)
    try await Task.sleep(for: .milliseconds(80))
    let backToLightSnap = try Self.snapshot(window: window)
    Attachment.record(backToLightSnap.png, named: "post-list-live-4-back-to-light.png")
    let lightCanvas = try Self.pixel(backToLightSnap.cgImage, x: 360, y: 120)
    #expect(
      Self.luminance(lightCanvas) > 0.90,
      "Expected light canvas inside PostListCollectionController after live Dark → Light, got \(lightCanvas)"
    )
  }

  @Test("ThemeManager clears UIAppearance list overrides and syncs window style immediately on Dark → Light")
  func themeManagerClearsLegacyAppearanceAndSyncsSynchronously() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
    window.isHidden = false
    defer {
      window.isHidden = true
      window.overrideUserInterfaceStyle = .unspecified
    }

    let manager = ThemeManager(fontManager: FontManager())
    manager.applyTheme(theme: "dark", darkThemeMode: "dim", accentColor: "default")
    #expect(window.overrideUserInterfaceStyle == .dark)
    #expect(UITableView.appearance().backgroundColor == nil)
    #expect(UITableViewCell.appearance().backgroundColor == nil)
    #expect(UICollectionView.appearance().backgroundColor == nil)

    manager.applyTheme(theme: "light", darkThemeMode: "dim", accentColor: "default")
    #expect(window.overrideUserInterfaceStyle == .light)
    #expect(UITableView.appearance().backgroundColor == nil)
    #expect(UITableView.appearance().separatorColor == nil)
    #expect(UITableViewCell.appearance().backgroundColor == nil)
    #expect(UITableViewHeaderFooterView.appearance().tintColor == nil)
    #expect(UICollectionView.appearance().backgroundColor == nil)

    manager.applyTheme(theme: "system", darkThemeMode: "dim", accentColor: "default")
    #expect(window.overrideUserInterfaceStyle == .unspecified)
  }

  @Test("UIKitStateObserver tracks ThemeManager accent color changes")
  func observerTracksAccentColorChanges() async throws {
    let manager = ThemeManager(fontManager: FontManager())
    var observedAccents: [AccentColorOption] = []
    let observer = UIKitStateObserver(observing: manager) { observed in
      observedAccents.append(observed.currentAccentColor)
    }
    defer { observer.stopObserving() }

    manager.currentAccentColor = .sunrise
    try await Self.waitUntil { observedAccents.contains(.sunrise) }
    #expect(observedAccents.contains(.sunrise))
  }

  @Test("DeviceApprovalCard row in plain List paints Dim canvas instead of pure black and flips live to Light")
  func deviceApprovalRowUsesDimCanvasAndFlipsLive() async throws {
    let appState = try await Self.makeTestAppState(did: "did:plc:deviceapprovalbg")
    let themeManager = appState.themeManager
    let previous = (themeManager.colorSchemeOverride, themeManager.darkThemeMode)
    defer {
      themeManager.applyTheme(theme: "system", darkThemeMode: "dim", accentColor: "default")
      themeManager.colorSchemeOverride = previous.0
      themeManager.darkThemeMode = previous.1
      appState.cleanup()
    }

    themeManager.applyTheme(theme: "system", darkThemeMode: "dim", accentColor: "default")
    let model = DeviceApprovalModel(initialState: .noApprover(holdEndsAt: Date().addingTimeInterval(3600)))

    let listView = NavigationStack {
      List {
        Section {
          DeviceApprovalCard(model: model)
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .listRowSeparator(.hidden)
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle("Messages")
    }
    .applyAppStateEnvironment(appState)
    .fontManager(appState.fontManager)

    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.overrideUserInterfaceStyle = .dark
    let host = UIHostingController(rootView: listView)
    window.rootViewController = host
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    var cardFrame: CGRect?
    try await Self.waitUntil(timeout: .seconds(3)) {
      window.layoutIfNeeded()
      cardFrame = Self.firstCellFrame(in: window)
      return cardFrame != nil
    }
    let cell = try #require(cardFrame)
    try await Task.sleep(for: .milliseconds(150))

    // Sample the 12pt leading margin inside the DeviceApprovalCard row (x = 4) and below the card.
    let dimRender = try Self.snapshot(window: window)
    Attachment.record(dimRender.png, named: "messages-device-approval-dim.png")
    let dimMarginRGB = try Self.pixel(dimRender.cgImage, x: 4, y: Int(cell.midY))
    let expectedDimRGB = Self.rgb(CatbirdSRGBColor.dimBackground.swiftUIColor, UITraitCollection(userInterfaceStyle: .dark))
    #expect(
      Self.maxChannelDelta(dimMarginRGB, expectedDimRGB) <= 4,
      "Expected Dim canvas \(expectedDimRGB) around DeviceApprovalCard, got \(dimMarginRGB)"
    )

    // Flip live to Light mode on the same window and verify the row margin turns light.
    window.overrideUserInterfaceStyle = .light
    try await Task.sleep(for: .milliseconds(200))
    window.layoutIfNeeded()
    let lightRender = try Self.snapshot(window: window)
    Attachment.record(lightRender.png, named: "messages-device-approval-light.png")
    let lightMarginRGB = try Self.pixel(lightRender.cgImage, x: 4, y: Int(cell.midY))
    #expect(
      Self.luminance(lightMarginRGB) > 0.90,
      "Expected light canvas around DeviceApprovalCard after live Dark → Light toggle, got \(lightMarginRGB)"
    )

    // Flip live back to Dim via in-app ThemeManager setting and verify immediate Dim canvas.
    themeManager.applyTheme(theme: "dark", darkThemeMode: "dim", accentColor: "default")
    try await Task.sleep(for: .milliseconds(200))
    window.layoutIfNeeded()
    let backToDimRender = try Self.snapshot(window: window)
    Attachment.record(backToDimRender.png, named: "messages-device-approval-back-to-dim.png")
    let backToDimRGB = try Self.pixel(backToDimRender.cgImage, x: 4, y: Int(cell.midY))
    #expect(
      Self.maxChannelDelta(backToDimRGB, expectedDimRGB) <= 4,
      "Expected Dim canvas \(expectedDimRGB) after in-app Light → Dark toggle, got \(backToDimRGB)"
    )
  }

  @Test("Thread cells keep transparent backgrounds so collectionView owns live theme canvas")
  func threadCellsHaveClearBackgrounds() {
    let rowCell = ThreadRowCell(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
    #expect(rowCell.backgroundColor == .clear)
    #expect(rowCell.contentView.backgroundColor == .clear)

    let mainCell = MainPostCell(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
    #expect(mainCell.backgroundColor == .clear)
    #expect(mainCell.contentView.backgroundColor == .clear)

    let blockedCell = BlockedAnchorCell(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
    #expect(blockedCell.backgroundColor == .clear)
    #expect(blockedCell.contentView.backgroundColor == .clear)
  }

    @Test("ChatConversationListView and swept plain Lists hide default scroll background and theme every row")
  func sweptListsConfigureThemeBackgrounds() throws {
      let chatList = try Self.sourceFile("Catbird/Features/Chat/Views/ChatConversationListView.swift")
      let inboxBanners = try Self.sourceFile("Catbird/Features/Chat/Views/Components/ChatInboxSharedComponents.swift")
      #expect(chatList.contains(".scrollContentBackground(.hidden)"))
      #expect(inboxBanners.contains("DeviceApprovalCard(model: self.deviceApproval)"))
      let approvalRange = try #require(inboxBanners.range(of: "DeviceApprovalCard(model: self.deviceApproval)"))
      let approvalBlock = String(
        inboxBanners[approvalRange.lowerBound..<inboxBanners.index(approvalRange.upperBound, offsetBy: 120)]
      )
      #expect(approvalBlock.contains("ChatInboxNoticeRowStyle("))
      #expect(inboxBanners.contains(".themedListRowBackground("))

    for relativePath in [
      "Catbird/Features/Notifications/Views/NotificationsView.swift",
      "Catbird/Features/Profile/Views/FollowersView.swift",
      "Catbird/Features/Profile/Views/FollowingView.swift",
      "Catbird/Features/Profile/Views/KnownFollowersView.swift",
      "Catbird/Features/Feed/Views/Thread/LikesView.swift",
      "Catbird/Features/Feed/Views/Thread/RepostsView.swift",
      "Catbird/Features/Chat/Views/ContactSearchList.swift",
      "Catbird/Features/MLSChat/Views/Components/MLSPostPickerView.swift",
      "Catbird/Features/Streamplace/Views/StreamplaceVideoListView.swift",
      "Catbird/Features/Search/Views/Sections/SavedSearchesSection.swift",
      "Catbird/Features/Lists/Views/ListDetailView.swift",
      "Catbird/Features/Settings/Views/SystemLogView.swift",
    ] {
      let source = try Self.sourceFile(relativePath)
      #expect(source.contains(".scrollContentBackground(.hidden)"), "\(relativePath) missing .scrollContentBackground(.hidden)")
    }
  }

  // MARK: - Helpers

  private static func makeTestAppState(did: String) async throws -> AppState {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://live-theme-test.invalid")))
    return AppState(
      userDID: did,
      client: client,
      regulatoryChecker: LiveThemeTestAgeChecker()
    )
  }

  private static func waitUntil(
    timeout: Duration = .seconds(2),
    condition: () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  private static func firstCellFrame(in window: UIWindow) -> CGRect? {
    descendants(of: window)
      .compactMap { $0 as? UICollectionViewCell }
      .filter { !$0.isHidden && $0.alpha > 0 && $0.bounds.height >= 80 }
      .map { $0.convert($0.bounds, to: window) }
      .filter { window.bounds.intersects($0) }
      .sorted { $0.minY < $1.minY }
      .first
  }

  private static func descendants(of view: UIView) -> [UIView] {
    view.subviews + view.subviews.flatMap(descendants(of:))
  }

  private static func snapshot(window: UIWindow) throws -> (cgImage: CGImage, png: Data) {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
      _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    let cgImage = try #require(image.cgImage)
    return (cgImage, image.pngData() ?? Data())
  }

  private static func pixel(_ image: CGImage, x: Int, y: Int) throws -> [Double] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(
      data: &bytes,
      width: 1,
      height: 1,
      bitsPerComponent: 8,
      bytesPerRow: 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return bytes.prefix(3).map(Double.init)
  }

  private static func rgb(_ color: Color, _ traits: UITraitCollection) -> [Double] {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    UIColor(color).resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return [red, green, blue].map { (Double($0) * 255).rounded() }
  }

  private static func maxChannelDelta(_ lhs: [Double], _ rhs: [Double]) -> Double {
    zip(lhs, rhs).map { abs($0 - $1) }.max() ?? .infinity
  }

  private static func luminance(_ rgb: [Double]) -> Double {
    (0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]) / 255
  }

  private static func sourceFile(_ relativePath: String) throws -> String {
    let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
  }
}

@MainActor
private final class LiveThemeObservationBox {
  var lastColorScheme: ColorScheme?
  var lastTheme: CatbirdThemeColors?
}

private struct ThemeProbeRow: View {
  let box: LiveThemeObservationBox
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let _ = record()
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.xs) {
        Text(verbatim: "BirdLife Marine")
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        Text(verbatim: "@birdlifemarine · 5d")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      Text(verbatim: "Seabird tracking updates live when Light ↔ Dark toggles.")
        .appFont(AppTextRole.body)
        .foregroundStyle(.primary)
      Text(verbatim: "@rspb.bsky.social")
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.accentText)
      CatbirdHairline(extent: .fullWidth)
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.surface(.canvas))
  }

  private func record() -> Bool {
    box.lastColorScheme = colorScheme
    box.lastTheme = theme
    return true
  }
}

private struct LiveThemeTestAgeChecker: AgeRegulatoryChecking {
  func preflight() async -> PlatformAgeSignal {
    .init(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
  }

  @MainActor
  func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
}
#endif
