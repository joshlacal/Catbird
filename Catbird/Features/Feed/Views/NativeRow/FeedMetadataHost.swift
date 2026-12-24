#if os(iOS)
import CoreGraphics
import CoreText
import SwiftUI
import Synchronization
import UIKit

// MARK: - Secondary Text Scale Font Resolver

/// Resolves the exact `UIFont` and optical tracking delta that SwiftUI's `.textScale(.secondary)`
/// applies to a base `UIFont` on the current OS, once per typography generation.
///
/// Apple's `.textScale(.secondary)` adjusts point size non-linearly by weight and size, shifts
/// variable-font `wght`/`opsz` axes (or static weight variants on SF Rounded), and adjusts optical
/// tracking. Measuring one glyph into an in-memory CoreGraphics PDF and one 80-character probe
/// via `ImageRenderer` once per `FeedRowTypography` generation captures those exact CoreText
/// attributes so every native feed cell renders pure UIKit `UILabel`s with zero nested
/// `UIHostingConfiguration` views during scrolling.
@MainActor
enum SecondaryTextScaleFont {
  struct Resolved: Equatable, @unchecked Sendable {
    let font: UIFont
    let extraTracking: CGFloat
  }

    private struct CacheKey: Hashable {
      // periphery:ignore - used by synthesized Hashable conformance.
      let fontName: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let pointSizeBits: UInt64
      // periphery:ignore - used by synthesized Hashable conformance.
      let descriptorHash: Int
    }

  private struct PersistedMeasurement: Codable {
    let targetSize: Double
    let wght: Double?
    let opsz: Double?
    let suffixWeightRaw: Double?
    let extraTracking: Double
  }

  private struct PersistedStore: Codable {
    let osVersion: String
    var entries: [String: PersistedMeasurement]
  }

  private static let defaultsKey = "catbird.secondaryTextScaleFont.v1"
  private static var cache: [CacheKey: Resolved] = [:]
  private static let cacheLimit = 64
  private static var persistedStore: PersistedStore?
  private static var didLoadPersistedStore = false

  static func resolve(
    from base: UIFont,
    fontManager: FontManager? = nil,
    baseRoleSize: CGFloat = Typography.Size.body,
    textStyle: UIFont.TextStyle = .body
  ) -> Resolved {
    let key = CacheKey(
      fontName: base.fontName,
      pointSizeBits: Double(base.pointSize).bitPattern,
      descriptorHash: base.fontDescriptor.hash
    )
    if let hit = cache[key] {
      return hit
    }

    let pKey = persistentKey(for: base, baseRoleSize: baseRoleSize, textStyle: textStyle)
    let resolved: Resolved
    if let persisted = loadPersistedMeasurement(forKey: pKey) {
      resolved = buildResolved(
        from: persisted,
        base: base,
        fontManager: fontManager,
        baseRoleSize: baseRoleSize,
        textStyle: textStyle
      )
    } else if let measured = measure(
      base: base,
      fontManager: fontManager,
      baseRoleSize: baseRoleSize,
      textStyle: textStyle
    ) {
      savePersistedMeasurement(measured.measurement, forKey: pKey)
      resolved = measured.resolved
    } else {
      resolved = Resolved(font: base.withSize(base.pointSize * 0.85), extraTracking: 0)
    }

    if cache.count >= cacheLimit {
      cache.removeAll(keepingCapacity: true)
    }
    cache[key] = resolved
    return resolved
  }

  private static func persistentKey(
    for base: UIFont,
    baseRoleSize: CGFloat,
    textStyle: UIFont.TextStyle
  ) -> String {
    let desc = base.fontDescriptor
    let family = (desc.object(forKey: .family) as? String) ?? ""
    let face = (desc.object(forKey: .face) as? String) ?? ""
    let traits = desc.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
    let weight = (traits?[.weight] as? NSNumber)?.doubleValue ?? 0
    let symbolic = desc.symbolicTraits.rawValue
    return "\(base.fontName)|\(Double(base.pointSize).bitPattern)|\(family)|\(face)|\(weight.bitPattern)|\(symbolic)|\(Double(baseRoleSize).bitPattern)|\(textStyle.rawValue)"
  }

  private static func currentOSVersionKey() -> String {
    ProcessInfo.processInfo.operatingSystemVersionString
  }

