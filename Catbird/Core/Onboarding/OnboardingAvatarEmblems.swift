import CatbirdBrand
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Bespoke Catbird Vector Emblems

/// Original Catbird-owned geometric avatar emblems drawn purely with SwiftUI `Path`.
/// Zero SF Symbols and zero Apple Emoji are used in emblem artwork or exported avatar images.
public enum OnboardingAvatarEmblem: String, CaseIterable, Identifiable, Sendable, Hashable {
  case catbird
  case crescent
  case sunburst
  case fourPointStar
  case leaf
  case wave
  case mountain
  case prism
  case bolt
  case blossom
  case heart
  case vinyl
  case comet
  case paw
  case compass
  case cloud

  public var id: String { rawValue }

  /// Clean localized name for VoiceOver and accessibility labels.
  public var localizedName: LocalizedStringResource {
    switch self {
    case .catbird:
      LocalizedStringResource("Catbird", comment: "Avatar emblem accessibility name.")
    case .crescent:
      LocalizedStringResource("Crescent Moon", comment: "Avatar emblem accessibility name.")
    case .sunburst:
      LocalizedStringResource("Sunburst", comment: "Avatar emblem accessibility name.")
    case .fourPointStar:
      LocalizedStringResource("Four-Point Star", comment: "Avatar emblem accessibility name.")
    case .leaf:
      LocalizedStringResource("Leaf", comment: "Avatar emblem accessibility name.")
    case .wave:
      LocalizedStringResource("Ocean Wave", comment: "Avatar emblem accessibility name.")
    case .mountain:
      LocalizedStringResource("Mountain Peaks", comment: "Avatar emblem accessibility name.")
    case .prism:
      LocalizedStringResource("Prism Gem", comment: "Avatar emblem accessibility name.")
    case .bolt:
      LocalizedStringResource("Lightning Bolt", comment: "Avatar emblem accessibility name.")
    case .blossom:
      LocalizedStringResource("Blossom", comment: "Avatar emblem accessibility name.")
    case .heart:
      LocalizedStringResource("Heart", comment: "Avatar emblem accessibility name.")
    case .vinyl:
      LocalizedStringResource("Vinyl Record", comment: "Avatar emblem accessibility name.")
    case .comet:
      LocalizedStringResource("Comet", comment: "Avatar emblem accessibility name.")
    case .paw:
      LocalizedStringResource("Paw Print", comment: "Avatar emblem accessibility name.")
    case .compass:
      LocalizedStringResource("Compass", comment: "Avatar emblem accessibility name.")
    case .cloud:
      LocalizedStringResource("Cloud", comment: "Avatar emblem accessibility name.")
    }
  }

  /// Renders the emblem's vector geometry inside the largest centered square of `rect`.
  /// Always fill with `FillStyle(eoFill: true)` / `.evenOdd` so interior cutouts render cleanly.
  public func path(in rect: CGRect) -> Path {
    let canvas = SquareCanvas(rect: rect)
    switch self {
    case .catbird:
      return Self.catbirdPath(in: canvas)
    case .crescent:
      return Self.crescentPath(in: canvas)
    case .sunburst:
      return Self.sunburstPath(in: canvas)
    case .fourPointStar:
      return Self.fourPointStarPath(in: canvas)
    case .leaf:
      return Self.leafPath(in: canvas)
    case .wave:
      return Self.wavePath(in: canvas)
    case .mountain:
      return Self.mountainPath(in: canvas)
    case .prism:
      return Self.prismPath(in: canvas)
    case .bolt:
      return Self.boltPath(in: canvas)
    case .blossom:
      return Self.blossomPath(in: canvas)
    case .heart:
      return Self.heartPath(in: canvas)
    case .vinyl:
      return Self.vinylPath(in: canvas)
    case .comet:
      return Self.cometPath(in: canvas)
    case .paw:
      return Self.pawPath(in: canvas)
    case .compass:
      return Self.compassPath(in: canvas)
    case .cloud:
      return Self.cloudPath(in: canvas)
    }
  }
}

/// SwiftUI `Shape` wrapper for any `OnboardingAvatarEmblem`.
public struct OnboardingAvatarEmblemShape: Shape, Sendable {
  public let emblem: OnboardingAvatarEmblem

  public init(emblem: OnboardingAvatarEmblem) {
    self.emblem = emblem
  }

  public func path(in rect: CGRect) -> Path {
    emblem.path(in: rect)
  }
}

// MARK: - Normalized Path Geometry

private extension OnboardingAvatarEmblem {
  struct SquareCanvas {
    let originX: CGFloat
    let originY: CGFloat
    let side: CGFloat

