import Testing

@testable import Catbird

@Suite("Community settings destinations")
struct CommunitySettingsCatalogTests {
  private func controls(matching query: String) -> [String] {
    SettingsCatalog.search(query).filter { $0.target.screen == .intelligenceOnboarding }
      .compactMap { $0.target.control?.rawValue }
  }

  @Test("Browsing, setup and feed search each have one destination")
  func distinctDestinations() {
    let controls = SettingsCatalog.entries.filter { $0.target.screen == .intelligenceOnboarding }
      .compactMap { $0.target.control?.rawValue }
    #expect(controls.sorted() == ["intel.feedStorefront", "intel.sceneExplorer", "intel.startingLineup"])
    #expect(self.controls(matching: "saved communities") == ["intel.sceneExplorer"])
    #expect(self.controls(matching: "suggestions") == ["intel.startingLineup"])
    #expect(self.controls(matching: "feed directory") == ["intel.feedStorefront"])
  }

  @Test("Community suggestions do not advertise unsupported pace or repost controls")
  func unsupportedControls() {
    #expect(controls(matching: "pace").isEmpty)
    #expect(controls(matching: "repost tamer").isEmpty)
    #expect(controls(matching: "taste duels").isEmpty)
  }
}
