import SwiftUI
import Testing
@testable import Catbird

@MainActor
@Suite("Avatar fallback")
struct CatbirdAvatarFallbackTests {
  struct Account: CustomTestStringConvertible, Sendable {
    let displayName: String?
    let handle: String?
    let initial: String?

    var testDescription: String { "\(displayName ?? "nil") / \(handle ?? "nil")" }
  }

  @Test(
    "The initial is the first letter or number of the name, else of the handle",
    arguments: [
      Account(displayName: "alice rivera", handle: "zed.test", initial: "A"),
      Account(displayName: "7th Street", handle: "zed.test", initial: "7"),
      Account(displayName: "🌸 Mika", handle: "zed.test", initial: "M"),
      Account(displayName: "\u{202A}Noor", handle: "zed.test", initial: "N"),
      Account(displayName: "早苗", handle: "zed.test", initial: "早"),
      Account(displayName: "🌸🌿", handle: "zed.test", initial: "🌸"),
      Account(displayName: "\u{200E}\u{200F}", handle: "kai.test", initial: "K"),
      Account(displayName: "   ", handle: "kai.test", initial: "K"),
      Account(displayName: "", handle: "@kai.test", initial: "K"),
      Account(displayName: nil, handle: "kai.test", initial: "K"),
      Account(displayName: " ", handle: nil, initial: nil),
      Account(displayName: nil, handle: nil, initial: nil)
    ])
  func initial(for account: Account) {
    #expect(
      CatbirdAvatar.fallbackInitial(displayName: account.displayName, handle: account.handle) == account.initial)
  }

  @Test("The color belongs to the account, so it survives a new name or handle")
  func colorFollowsDID() {
    let before = CatbirdAvatar.fallbackSeed(did: "did:plc:alice", displayName: "Alice", handle: "alice.test")
    let after = CatbirdAvatar.fallbackSeed(did: "did:plc:alice", displayName: "Al", handle: "al.example")
    #expect(before == "did:plc:alice")
    #expect(before == after)
  }

  #if os(iOS)
    @Test("Feed rows draw the same colors as the SwiftUI screens", arguments: AccentColorOption.allCases)
    func feedRowColorsMatchSwiftUI(accent: AccentColorOption) throws {
      let seed = try #require(
        (0..<500).map { "did:plc:\($0)" }.first { CatbirdAvatar.fallbackPalette(seed: $0) == accent })
      let colors = CatbirdAvatar.fallbackUIColors(seed: seed)

      for scheme in [ColorScheme.light, .dark] {
        for isHighContrast in [false, true] {
          for darkThemeMode in [ThemeManager.DarkThemeMode.dim, .black] {
            let theme = CatbirdThemeColors.resolve(
              colorScheme: scheme, darkThemeMode: darkThemeMode, accent: accent, isHighContrast: isHighContrast)
            let traits = UITraitCollection {
              $0.userInterfaceStyle = scheme == .dark ? .dark : .light
              $0.accessibilityContrast = isHighContrast ? .high : .normal
            }
            let context = "\(accent) \(scheme) \(darkThemeMode) high contrast: \(isHighContrast)"
            #expect(
              components(colors.disc.resolvedColor(with: traits)) == components(UIColor(theme.accentChrome)),
              "disc, \(context)")
            #expect(
              components(colors.letter.resolvedColor(with: traits)) == components(UIColor(theme.onAccent)),
              "letter, \(context)")
          }
        }
      }
    }

    @Test("The initial keeps its size when the text size grows, because the disc does")
    func initialKeepsItsSize() throws {
      let previous = FontManager.overrideContentSizeCategory
      defer { FontManager.overrideContentSizeCategory = previous }
      let largest = UIContentSizeCategory.accessibilityExtraExtraExtraLarge

      let avatar = CatbirdAvatarFallback(did: "did:plc:alice", displayName: "Alice", handle: nil, size: AvatarSize.lg)
      #expect(try picture(of: avatar, at: .large) == picture(of: avatar, at: largest))

      // Ordinary text does grow here, so the avatars would differ if their initial grew.
      let text = Text(verbatim: "A").appFont(size: 20, relativeTo: .body)
      #expect(try picture(of: text, at: .large) != picture(of: text, at: largest))
    }

    private func picture(of content: some View, at category: UIContentSizeCategory) throws -> Data {
      FontManager.overrideContentSizeCategory = category
      let renderer = ImageRenderer(
        content: content.frame(width: AvatarSize.lg, height: AvatarSize.lg).environment(\.fontManager, FontManager()))
      return try #require(renderer.uiImage?.pngData())
    }

    /// Red, green, blue and alpha in whole 8-bit steps.
    private func components(_ color: UIColor) -> [Int] {
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
      return [red, green, blue, alpha].map { Int(($0 * 255).rounded()) }
    }
  #endif
}
