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
}