    init(rect: CGRect) {
      let s = min(rect.width, rect.height)
      self.side = s
      self.originX = rect.midX - s * 0.5
      self.originY = rect.midY - s * 0.5
    }

    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: originX + x * side, y: originY + y * side)
    }

    func len(_ value: CGFloat) -> CGFloat {
      value * side
    }
  }

  /// Circle-circle intersection points in top-left canvas coordinates.
  static func circleIntersections(
    c1: CGPoint,
    r1: CGFloat,
    c2: CGPoint,
    r2: CGFloat
  ) -> (CGPoint, CGPoint)? {
    let dx = c2.x - c1.x
    let dy = c2.y - c1.y
    let d = hypot(dx, dy)
    guard d > 1e-6, d < r1 + r2, d > abs(r1 - r2) else { return nil }
    let a = (r1 * r1 - r2 * r2 + d * d) / (2 * d)
    let hSq = max(0, r1 * r1 - a * a)
    let h = sqrt(hSq)
    let xm = c1.x + a * dx / d
    let ym = c1.y + a * dy / d
    let rx = -dy * (h / d)
    let ry = dx * (h / d)
    return (
      CGPoint(x: xm + rx, y: ym + ry),
      CGPoint(x: xm - rx, y: ym - ry)
    )
  }

  static func addRotatedCapsule(
    to path: inout Path,
    center: CGPoint,
    length: CGFloat,
    thickness: CGFloat,
    angle: CGFloat
  ) {
    let rect = CGRect(x: -length * 0.5, y: -thickness * 0.5, width: length, height: thickness)
    let capsule = Path(
      roundedRect: rect,
      cornerSize: CGSize(width: thickness * 0.5, height: thickness * 0.5),
      style: .continuous
    )
    let transform = CGAffineTransform(translationX: center.x, y: center.y)
      .rotated(by: angle)
    path.addPath(capsule.applying(transform))
  }

  static func addRotatedEllipse(
    to path: inout Path,
    center: CGPoint,
    rx: CGFloat,
    ry: CGFloat,
    angle: CGFloat
  ) {
    let rect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)
    let ellipse = Path(ellipseIn: rect)
    let transform = CGAffineTransform(translationX: center.x, y: center.y)
      .rotated(by: angle)
    path.addPath(ellipse.applying(transform))
  }

  static func addFourPointSparkle(
    to path: inout Path,
    center: CGPoint,
    outerRadius: CGFloat,
    innerControlRatio: CGFloat
  ) {
    let top = CGPoint(x: center.x, y: center.y - outerRadius)
    let right = CGPoint(x: center.x + outerRadius, y: center.y)
    let bottom = CGPoint(x: center.x, y: center.y + outerRadius)
    let left = CGPoint(x: center.x - outerRadius, y: center.y)
    let c = outerRadius * innerControlRatio

    path.move(to: top)
    path.addQuadCurve(to: right, control: CGPoint(x: center.x + c, y: center.y - c))
    path.addQuadCurve(to: bottom, control: CGPoint(x: center.x + c, y: center.y + c))
    path.addQuadCurve(to: left, control: CGPoint(x: center.x - c, y: center.y + c))
    path.addQuadCurve(to: top, control: CGPoint(x: center.x - c, y: center.y - c))
    path.closeSubpath()
  }

  // 1. Catbird — Iconic right-facing Catbird silhouette with circular eye cutout (evenOdd)
  static func catbirdPath(in c: SquareCanvas) -> Path {
    var path = Path()
    // Normalized from Catbird's brand silhouette proportions (facing right, beak right).
    path.move(to: c.pt(0.44, 0.21))
    path.addCurve(
      to: c.pt(0.71, 0.43),
      control1: c.pt(0.58, 0.22),
      control2: c.pt(0.67, 0.32)
    )
    // Crisp pointed beak extending right
    path.addLine(to: c.pt(0.92, 0.495))
    path.addLine(to: c.pt(0.725, 0.585))
    // Rounded throat and chest flowing into soft back silhouette
    path.addCurve(
      to: c.pt(0.56, 0.79),
      control1: c.pt(0.70, 0.71),
      control2: c.pt(0.65, 0.79)
    )
    path.addCurve(
      to: c.pt(0.14, 0.60),
      control1: c.pt(0.39, 0.79),
      control2: c.pt(0.22, 0.72)
    )
    path.addCurve(
      to: c.pt(0.12, 0.40),
      control1: c.pt(0.08, 0.52),
      control2: c.pt(0.08, 0.45)
    )
    path.addCurve(
      to: c.pt(0.44, 0.21),
      control1: c.pt(0.17, 0.30),
      control2: c.pt(0.29, 0.20)
    )
    path.closeSubpath()

    // Eye cutout (punched cleanly through via evenOdd fill)
    let eyeRadius = c.len(0.086)
    let eyeCenter = c.pt(0.395, 0.405)
    path.addEllipse(
      in: CGRect(
        x: eyeCenter.x - eyeRadius,
        y: eyeCenter.y - eyeRadius,
        width: eyeRadius * 2,
        height: eyeRadius * 2
      )
    )
    return path
  }

  // 2. Crescent Moon + Companion Star
  static func crescentPath(in c: SquareCanvas) -> Path {
    var path = Path()
    let c1 = c.pt(0.47, 0.52)
    let r1 = c.len(0.37)
    let c2 = c.pt(0.61, 0.42)
    let r2 = c.len(0.30)

    if let (pA, pB) = circleIntersections(c1: c1, r1: r1, c2: c2, r2: r2) {
      // Pick upper intersection first, lower second (in top-left coordinates y grows downward).
      let upper = pA.y < pB.y ? pA : pB
      let lower = pA.y < pB.y ? pB : pA

      let startOuter = atan2(upper.y - c1.y, upper.x - c1.x)
      let endOuter = atan2(lower.y - c1.y, lower.x - c1.x)
      let startInner = atan2(lower.y - c2.y, lower.x - c2.x)
      let endInner = atan2(upper.y - c2.y, upper.x - c2.x)

      // Outer arc goes counter-clockwise (through left belly of moon) in screen coords (clockwise: true in SwiftUI flips visually; verified by angle sweep).
      path.addArc(
        center: c1,
        radius: r1,
        startAngle: .radians(startOuter),
        endAngle: .radians(endOuter),
        clockwise: true
      )
      path.addArc(
        center: c2,
        radius: r2,
        startAngle: .radians(startInner),
        endAngle: .radians(endInner),
        clockwise: false
      )
      path.closeSubpath()
    }

    // Companion 4-point star nestled in the hollow
    addFourPointSparkle(
      to: &path,
      center: c.pt(0.73, 0.27),
      outerRadius: c.len(0.115),
      innerControlRatio: 0.22
    )
    return path
  }

  // 3. Sunburst — Central disc with 8 clean rounded rays
  static func sunburstPath(in c: SquareCanvas) -> Path {
    var path = Path()
    let center = c.pt(0.50, 0.50)
    let coreRadius = c.len(0.205)
    path.addEllipse(
      in: CGRect(
        x: center.x - coreRadius,
        y: center.y - coreRadius,
        width: coreRadius * 2,
        height: coreRadius * 2
      )
    )

    let rayMidRadius = c.len(0.355)
    let rayLength = c.len(0.15)
    let rayThickness = c.len(0.072)
    for idx in 0..<8 {
      let angle = CGFloat(idx) * (.pi / 4.0)
      let rayCenter = CGPoint(
        x: center.x + cos(angle) * rayMidRadius,
        y: center.y + sin(angle) * rayMidRadius
      )
      addRotatedCapsule(
        to: &path,
        center: rayCenter,
        length: rayLength,
        thickness: rayThickness,
        angle: angle
      )
    }
    return path
  }

  // 4. Four-Point Star — Sleek concave geometric sparkle
  static func fourPointStarPath(in c: SquareCanvas) -> Path {
    var path = Path()
    addFourPointSparkle(
      to: &path,
      center: c.pt(0.50, 0.50),
      outerRadius: c.len(0.415),
      innerControlRatio: 0.22
    )
    return path
  }

  // 5. Leaf — Organic botanical silhouette with seamless stem and tapered midrib cutout (evenOdd)
  static func leafPath(in c: SquareCanvas) -> Path {
    var path = Path()
    // Outer contour: leaf blade seamlessly joined to a short angled stem (no overlapping subpaths).
    path.move(to: c.pt(0.24, 0.72))
    path.addCurve(
      to: c.pt(0.84, 0.16),
      control1: c.pt(0.16, 0.37),
      control2: c.pt(0.44, 0.14)
    )
    path.addCurve(
      to: c.pt(0.28, 0.76),
      control1: c.pt(0.86, 0.56),
      control2: c.pt(0.63, 0.84)
    )
    // Short rounded stem extending down-left from the base
    path.addLine(to: c.pt(0.18, 0.86))
    path.addQuadCurve(to: c.pt(0.14, 0.82), control: c.pt(0.13, 0.87))
    path.addLine(to: c.pt(0.24, 0.72))
    path.closeSubpath()

    // Tapered central vein cutout cleanly inside the blade
    path.move(to: c.pt(0.30, 0.70))
    path.addQuadCurve(to: c.pt(0.67, 0.33), control: c.pt(0.46, 0.49))
    path.addQuadCurve(to: c.pt(0.34, 0.66), control: c.pt(0.51, 0.54))
    path.closeSubpath()
    return path
  }

  // 6. Ocean Wave — Twin flowing geometric wave ribbons
  static func wavePath(in c: SquareCanvas) -> Path {
    var path = Path()
    func addRibbon(yOffset: CGFloat) {
      let y0 = yOffset
      path.move(to: c.pt(0.10, y0 + 0.06))
      path.addCurve(
        to: c.pt(0.36, y0 - 0.12),
        control1: c.pt(0.18, y0 - 0.02),
        control2: c.pt(0.26, y0 - 0.12)
      )
      path.addCurve(
        to: c.pt(0.64, y0 + 0.04),
        control1: c.pt(0.46, y0 - 0.12),
        control2: c.pt(0.54, y0 + 0.04)
      )
      path.addCurve(
        to: c.pt(0.90, y0 - 0.08),
        control1: c.pt(0.74, y0 + 0.04),
        control2: c.pt(0.82, y0 - 0.03)
      )
      path.addCurve(
        to: c.pt(0.90, y0 + 0.06),
        control1: c.pt(0.93, y0 - 0.04),
        control2: c.pt(0.93, y0 + 0.03)
      )
      path.addCurve(
        to: c.pt(0.64, y0 + 0.18),
        control1: c.pt(0.82, y0 + 0.12),
        control2: c.pt(0.74, y0 + 0.18)
      )
      path.addCurve(
        to: c.pt(0.36, y0 + 0.02),
        control1: c.pt(0.54, y0 + 0.18),
        control2: c.pt(0.46, y0 + 0.02)
      )
      path.addCurve(
        to: c.pt(0.10, y0 + 0.19),
        control1: c.pt(0.26, y0 + 0.02),
        control2: c.pt(0.18, y0 + 0.14)
      )
      path.addCurve(
        to: c.pt(0.10, y0 + 0.06),
        control1: c.pt(0.07, y0 + 0.16),
        control2: c.pt(0.07, y0 + 0.10)
      )
      path.closeSubpath()
    }

    addRibbon(yOffset: 0.34)
    addRibbon(yOffset: 0.60)
    return path
  }

  // 7. Mountain Peaks — Twin alpine silhouettes with geometric snowcap cutout (evenOdd)
  static func mountainPath(in c: SquareCanvas) -> Path {
    var path = Path()
    // Main silhouette
    path.move(to: c.pt(0.11, 0.79))
    path.addLine(to: c.pt(0.38, 0.22))
    path.addQuadCurve(to: c.pt(0.42, 0.22), control: c.pt(0.40, 0.18))
    path.addLine(to: c.pt(0.56, 0.51))
    path.addLine(to: c.pt(0.65, 0.37))
    path.addQuadCurve(to: c.pt(0.69, 0.37), control: c.pt(0.67, 0.34))
    path.addLine(to: c.pt(0.89, 0.79))
    path.addQuadCurve(to: c.pt(0.85, 0.82), control: c.pt(0.90, 0.82))
    path.addLine(to: c.pt(0.15, 0.82))
    path.addQuadCurve(to: c.pt(0.11, 0.79), control: c.pt(0.10, 0.82))
    path.closeSubpath()

    // Crisp angular snowline chevron cleanly inset inside the primary peak
    path.move(to: c.pt(0.325, 0.44))
    path.addLine(to: c.pt(0.37, 0.49))
    path.addLine(to: c.pt(0.41, 0.435))
    path.addLine(to: c.pt(0.465, 0.485))
    path.addLine(to: c.pt(0.45, 0.42))
    path.addLine(to: c.pt(0.41, 0.38))
    path.addLine(to: c.pt(0.37, 0.43))
    path.addLine(to: c.pt(0.34, 0.395))
    path.closeSubpath()

    return path
  }

  // 8. Prism Gem — Six cleanly separated geometric crystal facets
  static func prismPath(in c: SquareCanvas) -> Path {
    var path = Path()

    // Crown — center table facet
    path.move(to: c.pt(0.35, 0.18))
    path.addLine(to: c.pt(0.65, 0.18))
    path.addLine(to: c.pt(0.61, 0.38))
    path.addLine(to: c.pt(0.39, 0.38))
    path.closeSubpath()

    // Crown — left shoulder facet
    path.move(to: c.pt(0.28, 0.18))
    path.addLine(to: c.pt(0.33, 0.38))
    path.addLine(to: c.pt(0.11, 0.38))
    path.closeSubpath()

    // Crown — right shoulder facet
    path.move(to: c.pt(0.72, 0.18))
    path.addLine(to: c.pt(0.89, 0.38))
    path.addLine(to: c.pt(0.67, 0.38))
    path.closeSubpath()

    // Pavilion — center kite facet
    path.move(to: c.pt(0.38, 0.43))
    path.addLine(to: c.pt(0.62, 0.43))
    path.addLine(to: c.pt(0.50, 0.85))
    path.closeSubpath()

    // Pavilion — left flank facet
    path.move(to: c.pt(0.12, 0.43))
    path.addLine(to: c.pt(0.32, 0.43))
    path.addLine(to: c.pt(0.44, 0.82))
    path.closeSubpath()

    // Pavilion — right flank facet
    path.move(to: c.pt(0.68, 0.43))
    path.addLine(to: c.pt(0.88, 0.43))
    path.addLine(to: c.pt(0.56, 0.82))
    path.closeSubpath()

    return path
  }

  // 9. Lightning Bolt — Dynamic geometric bolt
  static func boltPath(in c: SquareCanvas) -> Path {
    var path = Path()
    path.move(to: c.pt(0.57, 0.09))
    path.addLine(to: c.pt(0.20, 0.54))
    path.addLine(to: c.pt(0.47, 0.54))
    path.addLine(to: c.pt(0.39, 0.91))
    path.addLine(to: c.pt(0.80, 0.44))
    path.addLine(to: c.pt(0.52, 0.44))
    path.closeSubpath()
    return path
  }

  // 10. Blossom — Continuous 6-petal radial silhouette with circular center cutout (evenOdd)
  static func blossomPath(in c: SquareCanvas) -> Path {
    var path = Path()
    let center = c.pt(0.50, 0.50)
    let petalCount = 6
    let notchRadius = c.len(0.185)
    let controlRadius = c.len(0.485)
    let step = (2.0 * CGFloat.pi) / CGFloat(petalCount)

    func radial(_ radius: CGFloat, angle: CGFloat) -> CGPoint {
      CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
    }

    let startAngle = -CGFloat.pi / 2.0 - step * 0.5
    path.move(to: radial(notchRadius, angle: startAngle))
    for i in 0..<petalCount {
      let a0 = startAngle + CGFloat(i) * step
      let a1 = a0 + step
      let cp1 = radial(controlRadius, angle: a0 + step * 0.14)
      let cp2 = radial(controlRadius, angle: a1 - step * 0.14)
      path.addCurve(to: radial(notchRadius, angle: a1), control1: cp1, control2: cp2)
    }
    path.closeSubpath()

    // Clean circular center cutout
    let holeRadius = c.len(0.115)
    path.addEllipse(
      in: CGRect(
        x: center.x - holeRadius,
        y: center.y - holeRadius,
        width: holeRadius * 2,
        height: holeRadius * 2
      )
    )
    return path
  }

  // 11. Heart — Symmetrical smooth geometric heart
  static func heartPath(in c: SquareCanvas) -> Path {
    var path = Path()
    path.move(to: c.pt(0.50, 0.30))
    path.addCurve(
      to: c.pt(0.12, 0.38),
      control1: c.pt(0.42, 0.13),
      control2: c.pt(0.14, 0.13)
    )
    path.addCurve(
      to: c.pt(0.50, 0.85),
      control1: c.pt(0.10, 0.58),
      control2: c.pt(0.31, 0.72)
    )
    path.addCurve(
      to: c.pt(0.88, 0.38),
      control1: c.pt(0.69, 0.72),
      control2: c.pt(0.90, 0.58)
    )
    path.addCurve(
      to: c.pt(0.50, 0.30),
      control1: c.pt(0.86, 0.13),
      control2: c.pt(0.58, 0.13)
    )
    path.closeSubpath()
    return path
  }

  // 12. Vinyl Record — Concentric disc, groove shimmer arcs, center label, spindle hole (evenOdd)
  static func vinylPath(in c: SquareCanvas) -> Path {
    var path = Path()
    let center = c.pt(0.50, 0.50)

    func addCircle(radius r: CGFloat) {
      let scaled = c.len(r)
      path.addEllipse(
        in: CGRect(x: center.x - scaled, y: center.y - scaled, width: scaled * 2, height: scaled * 2)
      )
    }

    func addGrooveArc(innerRadius: CGFloat, outerRadius: CGFloat, startDeg: CGFloat, endDeg: CGFloat) {
      let rIn = c.len(innerRadius)
      let rOut = c.len(outerRadius)
      let sRad = startDeg * .pi / 180.0
      let eRad = endDeg * .pi / 180.0
      path.move(to: CGPoint(x: center.x + cos(sRad) * rOut, y: center.y + sin(sRad) * rOut))
      path.addArc(center: center, radius: rOut, startAngle: .radians(sRad), endAngle: .radians(eRad), clockwise: false)
      path.addArc(center: center, radius: rIn, startAngle: .radians(eRad), endAngle: .radians(sRad), clockwise: true)
      path.closeSubpath()
    }

    // Outer disc (filled)
    addCircle(radius: 0.41)
    // Two non-overlapping groove highlight arcs punched out of the vinyl band
    addGrooveArc(innerRadius: 0.275, outerRadius: 0.315, startDeg: 205, endDeg: 260)
    addGrooveArc(innerRadius: 0.275, outerRadius: 0.315, startDeg: 25, endDeg: 80)
    // Label separation cutout ring
    addCircle(radius: 0.185)
    // Center record label (filled)
    addCircle(radius: 0.140)
    // Spindle hole (cutout)
    addCircle(radius: 0.055)

    return path
  }

  // 13. Comet — Diagonal four-point star head with three crisp parallel speed trails
  static func cometPath(in c: SquareCanvas) -> Path {
    var path = Path()
    addFourPointSparkle(
      to: &path,
      center: c.pt(0.70, 0.30),
      outerRadius: c.len(0.215),
      innerControlRatio: 0.24
    )

    let diagonalAngle = -CGFloat.pi / 4.0
    // Center primary trail
    addRotatedCapsule(
      to: &path,
      center: c.pt(0.32, 0.68),
      length: c.len(0.48),
      thickness: c.len(0.064),
      angle: diagonalAngle
    )
    // Upper flanking trail
    addRotatedCapsule(
      to: &path,
      center: c.pt(0.33, 0.49),
      length: c.len(0.33),
      thickness: c.len(0.052),
      angle: diagonalAngle
    )
    // Lower flanking trail
    addRotatedCapsule(
      to: &path,
      center: c.pt(0.51, 0.67),
      length: c.len(0.33),
      thickness: c.len(0.052),
      angle: diagonalAngle
    )
    return path
  }

  // 14. Paw Print — Cushioned main pad + 4 angled toe pads
  static func pawPath(in c: SquareCanvas) -> Path {
    var path = Path()
    // Main pad
    path.move(to: c.pt(0.50, 0.48))
    path.addCurve(
      to: c.pt(0.75, 0.72),
      control1: c.pt(0.65, 0.48),
      control2: c.pt(0.77, 0.60)
    )
    path.addCurve(
      to: c.pt(0.50, 0.80),
      control1: c.pt(0.73, 0.84),
      control2: c.pt(0.60, 0.80)
    )
    path.addCurve(
      to: c.pt(0.25, 0.72),
      control1: c.pt(0.40, 0.80),
      control2: c.pt(0.27, 0.84)
    )
    path.addCurve(
      to: c.pt(0.50, 0.48),
      control1: c.pt(0.23, 0.60),
      control2: c.pt(0.35, 0.48)
    )
    path.closeSubpath()

    // Four balanced toe pads
    addRotatedEllipse(to: &path, center: c.pt(0.21, 0.45), rx: c.len(0.084), ry: c.len(0.112), angle: -0.38)
    addRotatedEllipse(to: &path, center: c.pt(0.39, 0.28), rx: c.len(0.088), ry: c.len(0.120), angle: -0.14)
    addRotatedEllipse(to: &path, center: c.pt(0.61, 0.28), rx: c.len(0.088), ry: c.len(0.120), angle: 0.14)
    addRotatedEllipse(to: &path, center: c.pt(0.79, 0.45), rx: c.len(0.084), ry: c.len(0.112), angle: 0.38)
    return path
  }

  // 15. Compass — Geometric ring + diagonal diamond needle + center pivot cutout (evenOdd)
  static func compassPath(in c: SquareCanvas) -> Path {
    var path = Path()
    let center = c.pt(0.50, 0.50)

    let outerR = c.len(0.415)
    let innerR = c.len(0.335)
    path.addEllipse(
      in: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)
    )
    path.addEllipse(
      in: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
    )

    // Diagonal diamond compass needle inside ring
    path.move(to: c.pt(0.69, 0.31))
    path.addLine(to: c.pt(0.58, 0.58))
    path.addLine(to: c.pt(0.31, 0.69))
    path.addLine(to: c.pt(0.42, 0.42))
    path.closeSubpath()

    // Center pivot hole cutout
    let pivotR = c.len(0.055)
    path.addEllipse(
      in: CGRect(x: center.x - pivotR, y: center.y - pivotR, width: pivotR * 2, height: pivotR * 2)
    )
    return path
  }

  // 16. Cloud — Single-contour cumulus cloud with mathematically joined arcs
  static func cloudPath(in c: SquareCanvas) -> Path {
    var path = Path()
    let baseY = c.pt(0, 0.74).y

    let leftCenter = c.pt(0.28, 0.58)
    let leftR = c.len(0.16)

    let topCenter = c.pt(0.47, 0.43)
    let topR = c.len(0.215)

    let rightCenter = c.pt(0.70, 0.57)
    let rightR = c.len(0.17)

    guard
      let (ltA, ltB) = circleIntersections(c1: leftCenter, r1: leftR, c2: topCenter, r2: topR),
      let (trA, trB) = circleIntersections(c1: topCenter, r1: topR, c2: rightCenter, r2: rightR)
    else {
      return path
    }

    // Choose upper/outer seam intersections
    let leftTop = ltA.y < ltB.y ? ltA : ltB
    let topRight = trA.y < trB.y ? trA : trB

    let leftStart = CGFloat.pi / 2.0
    let leftEnd = atan2(leftTop.y - leftCenter.y, leftTop.x - leftCenter.x)
    let topStart = atan2(leftTop.y - topCenter.y, leftTop.x - topCenter.x)
    let topEnd = atan2(topRight.y - topCenter.y, topRight.x - topCenter.x)
    let rightStart = atan2(topRight.y - rightCenter.y, topRight.x - rightCenter.x)
    let rightEnd = CGFloat.pi / 2.0

    path.move(to: CGPoint(x: rightCenter.x, y: baseY))
    path.addLine(to: CGPoint(x: leftCenter.x, y: baseY))
    path.addArc(
      center: leftCenter,
      radius: leftR,
      startAngle: .radians(leftStart),
      endAngle: .radians(leftEnd),
      clockwise: false
    )
    path.addArc(
      center: topCenter,
      radius: topR,
      startAngle: .radians(topStart),
      endAngle: .radians(topEnd),
      clockwise: false
    )
    path.addArc(
      center: rightCenter,
      radius: rightR,
      startAngle: .radians(rightStart),
      endAngle: .radians(rightEnd),
      clockwise: false
    )
    path.closeSubpath()
    return path
  }
}

