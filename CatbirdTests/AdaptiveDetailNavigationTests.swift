#if os(iOS)
  import CoreGraphics
  import Testing
  @testable import Catbird

  @Suite(.serialized)
  @MainActor
  struct AdaptiveDetailNavigationTests {
  // MARK: - AdaptiveDetailLayout

  @Test func narrowWidthsDoNotFitTwoPanes() {
    for width: CGFloat in [0, 320, 390, 430, 669, 799] {
      let layout = AdaptiveDetailLayout(width: width)
      #expect(!layout.fitsTwoPanes)
      #expect(layout.foldWidth == 0)
    }
  }

  @Test func wideWidthsSplitEquallyWithoutFold() {
    let exactThreshold = AdaptiveDetailLayout(width: 800)
    #expect(exactThreshold.fitsTwoPanes)
    #expect(exactThreshold.listWidth == 400)
    #expect(exactThreshold.foldWidth == 0)

    let oddWidth = AdaptiveDetailLayout(width: 867)
    #expect(oddWidth.fitsTwoPanes)
    #expect(oddWidth.listWidth == 433)
    #expect(oddWidth.foldWidth == 0)

    let ipadLandscape = AdaptiveDetailLayout(width: 1194)
    #expect(ipadLandscape.fitsTwoPanes)
    #expect(ipadLandscape.listWidth == 597)
    #expect(ipadLandscape.foldWidth == 0)
  }

  @Test func inactiveDivisionWithMarginsCollapsesToFoldCentreline() {
    // On a flat unfolded iPhone Duo, `reservedRegions(kind: .division, options: .includeInactive)`
    // reports `isActive == false` with a 41pt `frame` (including interactive margins) centred at
    // x = 475.5pt. The split must align to the centreline with a hairline (0pt fold gap).
    let flatDuoDivision = AdaptiveDetailDivision(
      frame: CGRect(x: 455, y: 0, width: 41, height: 669),
      isActive: false
    )
    let layout = AdaptiveDetailLayout(width: 867, division: flatDuoDivision)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 475)
    #expect(layout.foldWidth == 0)
  }

  @Test func activeDivisionReservesCurvedHingeWidth() {
    // When the iPhone Duo is partly folded, `isActive == true` and the full 41pt
    // division strip is reserved between the two panes.
    let bentDuoDivision = AdaptiveDetailDivision(
      frame: CGRect(x: 455, y: 0, width: 41, height: 669),
      isActive: true
    )
    let layout = AdaptiveDetailLayout(width: 867, division: bentDuoDivision)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 455)
    #expect(layout.foldWidth == 41)
  }

  @Test func flatCentredFoldOnHalfPointPreservesZeroFoldWidth() {
    let rawFlatFold = CGRect(x: 475.5, y: 0, width: 0, height: 669)
    let layout = AdaptiveDetailLayout(width: 867, fold: rawFlatFold)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 475)
    #expect(layout.foldWidth == 0)
  }

  @Test func partlyFoldedCentredHingeRoundsOutward() {
    let rawCurvedFold = CGRect(x: 468.2, y: 0, width: 14.6, height: 669)
    let layout = AdaptiveDetailLayout(width: 867, fold: rawCurvedFold)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 468)
    #expect(layout.foldWidth == 15)
  }

  @Test func offCentreVerticalFoldFallsBackToEqualSplit() {
    let leadingEdgeFold = CGRect(x: 200, y: 0, width: 12, height: 669)
    let trailingEdgeFold = CGRect(x: 680, y: 0, width: 12, height: 669)

    let leadingLayout = AdaptiveDetailLayout(width: 867, fold: leadingEdgeFold)
    #expect(leadingLayout.listWidth == 433)
    #expect(leadingLayout.foldWidth == 0)

    let trailingLayout = AdaptiveDetailLayout(width: 867, fold: trailingEdgeFold)
    #expect(trailingLayout.listWidth == 433)
    #expect(trailingLayout.foldWidth == 0)
  }

  @Test func horizontalFoldIsIgnored() {
    let flatHorizontal = AdaptiveDetailDivision(frame: CGRect(x: 0, y: 475.5, width: 867, height: 0), isActive: false)
    let curvedHorizontal = AdaptiveDetailDivision(frame: CGRect(x: 0, y: 470, width: 867, height: 14), isActive: true)

    #expect(AdaptiveDetailLayout.selectVerticalFold(from: [flatHorizontal, curvedHorizontal], containerWidth: 867) == nil)

    let layout = AdaptiveDetailLayout(width: 867, division: curvedHorizontal)
    #expect(layout.listWidth == 433)
    #expect(layout.foldWidth == 0)
  }

  @Test func selectVerticalFoldPrefersCentredDivision() {
    let offCentre = AdaptiveDetailDivision(frame: CGRect(x: 120, y: 0, width: 8, height: 669), isActive: true)
    let horizontal = AdaptiveDetailDivision(frame: CGRect(x: 0, y: 330, width: 867, height: 8), isActive: true)
    let centred = AdaptiveDetailDivision(frame: CGRect(x: 455, y: 0, width: 41, height: 669), isActive: false)

    let chosen = AdaptiveDetailLayout.selectVerticalFold(
      from: [offCentre, horizontal, centred],
      containerWidth: 867
    )

    #expect(chosen == CGRect(x: 475, y: 0, width: 0, height: 669))
  }

  @Test func nonFiniteAndBoundaryInputsStaySafe() {
    let nanLayout = AdaptiveDetailLayout(
      width: CGFloat.nan,
      fold: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 600)
    )
    #expect(!nanLayout.fitsTwoPanes)
    #expect(nanLayout.listWidth == 0)
    #expect(nanLayout.foldWidth == 0)

    let fullWidthFold = CGRect(x: 0, y: 0, width: 867, height: 900)
    let boundaryLayout = AdaptiveDetailLayout(width: 867, fold: fullWidthFold)
      #expect(boundaryLayout.listWidth == 433)
      #expect(boundaryLayout.foldWidth == 0)
    }
  }
#endif