  private static func ensurePersistedStoreLoaded() -> PersistedStore {
    let currentOS = currentOSVersionKey()
    if didLoadPersistedStore, let store = persistedStore, store.osVersion == currentOS {
      return store
    }
    didLoadPersistedStore = true
    if let data = UserDefaults.standard.data(forKey: defaultsKey),
       let decoded = try? JSONDecoder().decode(PersistedStore.self, from: data),
       decoded.osVersion == currentOS {
      persistedStore = decoded
      return decoded
    }
    let fresh = PersistedStore(osVersion: currentOS, entries: [:])
    persistedStore = fresh
    return fresh
  }

  private static func loadPersistedMeasurement(forKey key: String) -> PersistedMeasurement? {
    ensurePersistedStoreLoaded().entries[key]
  }

  private static func savePersistedMeasurement(_ measurement: PersistedMeasurement, forKey key: String) {
    var store = ensurePersistedStoreLoaded()
    if store.entries.count >= cacheLimit {
      store.entries.removeAll(keepingCapacity: true)
    }
    store.entries[key] = measurement
    persistedStore = store
    if let data = try? JSONEncoder().encode(store) {
      UserDefaults.standard.set(data, forKey: defaultsKey)
    }
  }

  private static func buildResolved(
    from measurement: PersistedMeasurement,
    base: UIFont,
    fontManager: FontManager?,
    baseRoleSize: CGFloat,
    textStyle: UIFont.TextStyle
  ) -> Resolved {
    let targetSize = CGFloat(measurement.targetSize)
    var variations: [NSNumber: NSNumber] = [:]
    if let wght = measurement.wght {
      variations[NSNumber(value: 0x7767_6874 as UInt32)] = NSNumber(value: wght)  // 'wght'
    }
    if let opsz = measurement.opsz {
      variations[NSNumber(value: 0x6F70_737A as UInt32)] = NSNumber(value: opsz)  // 'opsz'
    }

    let resolvedFont: UIFont
    if !variations.isEmpty {
      let descriptor = CTFontDescriptorCreateWithAttributes(
        [kCTFontVariationAttribute: variations] as CFDictionary
      )
      resolvedFont = CTFontCreateCopyWithAttributes(base as CTFont, targetSize, nil, descriptor) as UIFont
    } else if let suffixWeightRaw = measurement.suffixWeightRaw {
      let weighted = AppUIFont.font(
        fontManager ?? .environmentDefault,
        size: baseRoleSize,
        weight: UIFont.Weight(rawValue: CGFloat(suffixWeightRaw)),
          textStyle: textStyle,
          boldText: false  // The measured weight already includes Bold Text.
        )
      resolvedFont = weighted.withSize(targetSize)
    } else {
      resolvedFont = CTFontCreateCopyWithAttributes(base as CTFont, targetSize, nil, nil) as UIFont
    }
    return Resolved(font: resolvedFont, extraTracking: CGFloat(measurement.extraTracking))
  }