// MARK: - Curated Catbird Brand Gradients

/// Curated 135° two-stop gradients derived directly from Catbird's 7 official brand palettes
/// (`Brand.color`) plus a Charcoal/Slate palette from `Brand.color.dim`.
public enum OnboardingAvatarGradient: String, CaseIterable, Identifiable, Sendable, Hashable {
  case catbird
  case twilight
  case lavender
  case sunrise
  case aurora
  case dusk
  case midnight
  case slate

  public var id: String { rawValue }

  public var localizedName: LocalizedStringResource {
    switch self {
    case .catbird:
      LocalizedStringResource("Catbird Sky", comment: "Avatar gradient palette name.")
    case .twilight:
      LocalizedStringResource("Twilight", comment: "Avatar gradient palette name.")
    case .lavender:
      LocalizedStringResource("Lavender", comment: "Avatar gradient palette name.")
    case .sunrise:
      LocalizedStringResource("Sunrise", comment: "Avatar gradient palette name.")
    case .aurora:
      LocalizedStringResource("Aurora", comment: "Avatar gradient palette name.")
    case .dusk:
      LocalizedStringResource("Dusk", comment: "Avatar gradient palette name.")
    case .midnight:
      LocalizedStringResource("Midnight", comment: "Avatar gradient palette name.")
    case .slate:
      LocalizedStringResource("Charcoal Slate", comment: "Avatar gradient palette name.")
    }
  }

