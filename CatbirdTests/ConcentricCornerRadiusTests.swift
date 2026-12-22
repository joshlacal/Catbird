//
//  ConcentricCornerRadiusTests.swift
//  CatbirdTests
//
//  Unit, runtime inspector, and visual snapshot tests verifying concentric
//  `.continuous` corner radii (`outer = inner + inset`, clamped to `Radius.xs`)
//  across standalone and quote-nested SwiftUI embed views.
//

import Foundation
import SwiftUI
import Testing
@testable import Catbird

#if os(iOS) && DEBUG
import CoreGraphics
import Nuke
import Petrel
import UIKit
#endif

// MARK: - Concentric Radius Math & Scale Tests (Cross-Platform)

@Suite("ConcentricCornerRadius computation")
struct ConcentricCornerRadiusMathTests {

  @Test("Exact concentric pairs satisfy outer == inner + inset on Catbird's Radius scale")
  func exactConcentricPairs() {
    // Quote card (16pt) + Space.sm (8pt) -> nested embed (8pt)
    let nestedInQuote = ConcentricCornerRadius.inner(
      outer: ConcentricCornerRadius.quoteCard,
      inset: ConcentricCornerRadius.quoteCardPadding
    )
    #expect(nestedInQuote == .sm)
    #expect(ConcentricCornerRadius.quoteCard.value == nestedInQuote.value + ConcentricCornerRadius.quoteCardPadding)

    // Standalone external link card (12pt) + Space.xs (4pt) -> thumbnail (8pt)
    let standaloneThumb = ConcentricCornerRadius.inner(
      outer: ConcentricCornerRadius.standaloneEmbed,
      inset: ConcentricCornerRadius.externalCardPadding
    )
    #expect(standaloneThumb == .sm)
    #expect(ConcentricCornerRadius.standaloneEmbed.value == standaloneThumb.value + ConcentricCornerRadius.externalCardPadding)

    // Standalone thumbnail (8pt) + Space.xs (4pt) -> authority pill (4pt)
    let standalonePill = ConcentricCornerRadius.inner(
      outer: standaloneThumb,
      inset: ConcentricCornerRadius.mediaOverlayInset
    )
    #expect(standalonePill == .xs)
    #expect(standaloneThumb.value == standalonePill.value + ConcentricCornerRadius.mediaOverlayInset)

    // Nested external link card (8pt) + Space.xs (4pt) -> nested thumbnail (4pt)
    let nestedThumb = ConcentricCornerRadius.inner(
      outer: nestedInQuote,
      inset: ConcentricCornerRadius.externalCardPadding
    )
    #expect(nestedThumb == .xs)
    #expect(nestedInQuote.value == nestedThumb.value + ConcentricCornerRadius.externalCardPadding)

    // Additional on-scale concentric pairs
    #expect(ConcentricCornerRadius.inner(outer: .lg, inset: Space.md) == .xs)
    #expect(ConcentricCornerRadius.inner(outer: .xl, inset: Space.sm) == .lg)
    #expect(ConcentricCornerRadius.inner(outer: .xl, inset: Space.md) == .md)
  }

  @Test("Deep nesting clamps cleanly to Radius.xs (4pt) and never produces off-scale radii")
  func deepNestingClampsToMinimumRadius() {
    var current = ConcentricCornerRadius.quoteCard
    var sequence: [Radius] = [current]

    for _ in 0..<5 {
      let next = ConcentricCornerRadius.inner(outer: current, inset: Space.sm)
      #expect(next.value <= current.value)
      #expect(Radius.allCases.contains(next))
      sequence.append(next)
      current = next
    }

    #expect(sequence == [.lg, .sm, .xs, .xs, .xs, .xs])

    // Nested thumbnail (4pt) + overlay inset (4pt) stays clamped at Radius.xs (4pt)
    let deeplyNestedPill = ConcentricCornerRadius.inner(
      outer: .xs,
      inset: ConcentricCornerRadius.mediaOverlayInset
    )
    #expect(deeplyNestedPill == .xs)
  }

