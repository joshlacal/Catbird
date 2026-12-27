import CoreGraphics
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@MainActor
enum AtmochiPixelInspection {
  static func matchesColor(
    _ actual: AtmochiTestFixtures.RGBA,
    expected: AtmochiTestFixtures.RGBA,
    tolerance: Int
  ) -> Bool {
    abs(Int(actual.red) - Int(expected.red)) <= tolerance
      && abs(Int(actual.green) - Int(expected.green)) <= tolerance
      && abs(Int(actual.blue) - Int(expected.blue)) <= tolerance
      && actual.alpha == expected.alpha
  }

  static func containsApproxColor(
    in cgImage: CGImage,
    target: AtmochiTestFixtures.RGBA,
    tolerance: Int
  ) -> Bool {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
    var raw = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
    let drawn = raw.withUnsafeMutableBytes { buf -> Bool in
      guard
        let ctx = CGContext(
          data: buf.baseAddress,
          width: cgImage.width,
          height: cgImage.height,
          bitsPerComponent: 8,
          bytesPerRow: cgImage.width * 4,
          space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return false }
      ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
      return true
    }
    guard drawn else { return false }
    for idx in stride(from: 0, to: raw.count, by: 4) where raw[idx + 3] >= 250 {
      if abs(Int(raw[idx]) - Int(target.red)) <= tolerance
        && abs(Int(raw[idx + 1]) - Int(target.green)) <= tolerance
        && abs(Int(raw[idx + 2]) - Int(target.blue)) <= tolerance
      {
        return true
      }
    }
    return false
  }

  static func hasRenderedCardColors(in cgImage: CGImage, minimumDistinct: Int = 8) -> Bool {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
    var raw = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
    let drawn = raw.withUnsafeMutableBytes { buf -> Bool in
      guard
        let ctx = CGContext(
          data: buf.baseAddress,
          width: cgImage.width,
          height: cgImage.height,
          bitsPerComponent: 8,
          bytesPerRow: cgImage.width * 4,
          space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return false }
      ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
      return true
    }
    guard drawn else { return false }
    var buckets = Set<Int>()
    for idx in stride(from: 0, to: raw.count, by: 16) {
      let quantized = (Int(raw[idx]) >> 3) << 10 | (Int(raw[idx + 1]) >> 3) << 5 | (Int(raw[idx + 2]) >> 3)
      buckets.insert(quantized)
      if buckets.count >= minimumDistinct {
        return true
      }
    }
    return false
  }
}