  /// Exact sRGB two-stop gradient pair tuned for crisp white foreground emblems and monograms.
  internal var srgbStops: (start: CatbirdSRGBColor, end: CatbirdSRGBColor) {
    switch self {
    case .catbird:
      let p = Brand.color.catbird
      let base = CatbirdSRGBColor(hex: p.accentLight) ?? .catbirdFallbackAccent
      let partner = CatbirdSRGBColor(hex: p.gradientPartner) ?? base
      let deep = CatbirdSRGBColor(hex: p.accentText) ?? .catbirdFallbackTextAccent
      return (base.blended(with: partner, by: 0.22), base.blended(with: deep, by: 0.58))

    case .twilight:
      let p = Brand.color.twilight
      let base = CatbirdSRGBColor(hex: p.accentLight) ?? .catbirdFallbackAccent
      let partner = CatbirdSRGBColor(hex: p.gradientPartner) ?? base
      return (partner.blended(with: base, by: 0.42), base.darkened(byLightnessDelta: 0.12))

    case .lavender:
      let p = Brand.color.lavender
      let base = CatbirdSRGBColor(hex: p.accentLight) ?? .catbirdFallbackAccent
      let partner = CatbirdSRGBColor(hex: p.gradientPartner) ?? base
      let deep = CatbirdSRGBColor(hex: p.accentText) ?? base
      return (base.blended(with: partner, by: 0.16), deep.darkened(byLightnessDelta: 0.14))

    case .sunrise:
      let p = Brand.color.sunrise
      let base = CatbirdSRGBColor(hex: p.accentLight) ?? .catbirdFallbackAccent
      let deep = CatbirdSRGBColor(hex: p.accentText) ?? base
      return (base.blended(with: deep, by: 0.24), deep.darkened(byLightnessDelta: 0.04))

    case .aurora:
      let p = Brand.color.aurora
      let base = CatbirdSRGBColor(hex: p.accentLight) ?? .catbirdFallbackAccent
      let deep = CatbirdSRGBColor(hex: p.accentText) ?? base
      return (base.blended(with: deep, by: 0.12), deep.darkened(byLightnessDelta: 0.08))

    case .dusk:
      let p = Brand.color.dusk
      let base = CatbirdSRGBColor(hex: p.accentLight) ?? .catbirdFallbackAccent
      let deep = CatbirdSRGBColor(hex: p.accentText) ?? base
      return (base.blended(with: deep, by: 0.12), deep.darkened(byLightnessDelta: 0.12))

    case .midnight:
      let p = Brand.color.midnight
      let base = CatbirdSRGBColor(hex: p.accentLight) ?? .catbirdFallbackAccent
      let partner = CatbirdSRGBColor(hex: p.gradientPartner) ?? base
      return (partner.blended(with: base, by: 0.45), base.darkened(byLightnessDelta: 0.14))

    case .slate:
      let lightSlate = CatbirdSRGBColor.dimBorderProminent.blended(
        with: .dimSurfaceContainerHigh,
        by: 0.40
      )
      return (lightSlate, .dimBackground)
    }
  }