  private static func measure(
    base: UIFont,
    fontManager: FontManager?,
    baseRoleSize: CGFloat,
    textStyle: UIFont.TextStyle
  ) -> (resolved: Resolved, measurement: PersistedMeasurement)? {
    let data = NSMutableData()
    var mediaBox = CGRect(x: 0, y: 0, width: 300, height: 60)
    guard let consumer = CGDataConsumer(data: data),
          let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
    else {
      return nil
    }

    let glyphRenderer = ImageRenderer(
      content: Text(verbatim: "A")
        .appFont(Font(base))
        .textScale(.secondary)
        .fixedSize()
    )
    glyphRenderer.render { _, render in
      pdfContext.beginPDFPage(nil)
      render(pdfContext)
      pdfContext.endPDFPage()
    }
    pdfContext.closePDF()

    guard let provider = CGDataProvider(data: data as CFData),
          let document = CGPDFDocument(provider),
          let page = document.page(at: 1)
    else {
      return nil
    }

    let rawFontName = extractBaseFontName(from: page)
    let effectiveSize = extractEffectiveFontSize(from: page)
    let targetSize = effectiveSize > 1 ? effectiveSize : base.pointSize * 0.85

    let wght = parseFixedPointHex(prefix: "_wght", in: rawFontName)
    let opsz = parseFixedPointHex(prefix: "_opsz", in: rawFontName)
    let suffixWeight = (wght == nil && opsz == nil) ? staticWeightSuffix(in: rawFontName) : nil

    // Calibrate any per-character optical tracking delta against SwiftUI's secondary layout once.
    let probeCount = 80
    let probeText = String(repeating: "n", count: probeCount)
    let probeRenderer = ImageRenderer(
      content: Text(verbatim: probeText)
        .appFont(Font(base))
        .textScale(.secondary)
        .fixedSize()
    )
    probeRenderer.scale = 4
    var referenceWidth: CGFloat = 0
    probeRenderer.render { size, _ in
      referenceWidth = size.width
    }

    let preliminaryMeasurement = PersistedMeasurement(
      targetSize: Double(targetSize),
      wght: wght,
      opsz: opsz,
      suffixWeightRaw: suffixWeight.map { Double($0.rawValue) },
      extraTracking: 0
    )
    let resolvedFont = buildResolved(
      from: preliminaryMeasurement,
      base: base,
      fontManager: fontManager,
      baseRoleSize: baseRoleSize,
      textStyle: textStyle
    ).font
    let rawWidth = (probeText as NSString).size(withAttributes: [.font: resolvedFont]).width
    let delta = referenceWidth > 0 ? (referenceWidth - rawWidth) / CGFloat(probeCount) : 0
    let extraTracking: CGFloat = abs(delta) > 0.03 ? delta : 0
    let finalMeasurement = PersistedMeasurement(
      targetSize: Double(targetSize),
      wght: wght,
      opsz: opsz,
      suffixWeightRaw: suffixWeight.map { Double($0.rawValue) },
      extraTracking: Double(extraTracking)
    )
    return (Resolved(font: resolvedFont, extraTracking: extraTracking), finalMeasurement)
  }

  private static func extractBaseFontName(from page: CGPDFPage) -> String {
    guard let pageDict = page.dictionary else { return "" }
    var resources: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(pageDict, "Resources", &resources), let resources else { return "" }
    var fontDict: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(resources, "Font", &fontDict), let fontDict else { return "" }

    var found = ""
    CGPDFDictionaryApplyBlock(fontDict, { _, value, _ in
      var entry: CGPDFDictionaryRef?
      if CGPDFObjectGetValue(value, .dictionary, &entry), let entry {
        var namePointer: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(entry, "BaseFont", &namePointer), let namePointer {
          found = String(cString: namePointer)
          return false
        }
      }
      return true
    }, nil)
    return found
  }

  private final class PDFScanState {
    var stack: [CGAffineTransform] = []
    var ctm: CGAffineTransform = .identity
    var textMatrix: CGAffineTransform = .identity
    var fontSize: CGFloat = 0
    var effectiveSize: CGFloat = 0
  }