  @Test("Zero, negative, and off-scale insets stay monotonic and on-scale")
  func edgeInsetsStayMonotonicAndOnScale() {
    for radius in Radius.allCases {
      #expect(ConcentricCornerRadius.inner(outer: radius, inset: 0) == radius)
      #expect(ConcentricCornerRadius.inner(outer: radius, inset: -Space.sm) == radius)
    }

    // 16 - 6 = 10 -> picks largest on-scale token <= 10 (Radius.sm = 8pt), never 12pt
    #expect(ConcentricCornerRadius.inner(outer: .lg, inset: 6) == .sm)

    // Custom minimum cannot exceed outer radius
    #expect(ConcentricCornerRadius.inner(outer: .sm, inset: Space.xs, minimum: .md) == .sm)
    #expect(ConcentricCornerRadius.inner(outer: .xs, inset: Space.xs, minimum: .sm) == .xs)
  }

  @Test("Standalone vs quote-nested environment defaults and container promotion")
  func standaloneVsQuoteNestedResolution() {
    let defaultEnv = EnvironmentValues()
    #expect(defaultEnv.embedCornerRadius == .md)

    // Top-level quote card promotes from default .md to .lg (16pt) so nested embeds get .sm (8pt)
    #expect(ConcentricCornerRadius.quoteContainerRadius(enclosing: .md) == .lg)
    #expect(ConcentricCornerRadius.quoteContainerRadius(enclosing: .lg) == .lg)

    // Already-nested quote cards respect enclosing concentric radius
    #expect(ConcentricCornerRadius.quoteContainerRadius(enclosing: .sm) == .sm)
    #expect(ConcentricCornerRadius.quoteContainerRadius(enclosing: .xs) == .xs)
  }

  @Test("Every resolved radius shape uses .continuous corner style and exact token size")
  func shapesAreAlwaysContinuous() {
    for radius in Radius.allCases {
      let shape = ConcentricCornerRadius.shape(for: radius)
      #expect(shape.style == .continuous)
      #expect(shape.cornerSize == CGSize(width: radius.value, height: radius.value))
    }
  }
}

// MARK: - iOS Simulator Runtime Audit & Visual Snapshots

#if os(iOS) && DEBUG
@Suite("Concentric nested embed corners", .serialized)
@MainActor
struct ConcentricCornerRadiusTests {

    /// Left off, every later test in the process ran its animations straight to the end.
    @Test("A catalog session turns animations off only until its cleanup")
    func catalogSessionRestoresAnimations() async throws {
      let wereEnabled = UIView.areAnimationsEnabled
      UIView.setAnimationsEnabled(true)
      defer { UIView.setAnimationsEnabled(wereEnabled) }
      let config = CatbirdCatalogLaunchConfig(disableAnimations: true)
      let session = try await CatbirdCatalogEnvironment.makeSession(for: config, strictOffline: true)
      #expect(!UIView.areAnimationsEnabled)
      session.cleanup()
      #expect(UIView.areAnimationsEnabled)
    }

