import Foundation
import Testing

@Suite("Loading ellipsis typography")
struct LoadingEllipsisConsistencyTests {
  @Test("Audited loading status views use typographic ellipses instead of ASCII three dots")
  func auditedLoadingViewsUseTypographicEllipsis() throws {
    let catbirdRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Catbird")
    let files = [
      "Core/UI/ErrorStateView.swift",
      "Features/Circles/Views/CircleDetailView.swift",
      "Features/Circles/Views/CirclesFeedView.swift",
      "Features/Feed/Services/ShareToChatActivity.swift",
      "Features/MLSChat/Views/Components/MLSPostPickerView.swift",
      "Features/RepositoryBrowser/Views/ConnectionsView.swift",
      "Features/RepositoryBrowser/Views/RepositoryBrowserView.swift",
      "Features/RepositoryBrowser/Views/RepositoryDetailView.swift",
      "Features/RepositoryBrowser/Views/TimelineView.swift"
    ]
    for relativePath in files {
      let source = try String(contentsOf: catbirdRoot.appending(path: relativePath), encoding: .utf8)
      let hasASCIIEllipsis = source.contains(/(?:Text|ProgressView|LoadingStateView)\([^)\n]*"Loading[^"\n]*\.\.\."/)
      #expect(!hasASCIIEllipsis, "\(relativePath) still contains ASCII '...' in a loading label")
    }
  }

  @Test("Migrated loading ellipsis keys preserve 39-locale translations in Localizable.xcstrings")
  func migratedLoadingKeysPreserveLocalizations() throws {
    let xcstringsURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Catbird/Resources/Localizable.xcstrings")
    let data = try Data(contentsOf: xcstringsURL)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let strings = try #require(json["strings"] as? [String: [String: Any]])
    let expectedKeys = [
      "Loading…",
      "Loading %@…",
      "Loading Circles…",
      "Loading secure conversations…",
      "Loading your posts…",
      "Loading connections…",
      "Loading repositories…",
      "Loading Repository…",
      "Loading detailed statistics…",
      "Loading posts…"
    ]
    for key in expectedKeys {
      let entry = try #require(strings[key], "Missing Localizable.xcstrings key: \(key)")
      let localizations = try #require(entry["localizations"] as? [String: Any])
      #expect(localizations.count >= 39, "\(key) has only \(localizations.count) localizations")
    }
  }
}