@MainActor
enum AtmochiRenderHarness {
  private static func awaitWindowScene() async -> UIWindowScene? {
    for _ in 0..<50 {
      if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
        return scene
      }
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(for: .milliseconds(20))
    }
    return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
  }

  static func mountAndTapButton<V: View>(in rootView: V, size: CGSize) async throws -> Bool {
    _ = await awaitWindowScene()
    let restoreAccessibility = AppAccessibility.enable()
    defer { restoreAccessibility() }

    let controller = UIHostingController(rootView: rootView)
    let window = makeWindow(size: size, interfaceStyle: .light)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    controller.view.frame = CGRect(origin: .zero, size: size)
    controller.view.setNeedsLayout()
    controller.view.layoutIfNeeded()
    window.layoutIfNeeded()

    for _ in 0..<25 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      let elements = AppAccessibility.elements(in: controller.view)
      if let button = elements.first(where: {
        $0.identifier == "profile.atmochi.visitRoom"
          || ($0.traits.contains(.button) && $0.label?.contains("atmochi.pet") == true)
      }) {
        return button.object.accessibilityActivate()
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  static func renderAfterDelay<V: View>(
    _ view: V,
    size: CGSize,
    delayMs: Int
  ) async throws -> UIImage {
    _ = await awaitWindowScene()
    let controller = UIHostingController(rootView: view)
    controller.overrideUserInterfaceStyle = .light
    let window = makeWindow(size: size, interfaceStyle: .light)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    controller.view.frame = CGRect(origin: .zero, size: size)
    controller.view.setNeedsLayout()
    controller.view.layoutIfNeeded()
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    try await Task.sleep(for: .milliseconds(delayMs))

    for attempt in 0..<15 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      let snapshot = captureHostedSnapshot(
        controller: controller,
        window: window,
        size: size,
        forceLayerRender: attempt == 14
      )
      if let cgImg = snapshot.cgImage, AtmochiPixelInspection.hasRenderedCardColors(in: cgImg) {
        return snapshot
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    return captureHostedSnapshot(controller: controller, window: window, size: size, forceLayerRender: false)
  }

  private static func captureHostedSnapshot(
    controller: UIViewController,
    window: UIWindow,
    size: CGSize,
    forceLayerRender: Bool
  ) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 2.0
    format.opaque = true
    format.preferredRange = .standard
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
      UIColor.white.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
      if !forceLayerRender, window.windowScene != nil {
        controller.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
      } else {
        controller.view.layer.render(in: ctx.cgContext)
      }
    }
  }

  static func measuredFittingHeight<V: View>(for view: V, width: CGFloat) -> CGFloat {
    let controller = UIHostingController(rootView: view.frame(width: width))
    let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
    return controller.sizeThatFits(in: target).height
  }

  static func renderShowcase(
    pet: VerifiedAtmochiPet,
    fallbackPet: VerifiedAtmochiPet,
    theme: CatbirdThemeColors,
    title: String
  ) throws -> UIImage {
    let scheme: ColorScheme = theme.isDark ? .dark : .light
    let style: UIUserInterfaceStyle = theme.isDark ? .dark : .light
    let preview = AtmochiSyntheticProfilePreview(
      pet: pet, fallbackPet: fallbackPet, theme: theme, colorScheme: scheme, modeTitle: title
    )
    return try renderView(preview, size: CGSize(width: 402, height: 532), scale: 3.0, interfaceStyle: style)
  }

  static func renderNarrowAX3(longPet: VerifiedAtmochiPet, theme: CatbirdThemeColors) throws -> UIImage {
    let narrowView = VStack(alignment: .leading, spacing: Space.md) {
      Text(verbatim: "320pt Narrow · AX3 · 32-Grapheme Name · Reduce Motion")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
      AtmochiProfilePetCard(pet: longPet, ownerHandle: "alice.bsky.social")
        .environment(\.dynamicTypeSize, .accessibility3)
    }
    .padding(Space.screenMargin)
    .frame(width: 320, height: 440, alignment: .topLeading)
    .background(theme.surface(.canvas))
    .environment(\.catbirdTheme, theme)
    .environment(\.colorScheme, .light)

    return try renderView(narrowView, size: CGSize(width: 320, height: 440), scale: 3.0, interfaceStyle: .light)
  }

  static func renderCardComparison(pet: VerifiedAtmochiPet, fallbackPet: VerifiedAtmochiPet) throws -> UIImage {
    let lightTheme = CatbirdThemeColors.resolve(colorScheme: .light)
    let darkTheme = CatbirdThemeColors.resolve(colorScheme: .dark, darkThemeMode: .dim)
    let comparison = VStack(alignment: .leading, spacing: Space.md) {
      AtmochiProfilePetCard(pet: pet, ownerHandle: "alice.bsky.social")
        .environment(\.catbirdTheme, lightTheme)
        .environment(\.colorScheme, .light)
      AtmochiProfilePetCard(pet: pet, ownerHandle: "alice.bsky.social")
        .environment(\.catbirdTheme, darkTheme)
        .environment(\.colorScheme, .dark)
      AtmochiProfilePetCard(pet: fallbackPet, ownerHandle: "sprout.bsky.social")
        .environment(\.catbirdTheme, lightTheme)
        .environment(\.colorScheme, .light)
    }
    .padding(Space.screenMargin)
    .frame(width: 402, height: 280, alignment: .topLeading)
    .background(lightTheme.surface(.canvas))

    return try renderView(comparison, size: CGSize(width: 402, height: 280), scale: 3.0, interfaceStyle: .light)
  }

  static func writeEvidenceIfRequested(
    _ images: [String: UIImage],
    sourceFile: String = #filePath
  ) throws {
    let resolvedPath: String?
    if let envPath = ProcessInfo.processInfo.environment["ATMOCHI_EVIDENCE_DIR"], !envPath.isEmpty {
      resolvedPath = envPath
    } else if sourceFile.contains("/.jj-ws/atmochi-591/") {
      resolvedPath =
        URL(fileURLWithPath: sourceFile)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("evidence", isDirectory: true)
        .path
    } else {
      resolvedPath = nil
    }
    guard let evidencePath = resolvedPath else { return }
    let dirURL = URL(fileURLWithPath: evidencePath, isDirectory: true)
    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
    for (filename, image) in images {
      try #require(image.pngData()).write(to: dirURL.appendingPathComponent(filename), options: .atomic)
    }
  }

  private static func makeWindow(size: CGSize, interfaceStyle: UIUserInterfaceStyle) -> UIWindow {
    let window: UIWindow
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
      window = UIWindow(windowScene: scene)
      window.frame = CGRect(origin: .zero, size: size)
    } else {
      window = UIWindow(frame: CGRect(origin: .zero, size: size))
    }
    window.overrideUserInterfaceStyle = interfaceStyle
    return window
  }

  static func renderView<V: View>(
    _ view: V,
    size: CGSize,
    scale: CGFloat,
    interfaceStyle: UIUserInterfaceStyle
  ) throws -> UIImage {
    let controller = UIHostingController(rootView: view)
    controller.overrideUserInterfaceStyle = interfaceStyle
    controller.view.backgroundColor = .clear

    let window = makeWindow(size: size, interfaceStyle: interfaceStyle)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    controller.view.frame = CGRect(origin: .zero, size: size)
    controller.view.setNeedsLayout()
    controller.view.layoutIfNeeded()
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))

    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    format.opaque = false
    format.preferredRange = .standard
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
      if window.windowScene != nil {
        controller.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
      } else {
        controller.view.layer.render(in: ctx.cgContext)
      }
    }
  }
}