  @Test("Quote+external and quote+images render with zero cornerRadius inspector violations in Light and Dark")
  func nestedEmbedsHaveZeroCornerRadiusViolations() async throws {
    let initialConfig = CatbirdCatalogLaunchConfig(
      surface: .feed,
      profile: .baselineLight,
      inspectorEnabled: false,
      disableAnimations: true,
      hideChrome: true
    )
    let session = try await CatbirdCatalogEnvironment.makeSession(for: initialConfig, strictOffline: true)
    defer {
      FontManager.overrideContentSizeCategory = nil
      session.cleanup()
    }

    let assets = try Self.makeSyntheticThumbnails()
    defer { assets.cleanup() }

    let quoteWithExternal = try Self.makeQuotedExternalRecord(thumbURL: assets.externalThumbURL)
    let quoteWithSingleImage = try Self.makeQuotedImagesRecord(imageURLs: [assets.photoOneURL])
    let quoteWithTwoImages = try Self.makeQuotedImagesRecord(imageURLs: [assets.photoOneURL, assets.photoTwoURL])

    let profiles: [(name: String, config: CatbirdCatalogLaunchConfig, style: UIUserInterfaceStyle, themeLabel: String)] = [
      (
        name: "light",
        config: CatbirdCatalogLaunchConfig(
          surface: .feed,
          profile: .baselineLight,
          inspectorEnabled: false,
          disableAnimations: true,
          hideChrome: true
        ),
        style: .light,
        themeLabel: "light"
      ),
      (
        name: "dark",
        config: CatbirdCatalogLaunchConfig(
          surface: .feed,
          profile: .dimAccentTrap,
          inspectorEnabled: false,
          disableAnimations: true,
          hideChrome: true
        ),
        style: .dark,
        themeLabel: "dim"
      ),
    ]

    for entry in profiles {
      session.apply(config: entry.config)
      let externalOracleConfig = CatbirdSnapshotOracle.Config(
        viewportSize: CGSize(width: 393, height: 640),
        scale: 3.0,
        userInterfaceStyle: entry.style,
        contentSizeCategory: .large,
        layoutDirection: .leftToRight,
        safeAreaInsets: .zero,
        settlePasses: 10,
        settleDelayMilliseconds: 30
      )

      // 1. Quoted post containing an external link card with thumbnail (matching Josh's screenshot).
      let externalSurface = NestedEmbedSnapshotHost(
        session: session,
        config: entry.config
      ) {
        VStack(alignment: .leading, spacing: Space.lg) {
          RecordEmbedView(
            record: .appBskyEmbedRecordViewRecord(quoteWithExternal),
              path: .constant(CatbirdNavigationPath())
          )
          .environment(\.postID, "snapshot-quote-external")
        }
        .padding(Space.lg)
      }

      let externalAudit = CatbirdDesignAuditContext(
        surface: "quote-external",
        profile: entry.name,
        theme: entry.themeLabel,
        accent: entry.config.accentColor,
        fontStyle: entry.config.fontStyle,
        dynamicType: "L",
        reduceTransparency: false,
        reduceMotion: true,
        highContrast: false
      )
      let externalResult = try await CatbirdSnapshotOracle.captureAndAudit(
        externalSurface,
        config: externalOracleConfig,
        auditContext: externalAudit
      )
      #expect(!externalResult.pngData.isEmpty)
      let externalCornerViolations = externalResult.auditReport.violations.filter { $0.category == .cornerRadius }
      #expect(
        externalCornerViolations.isEmpty,
        "quote-external__\(entry.name) has cornerRadius violations: \(externalCornerViolations.map(\.message))"
      )

      // 2. Quoted posts containing single-image and two-image grids.
      let imagesSurface = NestedEmbedSnapshotHost(
        session: session,
        config: entry.config
      ) {
        VStack(alignment: .leading, spacing: Space.lg) {
          RecordEmbedView(
            record: .appBskyEmbedRecordViewRecord(quoteWithSingleImage),
              path: .constant(CatbirdNavigationPath())
          )
          .environment(\.postID, "snapshot-quote-image-1")

          RecordEmbedView(
            record: .appBskyEmbedRecordViewRecord(quoteWithTwoImages),
              path: .constant(CatbirdNavigationPath())
          )
          .environment(\.postID, "snapshot-quote-image-2")
        }
        .padding(Space.lg)
      }

      let imagesAudit = CatbirdDesignAuditContext(
        surface: "quote-images",
        profile: entry.name,
        theme: entry.themeLabel,
        accent: entry.config.accentColor,
        fontStyle: entry.config.fontStyle,
        dynamicType: "L",
        reduceTransparency: false,
        reduceMotion: true,
        highContrast: false
      )
      let imagesResult = try await CatbirdSnapshotOracle.captureAndAudit(
        imagesSurface,
        config: CatbirdSnapshotOracle.Config(
          viewportSize: CGSize(width: 393, height: 780),
          scale: 3.0,
          userInterfaceStyle: entry.style,
          contentSizeCategory: .large,
          layoutDirection: .leftToRight,
          safeAreaInsets: .zero,
          settlePasses: 10,
          settleDelayMilliseconds: 30
        ),
        auditContext: imagesAudit
      )
      #expect(!imagesResult.pngData.isEmpty)
      let imageCornerViolations = imagesResult.auditReport.violations.filter { $0.category == .cornerRadius }
      #expect(
        imageCornerViolations.isEmpty,
        "quote-images__\(entry.name) has cornerRadius violations: \(imageCornerViolations.map(\.message))"
      )
    }
  }

  // MARK: - Fixtures

  private struct SyntheticThumbnails {
    let directory: URL
    let externalThumbURL: URL
    let photoOneURL: URL
    let photoTwoURL: URL
    let seededRequests: [ImageRequest]

    func cleanup() {
      for req in seededRequests {
        ImageLoadingManager.shared.pipeline.cache[req] = nil
      }
      try? FileManager.default.removeItem(at: directory)
    }
  }

  private static func makeSyntheticThumbnails() throws -> SyntheticThumbnails {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("catbird-nested-corners-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let externalImage = drawGeometricGraphic(
      size: CGSize(width: 764, height: 400),
      background: UIColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1.0),
      accentA: UIColor(red: 0.90, green: 0.34, blue: 0.21, alpha: 1.0),
      accentB: UIColor(red: 0.38, green: 0.62, blue: 0.89, alpha: 1.0),
      accentC: UIColor(red: 0.96, green: 0.86, blue: 0.48, alpha: 1.0)
    )
    let photoOne = drawGeometricGraphic(
      size: CGSize(width: 600, height: 400),
      background: UIColor(red: 0.12, green: 0.24, blue: 0.38, alpha: 1.0),
      accentA: UIColor(red: 0.95, green: 0.56, blue: 0.25, alpha: 1.0),
      accentB: UIColor(red: 0.28, green: 0.78, blue: 0.68, alpha: 1.0),
      accentC: UIColor(red: 0.98, green: 0.92, blue: 0.62, alpha: 1.0)
    )
    let photoTwo = drawGeometricGraphic(
      size: CGSize(width: 600, height: 400),
      background: UIColor(red: 0.22, green: 0.14, blue: 0.32, alpha: 1.0),
      accentA: UIColor(red: 0.92, green: 0.36, blue: 0.56, alpha: 1.0),
      accentB: UIColor(red: 0.44, green: 0.72, blue: 0.96, alpha: 1.0),
      accentC: UIColor(red: 0.76, green: 0.92, blue: 0.52, alpha: 1.0)
    )

    let externalThumbURL = dir.appendingPathComponent("external-thumb.png")
    let photoOneURL = dir.appendingPathComponent("photo-1.png")
    let photoTwoURL = dir.appendingPathComponent("photo-2.png")

    try #require(externalImage.pngData()).write(to: externalThumbURL)
    try #require(photoOne.pngData()).write(to: photoOneURL)
    try #require(photoTwo.pngData()).write(to: photoTwoURL)

    var seeded: [ImageRequest] = []
    for scale in [CGFloat(2.0), CGFloat(3.0)] {
      if let req = ImageRequestFactory.image(
        externalThumbURL,
        pointSize: CGSize(width: 400, height: 210),
        scale: scale,
        contentMode: .aspectFill
      ) {
        ImageLoadingManager.shared.pipeline.cache[req] = ImageContainer(image: externalImage)
        seeded.append(req)
      }
    }

    return SyntheticThumbnails(
      directory: dir,
      externalThumbURL: externalThumbURL,
      photoOneURL: photoOneURL,
      photoTwoURL: photoTwoURL,
      seededRequests: seeded
    )
  }

  private static func drawGeometricGraphic(
    size: CGSize,
    background: UIColor,
    accentA: UIColor,
    accentB: UIColor,
    accentC: UIColor
  ) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
      let cg = ctx.cgContext
      background.setFill()
      cg.fill(CGRect(origin: .zero, size: size))

      // Subtle grid border to make corner clipping unmistakable.
      UIColor.white.withAlphaComponent(0.14).setStroke()
      cg.setLineWidth(4)
      cg.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2))

      // Circle (top-right)
      accentC.setFill()
      cg.fillEllipse(in: CGRect(x: size.width * 0.68, y: size.height * 0.12, width: size.height * 0.42, height: size.height * 0.42))

      // Rounded square (center)
      accentA.setFill()
      let square = CGRect(x: size.width * 0.42, y: size.height * 0.28, width: size.height * 0.46, height: size.height * 0.46)
      cg.addPath(UIBezierPath(roundedRect: square, cornerRadius: 16).cgPath)
      cg.fillPath()

      // Triangle (right)
      accentB.setFill()
      cg.beginPath()
      cg.move(to: CGPoint(x: size.width * 0.78, y: size.height * 0.34))
      cg.addLine(to: CGPoint(x: size.width * 0.92, y: size.height * 0.84))
      cg.addLine(to: CGPoint(x: size.width * 0.64, y: size.height * 0.84))
      cg.closePath()
      cg.fillPath()

      // Stylized left emblem
      UIColor(white: 0.72, alpha: 1.0).setFill()
      cg.fillEllipse(in: CGRect(x: size.width * 0.08, y: size.height * 0.22, width: size.height * 0.52, height: size.height * 0.52))
    }
  }

  private static func makeQuotedExternalRecord(thumbURL: URL) throws -> AppBskyEmbedRecord.ViewRecord {
    let uriString = "at://did:plc:gimpexample/app.bsky.feed.post/3shapeupdate1"
    let author = try AppBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:gimpexample"),
      handle: Handle(handleString: "gimp.org"),
      displayName: "GNU Image Manipulation Program"
    )
    let feedPost = AppBskyFeedPost(
      text: "A progress update - work on a new shape tool for GIMP, finally.\n\nThis is not yet part of the stable release branch, but it's getting closer!",
      createdAt: ATProtocolDate(date: Date().addingTimeInterval(-86_400))
    )
    let external = AppBskyEmbedExternal.ViewExternal(
      uri: URI(uriString: "https://www.gimp.org/news/2026/11/shape-tool-update"),
      title: "GIMP - Development Update - Shape Tool",
      description: "Development Update - Shape Tool",
      thumb: URI(uriString: thumbURL.absoluteString)
    )
    return AppBskyEmbedRecord.ViewRecord(
      uri: try ATProtocolURI(uriString: uriString),
      cid: CIDString(CID.fromDAGCBOR(Data(uriString.utf8))),
      author: author,
      value: .record(feedPost),
      labels: nil,
      embeds: [.appBskyEmbedExternalView(AppBskyEmbedExternal.View(external: external))],
      indexedAt: ATProtocolDate(date: Date().addingTimeInterval(-86_400))
    )
  }

  private static func makeQuotedImagesRecord(imageURLs: [URL]) throws -> AppBskyEmbedRecord.ViewRecord {
    let uriString = "at://did:plc:photoexample/app.bsky.feed.post/3photoquote\(imageURLs.count)"
    let author = try AppBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:photoexample"),
      handle: Handle(handleString: "catbird.blue"),
      displayName: "Catbird Design"
    )
    let feedPost = AppBskyFeedPost(
      text: imageURLs.count == 1
        ? "Single photo inside a quoted post — concentric continuous corners."
        : "Two-photo grid inside a quoted post — clean outer concentric corners.",
      createdAt: ATProtocolDate(date: Date().addingTimeInterval(-7_200))
    )
    let viewImages = imageURLs.enumerated().map { idx, url in
      AppBskyEmbedImages.ViewImage(
        thumb: URI(uriString: url.absoluteString),
        fullsize: URI(uriString: url.absoluteString),
        alt: "Sample image \(idx + 1)",
        aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 600, height: 400)
      )
    }
    return AppBskyEmbedRecord.ViewRecord(
      uri: try ATProtocolURI(uriString: uriString),
      cid: CIDString(CID.fromDAGCBOR(Data(uriString.utf8))),
      author: author,
      value: .record(feedPost),
      labels: nil,
      embeds: [.appBskyEmbedImagesView(AppBskyEmbedImages.View(images: viewImages))],
      indexedAt: ATProtocolDate(date: Date().addingTimeInterval(-7_200))
    )
  }
}

private struct NestedEmbedSnapshotHost<Content: View>: View {
  let session: CatbirdCatalogSession
  let config: CatbirdCatalogLaunchConfig
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollView {
      content()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(CatbirdThemeSurfaceCanvas())
    .environment(session.appState)
    .environment(session.sceneContext)
    .environment(AppStateManager.shared)
    .modelContainer(session.modelContainer)
    .applyAppStateEnvironment(session.appState)
    .applyTheme(session.appState.themeManager)
    .fontManager(session.appState.fontManager)
    .environment(\.toastManager, session.appState.toastManager)
    .environment(\.isPreviewMode, true)
    .environment(\.previewNetworkMode, .mock)
    .environment(\.dynamicTypeSize, config.dynamicType)
    .environment(\.layoutDirection, config.layoutDirection)
    .preferredColorScheme(config.preferredColorScheme)
  }
}

private struct CatbirdThemeSurfaceCanvas: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    theme.surface(.canvas).ignoresSafeArea()
  }
}
#endif
