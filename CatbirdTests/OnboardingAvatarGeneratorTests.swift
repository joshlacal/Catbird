//
//  OnboardingAvatarGeneratorTests.swift
//  CatbirdTests
//
//  Tests for Catbird's license-clean vector emblem, monogram initials, brand gradient,
//  and existing-avatar preservation logic in OnboardingAvatarStep / OnboardingAvatarEmblems.
//

import CoreGraphics
import Foundation
import ImageIO
import Petrel
import SwiftUI
import Testing
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Onboarding Avatar Generator Tests")
struct OnboardingAvatarGeneratorTests {

  // MARK: - Helpers

  private func decodeDimensions(from data: Data) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int
    else {
      return nil
    }
    return (width, height)
  }

  private func samplePixelRGBA(in cgImage: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)? {
    guard x >= 0, y >= 0, x < cgImage.width, y < cgImage.height else { return nil }
    var pixel = [UInt8](repeating: 0, count: 4)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: &pixel,
      width: 1,
      height: 1,
      bitsPerComponent: 8,
      bytesPerRow: 4,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return nil
    }
    context.draw(
      cgImage,
      in: CGRect(x: -CGFloat(x), y: -CGFloat(cgImage.height - 1 - y), width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
    )
    return (pixel[0], pixel[1], pixel[2], pixel[3])
  }

  /// Counts bright near-white foreground pixels inside the center safe zone of a rendered avatar.
  private func countForegroundPixels(in cgImage: CGImage) -> Int {
    let width = cgImage.width
    let height = cgImage.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: &bytes,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return 0
    }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

    var foregroundCount = 0
    let startX = width / 5
    let endX = width - startX
    let startY = height / 5
    let endY = height - startY
    for y in startY..<endY {
      let rowOffset = y * width * 4
      for x in startX..<endX {
        let idx = rowOffset + x * 4
        if bytes[idx] >= 245 && bytes[idx + 1] >= 245 && bytes[idx + 2] >= 245 {
          foregroundCount += 1
        }
      }
    }
    return foregroundCount
  }

  // MARK: - Emblems

  @Test("All 16 emblems have unique IDs, non-empty localized names, and non-empty Paths")
  func allEmblemsProduceNonEmptyPaths() {
    let emblems = OnboardingAvatarEmblem.allCases
    #expect(emblems.count == 16)

    let uniqueIDs = Set(emblems.map(\.id))
    #expect(uniqueIDs.count == emblems.count)

    let gridRect = CGRect(x: 0, y: 0, width: 24, height: 24)
    let exportRect = CGRect(x: 0, y: 0, width: 580, height: 580)

    for emblem in emblems {
      let localized = String(localized: emblem.localizedName)
      #expect(!localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

      let smallPath = emblem.path(in: gridRect)
      #expect(!smallPath.isEmpty, "Emblem \(emblem.rawValue) produced empty 24pt path")
      #expect(smallPath.boundingRect.width > 8)
      #expect(smallPath.boundingRect.height > 8)

      let largePath = OnboardingAvatarEmblemShape(emblem: emblem).path(in: exportRect)
      #expect(!largePath.isEmpty, "Emblem \(emblem.rawValue) produced empty export path")
      #expect(largePath.boundingRect.width > 200)
      #expect(largePath.boundingRect.height > 200)
      #expect(largePath.boundingRect.minX >= -1)
      #expect(largePath.boundingRect.minY >= -1)
      #expect(largePath.boundingRect.maxX <= exportRect.maxX + 1)
      #expect(largePath.boundingRect.maxY <= exportRect.maxY + 1)
    }
  }

  @Test("All emblems render to crisp non-empty 1000x1000 square PNG/JPEG images under 1MB")
  func allEmblemsRenderToSquareUploadImages() {
    for emblem in OnboardingAvatarEmblem.allCases {
      let artwork = OnboardingAvatarArtwork.emblem(emblem, gradient: .catbird)
      let data = OnboardingAvatarRenderer.renderImageData(for: artwork)
      #expect(data != nil, "Failed to render image data for \(emblem.rawValue)")

      if let data {
        #expect(!data.isEmpty)
        #expect(data.count < 1_000_000, "Rendered avatar for \(emblem.rawValue) exceeded Bluesky 1MB blob limit")
        let dims = decodeDimensions(from: data)
        #expect(dims?.width == OnboardingAvatarRenderer.exportPixelSize)
        #expect(dims?.height == OnboardingAvatarRenderer.exportPixelSize)
      }

      // Verify foreground white pixels actually rendered on top of the gradient.
      let cgImage = OnboardingAvatarRenderer.renderCGImage(for: artwork, pixelSize: 200)
      #expect(cgImage != nil)
      if let cgImage {
        let fgPixels = countForegroundPixels(in: cgImage)
        #expect(fgPixels > 500, "Emblem \(emblem.rawValue) rendered too few foreground pixels (\(fgPixels))")
      }
    }
  }

  @Test("SwiftUI ImageRenderer renders emblem and initials artwork cleanly on MainActor")
  @MainActor
  func swiftUIImageRendererProducesSquareImage() {
    let emblemView = OnboardingAvatarArtworkView(
      artwork: .emblem(.catbird, gradient: .catbird),
      diameter: 140
    )
    let emblemRenderer = ImageRenderer(content: emblemView)
    emblemRenderer.scale = 2.0
    #expect(emblemRenderer.cgImage != nil)
    if let cgImage = emblemRenderer.cgImage {
      #expect(cgImage.width == 280)
      #expect(cgImage.height == 280)
    }

    let initialsView = OnboardingAvatarArtworkView(
      artwork: .initials("JL", gradient: .twilight),
      diameter: 140
    )
    let initialsRenderer = ImageRenderer(content: initialsView)
    initialsRenderer.scale = 2.0
    #expect(initialsRenderer.cgImage != nil)
    if let cgImage = initialsRenderer.cgImage {
      #expect(cgImage.width == 280)
      #expect(cgImage.height == 280)
    }
  }

  // MARK: - Brand Gradients

  @Test("All 8 brand gradients have distinct two-stop colors and render true gradients")
  func allBrandGradientsAreTwoStopAndRenderDistinctCorners() {
    let gradients = OnboardingAvatarGradient.allCases
    #expect(gradients.count == 8)

    for gradient in gradients {
      let localized = String(localized: gradient.localizedName)
      #expect(!localized.isEmpty)

      let stops = gradient.srgbStops
      #expect(stops.start != stops.end, "Gradient \(gradient.rawValue) collapsed to a flat solid color")

      let cgImage = OnboardingAvatarRenderer.renderCGImage(
        for: .emblem(.fourPointStar, gradient: gradient),
        pixelSize: 128
      )
      #expect(cgImage != nil)
      if let cgImage,
         let topLeft = samplePixelRGBA(in: cgImage, x: 2, y: 2),
         let bottomRight = samplePixelRGBA(in: cgImage, x: 125, y: 125)
      {
        let diff = abs(Int(topLeft.r) - Int(bottomRight.r))
          + abs(Int(topLeft.g) - Int(bottomRight.g))
          + abs(Int(topLeft.b) - Int(bottomRight.b))
        #expect(diff > 15, "Gradient \(gradient.rawValue) corners look flat (diff=\(diff))")
        #expect(topLeft.a == 255)
        #expect(bottomRight.a == 255)
      }
    }
  }

  // MARK: - Initials Derivation & Sanitization

  @Test("Initials derivation prefers display name, falls back to handle, and strips emoji")
  func initialsDerivationCoversNamesHandlesAndEmoji() {
    #expect(OnboardingAvatarInitials.derive(displayName: "Josh Lacalamito", handle: "josh.uno") == "JL")
    #expect(OnboardingAvatarInitials.derive(displayName: "Mary Jane Watson", handle: "mj.bsky.social") == "MW")
    #expect(OnboardingAvatarInitials.derive(displayName: "Catbird", handle: "catbird.blue") == "C")
    #expect(OnboardingAvatarInitials.derive(displayName: "  alex   rivera  ", handle: "alex.bsky.social") == "AR")

    // Leading / embedded emoji in display name must be stripped.
    #expect(OnboardingAvatarInitials.derive(displayName: "🦋 Josh Lacalamito ✨", handle: "josh.uno") == "JL")
    #expect(OnboardingAvatarInitials.derive(displayName: "🔥✨🎉", handle: "alice.bsky.social") == "A")

    // Handle fallback when display name is nil or blank.
    #expect(OnboardingAvatarInitials.derive(displayName: nil, handle: "alice.bsky.social") == "A")
    #expect(OnboardingAvatarInitials.derive(displayName: "   ", handle: "@jane_doe.bsky.social") == "JD")
    #expect(OnboardingAvatarInitials.derive(displayName: "", handle: "@cat-bird.blue") == "CB")

    // Neither display name nor handle has usable alphanumeric characters.
    #expect(OnboardingAvatarInitials.derive(displayName: nil, handle: nil) == "")
    #expect(OnboardingAvatarInitials.derive(displayName: "😎🌈", handle: "!!!") == "")
  }

  @Test("Initials sanitization trims, uppercases, clamps to 2 graphemes, and rejects all emoji")
  func initialsSanitizationClampsAndRejectsEmoji() {
    #expect(OnboardingAvatarInitials.sanitize("  abCde  ") == "AB")
    #expect(OnboardingAvatarInitials.sanitize("j") == "J")
    #expect(OnboardingAvatarInitials.sanitize("éñz") == "ÉÑ")
    #expect(OnboardingAvatarInitials.sanitize("ß") == "SS")
    #expect(OnboardingAvatarInitials.sanitize("42x") == "42")
    #expect(OnboardingAvatarInitials.sanitize("J😎L") == "JL")
    #expect(OnboardingAvatarInitials.sanitize("😀🐦❤️🇺🇸") == "")
    #expect(OnboardingAvatarInitials.sanitize("1️⃣2️⃣") == "")
    #expect(OnboardingAvatarInitials.sanitize("a-b_c") == "AB")
  }

  @Test("Initials monogram rendering produces crisp 1000x1000 square image and rejects empty input")
  func initialsRenderingProducesImageAndRejectsEmpty() {
    for monogram in ["A", "JL", "WW", "ÉÑ", "42"] {
      let artwork = OnboardingAvatarArtwork.initials(monogram, gradient: .midnight)
      let data = OnboardingAvatarRenderer.renderImageData(for: artwork)
      #expect(data != nil, "Failed to render monogram '\(monogram)'")
      if let data {
        #expect(!data.isEmpty)
        #expect(data.count < 1_000_000)
        let dims = decodeDimensions(from: data)
        #expect(dims?.width == OnboardingAvatarRenderer.exportPixelSize)
        #expect(dims?.height == OnboardingAvatarRenderer.exportPixelSize)
      }

      if let cgImage = OnboardingAvatarRenderer.renderCGImage(for: artwork, pixelSize: 200) {
        let fgPixels = countForegroundPixels(in: cgImage)
        #expect(fgPixels > 250, "Monogram '\(monogram)' rendered too few foreground pixels (\(fgPixels))")
      }
    }

    // Empty or emoji-only initials must not render an uploadable image.
    #expect(OnboardingAvatarRenderer.renderImageData(for: .initials("", gradient: .catbird)) == nil)
    #expect(OnboardingAvatarRenderer.renderImageData(for: .initials("😀✨", gradient: .catbird)) == nil)
  }

  // MARK: - Existing Avatar Preservation Policy

  @Test("Existing avatar is preserved when user did not customize")
  func existingAvatarPreservationPolicy() {
    // Existing avatar present + untouched emblem mode => do not upload
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .emblem,
        hasExistingAvatar: true,
        hasCustomizedAvatar: false,
        hasSelectedPhoto: false,
        sanitizedInitials: "JL"
      ) == false
    )

    // Existing avatar present + untouched initials mode => do not upload
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .initials,
        hasExistingAvatar: true,
        hasCustomizedAvatar: false,
        hasSelectedPhoto: false,
        sanitizedInitials: "JL"
      ) == false
    )

    // Existing avatar present + customized emblem => upload
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .emblem,
        hasExistingAvatar: true,
        hasCustomizedAvatar: true,
        hasSelectedPhoto: false,
        sanitizedInitials: ""
      ) == true
    )

    // Existing avatar present + customized initials => upload
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .initials,
        hasExistingAvatar: true,
        hasCustomizedAvatar: true,
        hasSelectedPhoto: false,
        sanitizedInitials: "JL"
      ) == true
    )

    // No existing avatar + default emblem => upload designed default avatar
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .emblem,
        hasExistingAvatar: false,
        hasCustomizedAvatar: false,
        hasSelectedPhoto: false,
        sanitizedInitials: ""
      ) == true
    )

    // Empty initials must never upload
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .initials,
        hasExistingAvatar: false,
        hasCustomizedAvatar: true,
        hasSelectedPhoto: false,
        sanitizedInitials: ""
      ) == false
    )

    // Photo mode uploads only when a photo has been picked
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .photo,
        hasExistingAvatar: false,
        hasCustomizedAvatar: false,
        hasSelectedPhoto: false,
        sanitizedInitials: ""
      ) == false
    )
    #expect(
      OnboardingAvatarStep.shouldUploadAvatar(
        mode: .photo,
        hasExistingAvatar: true,
        hasCustomizedAvatar: false,
        hasSelectedPhoto: true,
        sanitizedInitials: ""
      ) == true
    )
  }

  // MARK: - Hosted View Layout Verification

  #if os(iOS)
  @Test("OnboardingAvatarStep lays out cleanly across Emblem and Initials modes in Light and Dark themes")
  @MainActor
  func onboardingAvatarStepHostedLayout() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:avatar-creator-test", client: client)
    appState.currentUserProfile = try AppBskyActorDefs.ProfileViewBasic(
      did: DID(didString: appState.userDID),
      handle: Handle(handleString: "josh.uno"),
      displayName: "Josh Lacalamito",
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )

    let qaDir = ProcessInfo.processInfo.environment["AVATAR_QA_DIR"]
    if let qaDir {
      try FileManager.default.createDirectory(atPath: qaDir, withIntermediateDirectories: true)
    }

    let configurations: [(name: String, mode: OnboardingAvatarStep.AvatarCreationMode, emblem: OnboardingAvatarEmblem, gradient: OnboardingAvatarGradient, monogram: String, scheme: ColorScheme)] = [
      ("onboarding-avatar-emblem-light", .emblem, .catbird, .catbird, "", .light),
      ("onboarding-avatar-emblem-dark", .emblem, .crescent, .midnight, "", .dark),
      ("onboarding-avatar-initials-light", .initials, .catbird, .twilight, "JL", .light),
      ("onboarding-avatar-initials-dark", .initials, .catbird, .sunrise, "JL", .dark),
    ]

    let windowScene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first
    let screenSize = windowScene?.screen.bounds.size ?? CGSize(width: 402, height: 874)
    for config in configurations {
      let theme = CatbirdThemeColors.resolve(
        colorScheme: config.scheme,
        darkThemeMode: .dim
      )
      let root = NavigationStack {
        OnboardingAvatarStep(
          initialMode: config.mode,
          initialEmblem: config.emblem,
          initialGradient: config.gradient,
          initialMonogram: config.monogram,
          onContinue: {},
          onSkip: {}
        )
        .background(theme.surface(.canvas))
      }
      .environment(appState)
      .environment(\.catbirdTheme, theme)
      .preferredColorScheme(config.scheme)

      let window: UIWindow
      if let windowScene {
        window = UIWindow(windowScene: windowScene)
        window.frame = CGRect(origin: .zero, size: screenSize)
      } else {
        window = UIWindow(frame: CGRect(origin: .zero, size: screenSize))
      }
      window.windowLevel = .alert + 1
      window.overrideUserInterfaceStyle = config.scheme == .dark ? .dark : .light
      let controller = UIHostingController(rootView: root)
      controller.overrideUserInterfaceStyle = config.scheme == .dark ? .dark : .light
      window.rootViewController = controller
      window.makeKeyAndVisible()
      controller.view.frame = window.bounds
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(250))
      controller.view.layoutIfNeeded()

      #expect(controller.view.bounds.size == screenSize)

      if let qaDir {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        let renderer = UIGraphicsImageRenderer(size: screenSize, format: format)
        let snapshot = renderer.image { _ in
          window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        if let png = snapshot.pngData() {
          let path = (qaDir as NSString).appendingPathComponent("\(config.name).png")
          try png.write(to: URL(fileURLWithPath: path))
        }
      }
      window.isHidden = true
      window.rootViewController = nil
    }

    // Optional contact sheet of all 16 vector emblems + 8 gradients + 1000x1000 export samples.
    if let qaDir {
      let sheetView = VStack(spacing: 20) {
        Text("Catbird Vector Emblems (16) & Brand Gradients (8)")
          .font(.headline)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(116), spacing: 16), count: 4), spacing: 16) {
          ForEach(Array(OnboardingAvatarEmblem.allCases.enumerated()), id: \.element.id) { idx, emblem in
            let gradient = OnboardingAvatarGradient.allCases[idx % OnboardingAvatarGradient.allCases.count]
            VStack(spacing: 6) {
              OnboardingAvatarArtworkView(artwork: .emblem(emblem, gradient: gradient), diameter: 96)
              Text(emblem.localizedName)
                .font(.caption)
                .lineLimit(1)
            }
          }
        }
        HStack(spacing: 16) {
          ForEach(["JL", "CB", "A", "ÉÑ"], id: \.self) { letters in
            let gradIdx = ["JL", "CB", "A", "ÉÑ"].firstIndex(of: letters) ?? 0
            OnboardingAvatarArtworkView(
              artwork: .initials(letters, gradient: OnboardingAvatarGradient.allCases[gradIdx]),
              diameter: 96
            )
          }
        }
      }
      .padding(24)
      .background(Color(uiColor: .systemBackground))

      let renderer = ImageRenderer(content: sheetView)
      renderer.scale = 2.0
      if let cgImage = renderer.cgImage,
         let data = OnboardingAvatarRenderer.encode(cgImage: cgImage, utType: .png, quality: nil)
      {
        let path = (qaDir as NSString).appendingPathComponent("avatar-emblems-contact-sheet.png")
        try data.write(to: URL(fileURLWithPath: path))
      }

      // Also dump two raw 1000x1000 exported PNG files for direct pixel inspection.
      let rawExports: [(String, OnboardingAvatarArtwork)] = [
        ("export-1000-catbird.png", .emblem(.catbird, gradient: .catbird)),
        ("export-1000-monogram-jl.png", .initials("JL", gradient: .twilight)),
      ]
      for (filename, artwork) in rawExports {
        if let data = OnboardingAvatarRenderer.renderImageData(for: artwork) {
          let path = (qaDir as NSString).appendingPathComponent(filename)
          try data.write(to: URL(fileURLWithPath: path))
        }
      }
    }
  }
  #endif
}
