import Testing

@testable import Catbird

@Suite("FeedsStartPageLayoutMetrics")
struct FeedsStartPageLayoutMetricsTests {
  @Test("Feed start icons use eighty percent of available card width")
  func feedStartIconScale() {
    #expect(FeedsStartPageLayoutMetrics.iconSize(itemWidth: 50) == 64)
    #expect(FeedsStartPageLayoutMetrics.iconSize(itemWidth: 100) == 80)
    #expect(FeedsStartPageLayoutMetrics.iconSize(itemWidth: 200) == 110)
  }
}