  private static func extractEffectiveFontSize(from page: CGPDFPage) -> CGFloat {
    guard let table = CGPDFOperatorTableCreate() else { return 0 }
    defer { CGPDFOperatorTableRelease(table) }
    let state = PDFScanState()

    CGPDFOperatorTableSetCallback(table, "q") { _, info in
      guard let info else { return }
      let st = Unmanaged<PDFScanState>.fromOpaque(info).takeUnretainedValue()
      st.stack.append(st.ctm)
    }
    CGPDFOperatorTableSetCallback(table, "Q") { _, info in
      guard let info else { return }
      let st = Unmanaged<PDFScanState>.fromOpaque(info).takeUnretainedValue()
      if let previous = st.stack.popLast() {
        st.ctm = previous
      }
    }
    CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
      guard let info else { return }
      var f: CGPDFReal = 0, e: CGPDFReal = 0, d: CGPDFReal = 0
      var c: CGPDFReal = 0, b: CGPDFReal = 0, a: CGPDFReal = 0
      if CGPDFScannerPopNumber(scanner, &f), CGPDFScannerPopNumber(scanner, &e),
         CGPDFScannerPopNumber(scanner, &d), CGPDFScannerPopNumber(scanner, &c),
         CGPDFScannerPopNumber(scanner, &b), CGPDFScannerPopNumber(scanner, &a) {
        let st = Unmanaged<PDFScanState>.fromOpaque(info).takeUnretainedValue()
        st.ctm = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f).concatenating(st.ctm)
      }
    }
    CGPDFOperatorTableSetCallback(table, "Tm") { scanner, info in
      guard let info else { return }
      var f: CGPDFReal = 0, e: CGPDFReal = 0, d: CGPDFReal = 0
      var c: CGPDFReal = 0, b: CGPDFReal = 0, a: CGPDFReal = 0
      if CGPDFScannerPopNumber(scanner, &f), CGPDFScannerPopNumber(scanner, &e),
         CGPDFScannerPopNumber(scanner, &d), CGPDFScannerPopNumber(scanner, &c),
         CGPDFScannerPopNumber(scanner, &b), CGPDFScannerPopNumber(scanner, &a) {
        let st = Unmanaged<PDFScanState>.fromOpaque(info).takeUnretainedValue()
        st.textMatrix = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f)
      }
    }
    CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
      guard let info else { return }
      var size: CGPDFReal = 0
      if CGPDFScannerPopNumber(scanner, &size) {
        let st = Unmanaged<PDFScanState>.fromOpaque(info).takeUnretainedValue()
        st.fontSize = CGFloat(size)
        let combined = st.textMatrix.concatenating(st.ctm)
        st.effectiveSize = abs(st.fontSize * hypot(combined.a, combined.b))
      }
    }
    for op in ["Tj", "TJ"] {
      CGPDFOperatorTableSetCallback(table, op) { _, info in
        guard let info else { return }
        let st = Unmanaged<PDFScanState>.fromOpaque(info).takeUnretainedValue()
        let combined = st.textMatrix.concatenating(st.ctm)
        st.effectiveSize = abs(st.fontSize * hypot(combined.a, combined.b))
      }
    }

    let contentStream = CGPDFContentStreamCreateWithPage(page)
    let scanner = CGPDFScannerCreate(contentStream, table, Unmanaged.passUnretained(state).toOpaque())
    CGPDFScannerScan(scanner)
    CGPDFScannerRelease(scanner)
    CGPDFContentStreamRelease(contentStream)
    return state.effectiveSize
  }

  private static func parseFixedPointHex(prefix: String, in name: String) -> Double? {
    guard let range = name.range(of: prefix) else { return nil }
    let hex = name[range.upperBound...].prefix { $0.isHexDigit }
    guard !hex.isEmpty, let value = UInt32(hex, radix: 16) else { return nil }
    return Double(value) / 65536.0
  }

  private static func staticWeightSuffix(in name: String) -> UIFont.Weight? {
    if name.hasSuffix("-Black") { return .black }
    if name.hasSuffix("-Heavy") { return .heavy }
    if name.hasSuffix("-Bold") { return .bold }
    if name.hasSuffix("-Semibold") { return .semibold }
    if name.hasSuffix("-Medium") { return .medium }
    return nil
  }
}

// MARK: - Feed Metadata Typography

/// Thread-safe secondary-scale measurement cache for one feed typography generation.
/// Replaces the previous main-actor `ImageRenderer` measurer so pronouns and metadata
/// lines are measured off the main actor with pure UIKit/CoreText metrics.
final class FeedMetadataTypography: @unchecked Sendable {
  let lineHeight: CGFloat
  private let measureAttributes: [NSAttributedString.Key: Any]
  private let pronounWidths = Mutex<[String: CGFloat]>([:])
  private static let cacheCapacity = 256

  init(font: UIFont, kerning: CGFloat) {
    self.lineHeight = ceil(font.lineHeight)
    self.measureAttributes = [.font: font, .kern: kerning]
  }

  func pronounSize(_ text: String?) -> CGSize? {
    guard let text, !text.isEmpty else { return nil }
    if let cachedWidth = pronounWidths.withLock({ $0[text] }) {
      return CGSize(width: cachedWidth, height: lineHeight)
    }
    let measuredWidth = ceil((text as NSString).size(withAttributes: measureAttributes).width)
    pronounWidths.withLock { table in
      if table.count >= Self.cacheCapacity {
        table.removeAll(keepingCapacity: true)
      }
      table[text] = measuredWidth
    }
    return CGSize(width: measuredWidth, height: lineHeight)
  }
}
#endif
