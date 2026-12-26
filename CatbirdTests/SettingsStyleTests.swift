#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  /// Settings is where people pick the app's font and color, so its own screens follow both.
  @MainActor
  @Suite("Settings style")
  struct SettingsStyleTests {
    @Test(
      "Rows, headers and footers take the chosen font and size",
      arguments: [("system", "default"), ("serif", "large"), ("rounded", "small"), ("monospaced", "extraLarge")])
    func sectionFollowsFontAndSize(style: String, size: String) async throws {
      let fontManager = Self.fontManager(style: style, size: size)

      let fonts = try await Self.fontsInSection(fontManager)

      #expect(fonts["row"] == fontManager.fontForTextRole(.body))
      #expect(fonts["header"] == fontManager.fontForTextRole(Self.headerRole))
      #expect(fonts["footer"] == fontManager.fontForTextRole(.footnote))
    }

    @Test("Bold Text makes rows, headers and footers one step heavier")
    func sectionFollowsBoldText() async throws {
      let fontManager = Self.fontManager(style: "serif", size: "default", boldText: true)

      let fonts = try await Self.fontsInSection(fontManager)

      let headerWeight: Font.Weight = Self.headerRole == .sectionHeading ? .heavy : .semibold
      #expect(fonts["row"] == fontManager.fontForTextRole(.body, weight: .semibold))
      #expect(fonts["header"] == fontManager.fontForTextRole(Self.headerRole, weight: headerWeight))
      #expect(fonts["footer"] == fontManager.fontForTextRole(.footnote, weight: .semibold))
    }

    @Test("Every section on a Settings screen is a SettingsSection")
    func everySettingsSectionFollowsTheFont() throws {
      let sources = try Self.settingsFiles().map { try String(contentsOf: $0, encoding: .utf8) }
      let listed = Set(
        sources.flatMap { $0.matches(of: /(?:struct|extension) (\w+): SettingsFormContent/).map { $0.1 } })
      var checked = 0
      var missing: Set<Substring> = []
      for source in sources {
        let lines = source.split(separator: "\n")
        // A file wrapped in `#if` indents its outermost types by one level.
        let indent = lines.contains { Self.declaredType($0, indent: "") != nil } ? "" : "  "
        var type: Substring = "file scope"
        for line in lines {
          type = Self.declaredType(line, indent: indent) ?? type
          guard line.contains(/(?:^|[^.\w])Section ?[({]/) else { continue }
          checked += 1
          if !listed.contains(type) { missing.insert(type) }
        }
      }
      #expect(checked > 200, "The scan should find the sections it is meant to check")
      #expect(missing.isEmpty, "Add to the list in SettingsFormContent.swift: \(missing.sorted())")
    }

    @Test(
      "Switches keep the color the app gives them",
      arguments: [SettingsScreenID.accessibility, .textReadability])
    func switchesKeepTheAppColor(screen: SettingsScreenID) async throws {
      let content = SettingsDestinationView(target: SettingsTarget(screen: screen))
        .environment(try await Self.appState())
        .tint(Color(uiColor: .magenta))

      let colors = try await Self.show(content) { window in
        let switches = Self.descendants(of: window).compactMap { $0 as? UISwitch }
        return switches.isEmpty ? nil : switches.map { $0.onTintColor?.cgColor.components }
      }

      #expect(colors.allSatisfy { $0 == [1, 0, 1, 1] }, "\(colors)")
    }

    enum LanguageList: CaseIterable { case app, primary, reading }

    @Test("Names in a language list aren't in the accent color", arguments: LanguageList.allCases)
    func languageNamesAreNotTinted(list: LanguageList) async throws {
      let german = try #require(Language.allLanguages.first { $0.id == "de" })
      let content = Group {
        switch list {
        case .app:
          InterfaceLanguageSelectionView(
            selectedLanguage: .constant("system"), preferences: InterfaceLanguagePreferences())
        case .primary:
          List { LanguageRow(language: german, isSelected: true, onSelect: {}) }
        case .reading:
          List { ContentLanguageRow(language: german, isSelected: true, isPrimary: false, onToggle: {}) }
        }
      }
      .environment(try await Self.appState())
      .tint(Color(uiColor: .magenta))

      let tinted = try await Self.show(content) { window in
        Self.pixels(in: window) { $0 > 200 && $1 < 120 && $2 > 200 }
      }

      #expect(tinted.left == 0, "The names are on the left")
      #expect(tinted.right > 0, "The mark for the chosen language is on the right")
    }

    @Test("Only the reading language that can't be turned off has a gray name", arguments: [false, true])
    func lockedLanguageIsGray(isPrimary: Bool) async throws {
      let french = try #require(Language.allLanguages.first { $0.id == "fr" })
      let content = List {
        ContentLanguageRow(language: french, isSelected: true, isPrimary: isPrimary, onToggle: {})
      }

      let black = try await Self.show(content) { window in
        Self.pixels(in: window) { $0 < 60 && $1 < 60 && $2 < 60 }
      }

      #expect((black.left == 0) == isPrimary, "\(black.left) black pixels")
    }

    @Test("A row's title is translated, also beside a summary that already is")
    func rowTitleIsTranslated() throws {
      let summary = "Deutsch"
      let row = SettingsNavigationRow(title: "App Language", summary: summary, systemImage: "globe", family: .language)

      func picture(_ language: String) throws -> Data? {
        try UIImage(cgImage: drawnImage(of: row.environment(\.locale, Locale(identifier: language)))).pngData()
      }

      let english = try #require(try picture("en"))
      #expect(try #require(try picture("fr")) != english)
      #expect(try picture("en") == english, "The same row draws the same picture")
    }

    @Test(
      "The page behind a form is the theme's, not the system's", arguments: [ThemeManager.DarkThemeMode.dim, .black])
    func pageTakesTheThemeColor(mode: ThemeManager.DarkThemeMode) async throws {
      let theme = CatbirdThemeColors.resolve(colorScheme: .dark, darkThemeMode: mode)
      let page = theme.surfaceSRGB(.grouped)
      let form = SettingsForm { Text(verbatim: "One row") }.environment(\.catbirdTheme, theme)

      let (matching, total) = try await Self.show(form) { window -> (Int, Int)? in
        let halves = Self.pixels(in: window) { red, green, blue in
          abs(Double(red) - page.red * 255) <= 1.5 && abs(Double(green) - page.green * 255) <= 1.5
            && abs(Double(blue) - page.blue * 255) <= 1.5
        }
        return halves.map { ($0.left + $0.right, Int(window.bounds.width * window.bounds.height * 4)) }
      }

      #expect(matching > total * 3 / 4, "\(matching) of \(total) pixels")
    }

    @Test("A loading row is one line, with the spinner beside its text")
    func loadingRowIsOneLine() async throws {
      let form = Form {
        SettingsSection { ProgressView("Loading…") }
      }

      let (spinner, row) = try await Self.show(form) { window -> (CGRect, CGRect)? in
        let views = Self.descendants(of: window)
        guard let spinner = views.first(where: { $0 is UIActivityIndicatorView }), !spinner.bounds.isEmpty,
          let row = views.first(where: { $0 is UICollectionViewCell && spinner.isDescendant(of: $0) })
        else { return nil }
        return (spinner.convert(spinner.bounds, to: window), row.convert(row.bounds, to: window))
      }

      #expect(abs(spinner.midY - row.midY) < 1, "spinner \(spinner), row \(row)")
    }

    @Test("A progress bar with a title stays a bar")
    func progressBarStaysABar() async throws {
      let form = Form {
        SettingsSection {
          ProgressView(value: 0.4) { Text("Backing up…") }
        }
      }

      let hasSpinner = try await Self.show(form) { window -> Bool? in
        let views = Self.descendants(of: window)
        guard views.contains(where: { $0 is UICollectionViewCell }) else { return nil }
        return views.contains { $0 is UIActivityIndicatorView }
      }

      #expect(!hasSpinner)
    }

    // MARK: - Helpers

    private static func appState() async throws -> AppState {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://settings-style.invalid")))
      return AppState(userDID: "did:plc:settingsstyle", client: client, regulatoryChecker: NoAgePrompt())
    }

    private static let headerRole = AppTextRole.formSectionHeading

    private static func fontManager(style: String, size: String, boldText: Bool = false) -> FontManager {
      let fontManager = FontManager()
      fontManager.applyFontSettings(
        fontStyle: style, fontSize: size, lineSpacing: "normal", letterSpacing: "normal",
        dynamicTypeEnabled: false, maxDynamicTypeSize: "accessibility5", effectiveBoldText: boldText, notify: false)
      return fontManager
    }

    /// The font each part of a section inherits when the section is shown in a form.
    private static func fontsInSection(_ fontManager: FontManager) async throws -> [String: Font] {
      let fonts = FontLog()
      let form = Form {
        SettingsSection {
          FontReader(name: "row", log: fonts)
        } header: {
          FontReader(name: "header", log: fonts)
        } footer: {
          FontReader(name: "footer", log: fonts)
        }
      }
      .environment(\.fontManager, fontManager)
      return try await show(form) { _ in fonts.shown.count == 3 ? fonts.inherited : nil }
    }

    /// Shows `content` in a window until `read` finds what the test needs.
    private static func show<Content: View, Value>(
      _ content: Content, read: (UIWindow) -> Value?
    ) async throws -> Value {
      let window = UIWindow(windowScene: try await scene())
      window.overrideUserInterfaceStyle = .light
      window.rootViewController = UIHostingController(rootView: content)
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }
      var value = read(window)
      for _ in 0..<40 where value == nil {
        try await Task.sleep(for: .milliseconds(50))
        window.layoutIfNeeded()
        value = read(window)
      }
      return try #require(value, "The screen never showed what the test looks for")
    }

    /// The app's scene. On a simulator that has just started, it connects after the tests begin.
    private static func scene() async throws -> UIWindowScene {
      var scene: UIWindowScene?
      for _ in 0..<100 where scene == nil {
        scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if scene == nil { try await Task.sleep(for: .milliseconds(100)) }
      }
      return try #require(scene)
    }

    private static func descendants(of view: UIView) -> [UIView] {
      view.subviews + view.subviews.flatMap(descendants(of:))
    }

    /// The number of pixels of one color in each half of the window, or nil if it shows no rows yet.
    private static func pixels(
      in window: UIWindow, where matches: (_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool
    ) -> (left: Int, right: Int)? {
      guard descendants(of: window).contains(where: { $0 is UICollectionViewCell }) else { return nil }
      var drew = false
      let format = UIGraphicsImageRendererFormat()
      format.scale = 2
      format.preferredRange = .standard
      let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
        drew = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
      }
      guard drew, let drawing = image.cgImage else { return nil }
      let (width, height) = (drawing.width, drawing.height)
      var bytes = [UInt8](repeating: 0, count: width * height * 4)
      bytes.withUnsafeMutableBytes { buffer in
        CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )?.draw(drawing, in: CGRect(x: 0, y: 0, width: width, height: height))
      }
      var (left, right) = (0, 0)
      for pixel in 0..<(width * height)
      where matches(bytes[pixel * 4], bytes[pixel * 4 + 1], bytes[pixel * 4 + 2]) {
        if pixel % width < width / 2 { left += 1 } else { right += 1 }
      }
      return (left, right)
    }

    /// The name of the type or extension that starts on this line, if it is one of the outermost ones.
    private static func declaredType(_ line: Substring, indent: String) -> Substring? {
      guard line.hasPrefix(indent) else { return nil }
      return line.dropFirst(indent.count)
        .prefixMatch(of: /(?:\w+ )*(?:struct|class|enum|extension) (\w+)/)?.1
    }

    /// The files in the Settings folder, and the screens elsewhere that Settings opens.
    private static func settingsFiles() throws -> [URL] {
      let features = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Catbird/Features")
      let folder = try #require(
        FileManager.default.enumerator(at: features.appending(path: "Settings"), includingPropertiesForKeys: nil))
      let elsewhere = [
        "Chat/Views/ChatSettingsView.swift", "Feed/Views/FeedFilterSettingsView.swift",
        "Feed/Views/MuteWordsSettingsView.swift", "Intelligence/Views/SmartFiltersManagementView.swift",
        "Moderation/Views/DefaultPostInteractionSettingsView.swift", "Moderation/Views/VerificationSettingsView.swift",
        "Notifications/Views/ActivitySubscriptionsView.swift"
      ]
      return folder.compactMap { $0 as? URL }
        // Built for the Mac only, where Settings keeps the system's smaller sizes.
        .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "MacOSSettingsView.swift" }
        + elsewhere.map { features.appending(path: $0) }
    }

    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal {
        PlatformAgeSignal(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
      }
      @MainActor func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }
  }

  private final class FontLog {
    var inherited: [String: Font] = [:]
    var shown: Set<String> = []
  }

  /// Notes the font it inherits from the views around it.
  private struct FontReader: View {
    let name: String
    let log: FontLog
    @Environment(\.font) private var font

    var body: some View {
      Text(verbatim: noted())
    }

    private func noted() -> String {
      log.shown.insert(name)
      log.inherited[name] = font
      return name
    }
  }
#endif