struct AtmochiSyntheticProfilePreview: View {
  let pet: VerifiedAtmochiPet
  let fallbackPet: VerifiedAtmochiPet
  let theme: CatbirdThemeColors
  let colorScheme: ColorScheme
  let modeTitle: String

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text(verbatim: modeTitle)
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))

      headerIdentityRow
      Text(verbatim: "Pixel gardener & ATProto tinkerer. Raising Mochi on my own PDS.")
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))

      AtmochiProfilePetCard(pet: pet, ownerHandle: "alice.bsky.social")
      statisticsRow
      CatbirdHairline(extent: .fullWidth)
      fallbackSection
      Spacer(minLength: 0)
    }
    .padding(Space.screenMargin)
    .frame(width: 402, height: 532, alignment: .topLeading)
    .background(theme.surface(.canvas))
    .environment(\.catbirdTheme, theme)
    .environment(\.colorScheme, colorScheme)
  }

  private var headerIdentityRow: some View {
    HStack(spacing: Space.md) {
      CatbirdAvatarFallback(
        did: AtmochiTestFixtures.aliceDID, displayName: "Alice", handle: "alice.bsky.social", size: AvatarSize.xl
      )
      .clipShape(Circle())
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: "Alice").appFont(AppTextRole.title3.weight(.bold)).foregroundStyle(theme.text(.primary))
        Text(verbatim: "@alice.bsky.social").appFont(AppTextRole.subheadline).foregroundStyle(theme.text(.secondary))
      }
      Spacer()
      FollowButton(state: .following, size: .regular) {}
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private var statisticsRow: some View {
    HStack(spacing: Space.lg) {
      Text(verbatim: "64 Following").appFont(AppTextRole.subheadline).foregroundStyle(theme.text(.secondary))
      Text(verbatim: "128 Followers").appFont(AppTextRole.subheadline).foregroundStyle(theme.text(.secondary))
      Text(verbatim: "42 Posts").appFont(AppTextRole.subheadline).foregroundStyle(theme.text(.secondary))
    }
    .padding(.top, Space.xs)
  }

  private var fallbackSection: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(verbatim: "Optional Sprite Omitted (`spriteSheet == nil`):")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
      AtmochiProfilePetCard(pet: fallbackPet, ownerHandle: "sprout.bsky.social")
    }
  }
}