  /// Crisp foreground color (`#FFFFFF`) for emblems and monograms on top of the gradient.
  internal var foregroundSRGB: CatbirdSRGBColor {
    .pureWhite
  }

  public var foregroundColor: Color {
    foregroundSRGB.swiftUIColor
  }

  public var linearGradient: LinearGradient {
    let stops = srgbStops
    return LinearGradient(
      colors: [stops.start.swiftUIColor, stops.end.swiftUIColor],
      startPoint: BrandGradient.startPoint,
      endPoint: BrandGradient.endPoint
    )
  }
}

// MARK: - Monogram Initials Derivation & Sanitization

/// Pure helper for deriving and sanitizing 1–2 character avatar monograms.
/// Strictly rejects Apple Emoji and pictographs so exported images stay license-clean.
public enum OnboardingAvatarInitials {
  public static let maxGraphemes = 2

  /// Returns `true` only for alphanumeric characters that are not emoji or pictographs.
  public static func isAllowedCharacter(_ character: Character) -> Bool {
    let scalars = character.unicodeScalars
    guard let first = scalars.first else { return false }

    // Reject any emoji presentation, variation selector-16 (emoji style), or enclosing keycap.
    for scalar in scalars {
      if scalar.properties.isEmojiPresentation || scalar.value == 0xFE0F || scalar.value == 0x20E3 {
        return false
      }
      // Reject regional indicator flags (U+1F1E6...U+1F1FF).
      if (0x1F1E6...0x1F1FF).contains(scalar.value) {
        return false
      }
    }

    if first.properties.isAlphabetic {
      return true
    }
    if first.isASCII, CharacterSet.decimalDigits.contains(first) {
      return true
    }
    return false
  }

