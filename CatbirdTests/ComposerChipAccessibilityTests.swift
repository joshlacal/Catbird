#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Composer chip actions", .serialized)
  struct ComposerChipAccessibilityTests {
    @Test("Each selected tag and language has a single, named removal target", arguments: [false, true])
    func removeActions(rightToLeft: Bool) async throws {
      let restore = AppAccessibility.enable()
      defer { restore() }
      let language = LanguageCodeContainer(languageCode: "en")
      let locale = Locale(identifier: "en")
      let strip = ComposerChipsStrip(
        outlineTags: ["i"], selectedLanguages: [language], selectedLabels: [],
        interactionSettings: PostInteractionSettingsState(), suggestedLanguage: nil, hasText: true,
        onRemoveTag: { _ in }, onToggleLanguage: { _ in }, onApplySuggestedLanguage: {},
        onEditInteractionSettings: {}, onEditLabels: {}
      )
      .environment(\.locale, locale)
      .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
      .dynamicTypeSize(rightToLeft ? .accessibility3 : .xSmall)

      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let host = UIHostingController(rootView: strip)
      window.rootViewController = host
      window.isHidden = false
      defer { window.isHidden = true }

      let deadline = ContinuousClock.now.advanced(by: .seconds(4))
      var buttons: [AppAccessibility.Element]
      repeat {
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        buttons = AppAccessibility.elements(in: host.view).filter { $0.traits.contains(.button) }
      } while buttons.count < 2 && ContinuousClock.now < deadline

      let tag = "i"
      let name = ComposerChipsStrip.languageDisplayName(language, locale: locale)
      let labels = [String(localized: "Hashtag \(tag)"), String(localized: "Language \(name)")]
      let expected = Set(labels.map { String(localized: "Remove \($0)") })
      #expect(buttons.count == 2)
      #expect(Set(buttons.compactMap(\.label)) == expected)
      for button in buttons {
        #expect(min(button.frame.width, button.frame.height) >= ControlHeight.minHitTarget)
      }
      if buttons.count == 2 { #expect(!buttons[0].frame.intersects(buttons[1].frame)) }
    }
  }
#endif
