import XCTest

extension XCUIElement {
  /// Accessibility frames can lose a few floating-point digits when converted
  /// from screen coordinates. Keep the tolerance far below one physical pixel.
  @MainActor
  func assertCommunityHitTarget(file: StaticString = #filePath, line: UInt = #line) {
    let size = frame.size
    let minimum: CGFloat = 44
    let tolerance: CGFloat = 0.000_001
    XCTAssertGreaterThanOrEqual(size.width, minimum - tolerance, "Width of \(identifier)", file: file, line: line)
    XCTAssertGreaterThanOrEqual(size.height, minimum - tolerance, "Height of \(identifier)", file: file, line: line)
  }
}