  /// Strips emoji, punctuation, and whitespace, uppercases, and clamps to `maxGraphemes` graphemes.
  public static func sanitize(_ raw: String) -> String {
    let filtered = raw.filter(isAllowedCharacter)
    guard !filtered.isEmpty else { return "" }
    let uppercased = filtered.uppercased()
    return String(uppercased.prefix(maxGraphemes))
  }

  /// Derives 1–2 uppercase initials from a user's display name, falling back to their handle.
  /// Returns an empty string when neither contains usable alphanumeric characters.
  public static func derive(displayName: String?, handle: String?) -> String {
    if let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let fromName = deriveFromPhrase(displayName)
      if !fromName.isEmpty {
        return fromName
      }
    }

    if let handle {
      let cleanedHandle = handle
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
      let localPart = cleanedHandle.split(separator: ".").first.map(String.init) ?? cleanedHandle
      let fromHandle = deriveFromPhrase(localPart)
      if !fromHandle.isEmpty {
        return fromHandle
      }
      return sanitize(cleanedHandle)
    }

    return ""
  }

  private static func deriveFromPhrase(_ phrase: String) -> String {
    let separators = CharacterSet.whitespacesAndNewlines
      .union(CharacterSet(charactersIn: "_-./"))
    let tokens = phrase
      .components(separatedBy: separators)
      .compactMap { token -> Character? in
        token.first(where: isAllowedCharacter)
      }

    guard !tokens.isEmpty else { return "" }
    if tokens.count >= 2, let first = tokens.first, let last = tokens.last {
      return sanitize("\(first)\(last)")
    }
    return sanitize(String(tokens[0]))
  }
}

