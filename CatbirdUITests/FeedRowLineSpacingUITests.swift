import XCTest

/// "Tight" shortens every post of the feed. Each measurement launches the offline feed fixture and reads
/// each post's height, scrolling until enough posts are read.
@MainActor
final class FeedRowLineSpacingUITests: XCTestCase {
  private static let minimumSharedRows = 12
  /// Posts read per launch before the measurement stops scrolling.
  private static let postsToMeasure = 16
  private static let maximumScrolls = 30

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Posts by identifier: their tops relative to the first post's top, and their heights.
  private struct RowFrames {
    var tops: [String: CGFloat] = [:]
    var heights: [String: CGFloat] = [:]
  }

  private func measure(lineSpacing: String) throws -> RowFrames {
    let app = XCUIApplication()
    app.launchArguments = [
      "--feed-perf-fixture", "--feed-perf-content=mixed", "--feed-perf-count=40",
      "--feed-perf-line-spacing=\(lineSpacing)", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    app.launch()
    defer { app.terminate() }

    let feed = app.collectionViews.firstMatch
    XCTAssertTrue(feed.waitForExistence(timeout: 60), "The feed fixture should load")
    let firstPost = feed.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'post.' AND identifier ENDSWITH '/perf0'")).firstMatch
    XCTAssertTrue(firstPost.waitForExistence(timeout: 30), "The first post should be shown")

    var frames = RowFrames()
    for pass in 0...Self.maximumScrolls {
      let snapshot = try feed.snapshot()
      var posts: [Post] = []
      Self.collectPosts(in: snapshot, into: &posts)
      // Tops are relative to the first post: on the first screen directly, after a scroll through
      // any post already measured.
      let offset: CGFloat?
      if pass == 0 {
        offset = posts.first { $0.identifier.hasSuffix("/perf0") }.map { -$0.frame.minY }
      } else {
        offset = posts.lazy.compactMap { post in frames.tops[post.identifier].map { $0 - post.frame.minY } }.first
      }
      let shift = try XCTUnwrap(
        offset, "pass \(pass) shares no post with the posts already measured; it shows \(Self.describe(posts))")
      for post in posts where frames.tops[post.identifier] == nil {
        frames.tops[post.identifier] = post.frame.minY + shift
        frames.heights[post.identifier] = post.frame.height
      }
      if frames.tops.count >= Self.postsToMeasure { break }
      // Half a screen at a time, held at the end so the feed does not coast: every screen
      // shares posts with the one before it.
      feed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(
        forDuration: 0.05, thenDragTo: feed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    return frames
  }

  private struct Post {
    let identifier: String
    let frame: CGRect
  }

  /// Elements identified `post.<uri>`: a cell's content view, or one post of a thread row, inset from the
  /// row's edges. The outermost element of each identifier is kept.
  private static func collectPosts(in snapshot: XCUIElementSnapshot, into posts: inout [Post]) {
    if snapshot.identifier.hasPrefix("post."), !posts.contains(where: { $0.identifier == snapshot.identifier }) {
      posts.append(Post(identifier: snapshot.identifier, frame: snapshot.frame))
    }
    for child in snapshot.children {
      collectPosts(in: child, into: &posts)
    }
  }

  private static func describe(_ posts: [Post]) -> [String] {
    posts.map { "\(name($0.identifier)) \($0.frame)" }
  }

  private static func name(_ identifier: String) -> String {
    identifier.split(separator: "/").last.map(String.init) ?? identifier
  }

  func testTightShortensEveryPost() throws {
    guard #available(iOS 26.0, *) else {
      throw XCTSkip("Tight line spacing is offered from iOS 26; earlier systems draw it as Normal")
    }
    let tight = try measure(lineSpacing: "tight")
    let normal = try measure(lineSpacing: "normal")
    let shared = tight.heights.keys.filter { normal.heights[$0] != nil }
    var unchanged: [String] = []
    for identifier in shared.sorted() {
      let tightHeight = try XCTUnwrap(tight.heights[identifier])
      let normalHeight = try XCTUnwrap(normal.heights[identifier])
      print("TIGHTENS \(Self.name(identifier)) tight \(tightHeight) normal \(normalHeight)")
      if tightHeight >= normalHeight { unchanged.append(Self.name(identifier)) }
    }
    XCTAssertGreaterThanOrEqual(shared.count, Self.minimumSharedRows, "too few posts measured at both spacings")
    XCTAssertTrue(unchanged.isEmpty, "\(unchanged.count) posts are not shorter at Tight: \(unchanged)")
  }
}
