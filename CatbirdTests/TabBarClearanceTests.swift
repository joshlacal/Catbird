import CoreGraphics
import Testing
@testable import Catbird

@Suite("Floating controls rest on the tab bar")
struct TabBarClearanceTests {
  // iPhone 16 Pro Max-sized window with the iOS 26 floating tab bar platter.
  private let window = CGRect(x: 0, y: 0, width: 440, height: 956)
  private let tabBar = CGRect(x: 21, y: 873, width: 398, height: 62)
  private let homeIndicator: CGFloat = 34

  @Test("No correction when the safe-area edge already sits on the tab bar")
  func noCorrectionWhenEdgeMatchesTabBar() {
    let correction = TabBarClearance.downwardCorrection(
      safeEdgeY: tabBar.minY,
      windowBounds: window,
      tabBarFrame: tabBar,
      windowSafeBottom: homeIndicator,
      keyboardVisible: false
    )
    #expect(correction == 0)
  }

  @Test("An edge a tab bar's height too high moves down onto the bar")
  func inflatedEdgeMovesDownToTabBar() {
    let correction = TabBarClearance.downwardCorrection(
      safeEdgeY: tabBar.minY - 49,
      windowBounds: window,
      tabBarFrame: tabBar,
      windowSafeBottom: homeIndicator,
      keyboardVisible: false
    )
    #expect(correction == 49)
  }

  @Test("Never moves a control up, even when the tab bar frame is tall")
  func neverMovesUp() {
    let tallBar = CGRect(x: 21, y: 800, width: 398, height: 135)
    let correction = TabBarClearance.downwardCorrection(
      safeEdgeY: tabBar.minY,
      windowBounds: window,
      tabBarFrame: tallBar,
      windowSafeBottom: homeIndicator,
      keyboardVisible: false
    )
    #expect(correction == 0)
  }

  @Test("No correction without a bottom tab bar or while the keyboard is up")
  func noCorrectionWithoutBottomBarOrWithKeyboard() {
    let inflatedEdge = tabBar.minY - 49
    let iPadTopBar = CGRect(x: 300, y: 24, width: 400, height: 50)
    for frame in [nil, iPadTopBar, CGRect.zero] as [CGRect?] {
      #expect(TabBarClearance.downwardCorrection(
        safeEdgeY: inflatedEdge,
        windowBounds: window,
        tabBarFrame: frame,
        windowSafeBottom: homeIndicator,
        keyboardVisible: false
      ) == 0)
    }
    #expect(TabBarClearance.downwardCorrection(
      safeEdgeY: inflatedEdge,
      windowBounds: window,
      tabBarFrame: tabBar,
      windowSafeBottom: homeIndicator,
      keyboardVisible: true
    ) == 0)
  }

  @Test("A bar sliding away never drops a control into the home indicator")
  func keepsHomeIndicatorClear() {
    let slidingBar = CGRect(x: 21, y: 940, width: 398, height: 62)
    let correction = TabBarClearance.downwardCorrection(
      safeEdgeY: tabBar.minY,
      windowBounds: window,
      tabBarFrame: slidingBar,
      windowSafeBottom: homeIndicator,
      keyboardVisible: false
    )
    #expect(correction == (window.maxY - homeIndicator) - tabBar.minY)
  }
}