// MARK: - Exported Avatar Artwork Specification & Cross-Platform Renderer

public enum OnboardingAvatarArtwork: Equatable, Sendable {
  case emblem(OnboardingAvatarEmblem, gradient: OnboardingAvatarGradient)
  case initials(String, gradient: OnboardingAvatarGradient)

  public var gradient: OnboardingAvatarGradient {
    switch self {
    case .emblem(_, let gradient), .initials(_, let gradient):
      return gradient
    }
  }
}

/// Deterministic cross-platform (iOS + macOS) CoreGraphics + CoreText renderer for onboarding avatars.
/// Produces crisp sRGB images at 1000×1000 upload resolution with zero SF Symbols and zero Apple Emoji.
public enum OnboardingAvatarRenderer {
  public static let exportPixelSize: Int = 1000
  /// Bluesky avatar blob limit is 1,000,000 bytes; keep comfortable headroom.
  private static let maxPNGByteCount: Int = 920_000

  /// Renders the avatar artwork to a square `CGImage` at `pixelSize × pixelSize` in sRGB.
  /// Returns `nil` if `pixelSize <= 0` or if `.initials` sanitizes to an empty string.
  public static func renderCGImage(
    for artwork: OnboardingAvatarArtwork,
    pixelSize: Int = exportPixelSize
  ) -> CGImage? {
    guard pixelSize > 0 else { return nil }
    if case .initials(let rawText, _) = artwork,
       OnboardingAvatarInitials.sanitize(rawText).isEmpty
    {
      return nil
    }
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

    guard let context = CGContext(
      data: nil,
      width: pixelSize,
      height: pixelSize,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: bitmapInfo
    ) else {
      return nil
    }

    let size = CGFloat(pixelSize)
    let fullRect = CGRect(x: 0, y: 0, width: size, height: size)

    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // 1. 135° Catbird brand linear gradient filling the full square (clean under both circle and squircle masks).
    let stops = artwork.gradient.srgbStops
    let startCG = cgColor(stops.start, in: colorSpace)
    let endCG = cgColor(stops.end, in: colorSpace)
    if let cgGradient = CGGradient(
      colorsSpace: colorSpace,
      colors: [startCG, endCG] as CFArray,
      locations: [0.0, 1.0]
    ) {
      // Bottom-left CGContext coordinates: top-leading is (0, size), bottom-trailing is (size, 0).
      context.drawLinearGradient(
        cgGradient,
        start: CGPoint(x: 0, y: size),
        end: CGPoint(x: size, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
      )
    } else {
      context.setFillColor(startCG)
      context.fill(fullRect)
    }

    let fgCG = cgColor(artwork.gradient.foregroundSRGB, in: colorSpace)

    // 2. Foreground artwork centered comfortably inside the circular safe zone.
    switch artwork {
    case .emblem(let emblem, _):
      let inset = size * 0.21
      let emblemRect = fullRect.insetBy(dx: inset, dy: inset)
      let emblemPath = emblem.path(in: emblemRect)

      context.saveGState()
      // Flip to top-left origin so SwiftUI Path draws identically to SwiftUI previews.
      context.translateBy(x: 0, y: size)
      context.scaleBy(x: 1, y: -1)
      context.addPath(emblemPath.cgPath)
      context.setFillColor(fgCG)
      context.fillPath(using: .evenOdd)
      context.restoreGState()

    case .initials(let rawText, _):
      let sanitized = OnboardingAvatarInitials.sanitize(rawText)
      guard !sanitized.isEmpty else { break }
      drawMonogram(
        sanitized,
        in: context,
        canvasSize: size,
        foregroundColor: fgCG
      )
    }

    return context.makeImage()
  }

  /// Encodes the rendered avatar to PNG (falling back to high-quality JPEG if PNG exceeds upload size budget).
  public static func renderImageData(
    for artwork: OnboardingAvatarArtwork,
    pixelSize: Int = exportPixelSize
  ) -> Data? {
    guard let cgImage = renderCGImage(for: artwork, pixelSize: pixelSize) else {
      return nil
    }
    if let png = encode(cgImage: cgImage, utType: UTType.png, quality: nil),
       png.count <= maxPNGByteCount
    {
      return png
    }
    return encode(cgImage: cgImage, utType: UTType.jpeg, quality: 0.92)
  }

  /// Encodes a `CGImage` as PNG or JPEG using ImageIO across iOS and macOS.
  public static func encode(
    cgImage: CGImage,
    utType: UTType,
    quality: CGFloat?
  ) -> Data? {
    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      mutableData,
      utType.identifier as CFString,
      1,
      nil
    ) else {
      return nil
    }
    var properties: [CFString: Any] = [:]
    if let quality {
      properties[kCGImageDestinationLossyCompressionQuality] = quality
    }
    CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return mutableData as Data
  }

  private static func cgColor(_ srgb: CatbirdSRGBColor, in space: CGColorSpace) -> CGColor {
    CGColor(
      colorSpace: space,
      components: [CGFloat(srgb.red), CGFloat(srgb.green), CGFloat(srgb.blue), 1.0]
    ) ?? CGColor(red: CGFloat(srgb.red), green: CGFloat(srgb.green), blue: CGFloat(srgb.blue), alpha: 1.0)
  }

  /// Builds a fixed-size rounded bold CoreText font independent of Dynamic Type for exported avatar monograms.
  private static func monogramCTFont(pointSize: CGFloat) -> CTFont {
    let baseFont = CTFontCreateUIFontForLanguage(.system, pointSize, nil)
      ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, pointSize, nil)
    let baseDescriptor = CTFontCopyFontDescriptor(baseFont)

    #if os(iOS)
    let platformDescriptor = baseDescriptor as UIFontDescriptor
    let rounded = platformDescriptor.withDesign(.rounded) ?? platformDescriptor
    var traits = (rounded.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]) ?? [:]
    traits[.weight] = UIFont.Weight.bold
    let weighted = rounded.addingAttributes([.traits: traits])
    return CTFontCreateWithFontDescriptor(weighted as CTFontDescriptor, pointSize, nil)
    #elseif os(macOS)
    let platformDescriptor = baseDescriptor as NSFontDescriptor
    let rounded = platformDescriptor.withDesign(.rounded) ?? platformDescriptor
    var traits = (rounded.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]) ?? [:]
    traits[.weight] = NSFont.Weight.bold
    let weighted = rounded.addingAttributes([.traits: traits])
    return CTFontCreateWithFontDescriptor(weighted as CTFontDescriptor, pointSize, nil)
    #endif
  }

  /// Optically centers the monogram inside the square canvas using glyph path bounds.
  private static func drawMonogram(
    _ text: String,
    in context: CGContext,
    canvasSize: CGFloat,
    foregroundColor: CGColor
  ) {
    let basePointSize = text.count == 1 ? canvasSize * 0.46 : canvasSize * 0.38
    var ctFont = monogramCTFont(pointSize: basePointSize)

    func makeLine(font: CTFont) -> CTLine? {
      let attributes: [CFString: Any] = [
        kCTFontAttributeName: font,
        kCTForegroundColorAttributeName: foregroundColor,
        kCTKernAttributeName: text.count > 1 ? NSNumber(value: Double(canvasSize * 0.012)) : NSNumber(value: 0),
      ]
      guard let attributed = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary) else {
        return nil
      }
      return CTLineCreateWithAttributedString(attributed)
    }

    guard var line = makeLine(font: ctFont) else { return }
    var glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)

    // Ensure wide 2-letter combinations (e.g. "WW", "MM") stay cleanly inside the circular safe zone.
    let maxWidth = canvasSize * 0.60
    if glyphBounds.width > maxWidth, glyphBounds.width > 0 {
      let scale = maxWidth / glyphBounds.width
      ctFont = monogramCTFont(pointSize: basePointSize * scale)
      if let scaledLine = makeLine(font: ctFont) {
        line = scaledLine
        glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      }
    }

    let drawX = (canvasSize - glyphBounds.width) * 0.5 - glyphBounds.origin.x
    let drawY = (canvasSize - glyphBounds.height) * 0.5 - glyphBounds.origin.y

    context.saveGState()
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: drawX, y: drawY)
    CTLineDraw(line, context)
    context.restoreGState()
  }
}

// MARK: - Live SwiftUI Artwork Preview View

/// Live SwiftUI preview rendering the exact same Catbird vector emblem or monogram and brand gradient
/// that `OnboardingAvatarRenderer` exports for upload.
public struct OnboardingAvatarArtworkView: View {
  public let artwork: OnboardingAvatarArtwork
  public let diameter: CGFloat

  @Environment(\.displayScale) private var displayScale

  public init(artwork: OnboardingAvatarArtwork, diameter: CGFloat) {
    self.artwork = artwork
    self.diameter = diameter
  }

  public var body: some View {
    switch artwork {
    case .emblem(let emblem, let gradient):
      ZStack {
        Circle()
          .fill(gradient.linearGradient)

        OnboardingAvatarEmblemShape(emblem: emblem)
          .fill(gradient.foregroundColor, style: FillStyle(eoFill: true))
          .padding(diameter * 0.21)
      }
      .frame(width: diameter, height: diameter)
      .clipShape(Circle())

    case .initials(let text, let gradient):
      let sanitized = OnboardingAvatarInitials.sanitize(text)
      let renderPixels = max(140, Int((diameter * max(displayScale, 2.0)).rounded()))
      Group {
        if !sanitized.isEmpty,
           let cgImage = OnboardingAvatarRenderer.renderCGImage(
             for: .initials(sanitized, gradient: gradient),
             pixelSize: renderPixels
           )
        {
          Image(decorative: cgImage, scale: max(displayScale, 2.0))
            .resizable()
            .scaledToFill()
        } else {
          Circle()
            .fill(gradient.linearGradient)
        }
      }
      .frame(width: diameter, height: diameter)
      .clipShape(Circle())
    }
  }
}
