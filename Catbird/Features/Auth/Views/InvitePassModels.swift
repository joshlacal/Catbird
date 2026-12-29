//
//  InvitePassModels.swift
//  Catbird
//
//  Sky themes and canonical URL / QR code helpers shared by InviteFriendsView,
//  InviteScannerView, and StarterPackQRCodeCard.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// Six atmospheric sky themes for the QR pass card.
public enum InviteTheme: String, CaseIterable, Identifiable, Sendable {
  case dawn = "Dawn"
  case sunlight = "Sunlight"
  case day = "Day"
  case dusk = "Dusk"
  case twilight = "Twilight"
  case night = "Night"

  public var id: String { rawValue }

  public var displayName: LocalizedStringResource {
    switch self {
    case .dawn:
      return LocalizedStringResource("Dawn", comment: "Name of the Dawn color theme for the QR invite card.")
    case .sunlight:
      return LocalizedStringResource("Sunlight", comment: "Name of the Sunlight color theme for the QR invite card.")
    case .day:
      return LocalizedStringResource("Day", comment: "Name of the Day color theme for the QR invite card.")
    case .dusk:
      return LocalizedStringResource("Dusk", comment: "Name of the Dusk color theme for the QR invite card.")
    case .twilight:
      return LocalizedStringResource("Twilight", comment: "Name of the Twilight color theme for the QR invite card.")
    case .night:
      return LocalizedStringResource("Night", comment: "Name of the Night color theme for the QR invite card.")
    }
  }

  var palette: CatbirdInvitePalette.Entry {
    switch self {
    case .dawn: return CatbirdInvitePalette.dawn
    case .sunlight: return CatbirdInvitePalette.sunlight
    case .day: return CatbirdInvitePalette.day
    case .dusk: return CatbirdInvitePalette.dusk
    case .twilight: return CatbirdInvitePalette.twilight
    case .night: return CatbirdInvitePalette.night
    }
  }

  public var gradientColors: [Color] {
    palette.gradientColors
  }

  public var isDark: Bool {
    palette.isDark
  }

  public var foregroundColor: Color {
    palette.inkPrimary
  }

  public var secondaryForegroundColor: Color {
    palette.inkSecondary
  }

  public var qrBackgroundColor: Color {
    palette.qrBackground
  }

  public var qrForegroundColor: Color {
    palette.qrForeground
  }

  public var borderColor: Color {
    palette.border
  }

  /// Cycles through the six sky themes in either direction with wrap-around.
  public func stepping(by delta: Int) -> InviteTheme {
    let all = Self.allCases
    guard let current = all.firstIndex(of: self), !all.isEmpty else { return self }
    let next = (current + delta % all.count + all.count) % all.count
    return all[next]
  }
}

/// Helper for generating canonical invite URLs, rendering QR codes, and decoding QR payloads.
public enum InviteURLHelper {
  public static func canonicalInviteURL(for handle: String) -> URL? {
    let clean = handle.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    guard !clean.isEmpty else { return nil }
    return URL(string: "https://bsky.app/profile/\(clean)")
  }

  public static func displayURLText(for url: URL) -> String {
    let raw = url.absoluteString
    if raw.hasPrefix("https://") {
      return String(raw.dropFirst("https://".count))
    }
    if raw.hasPrefix("http://") {
      return String(raw.dropFirst("http://".count))
    }
    return raw
  }

  public static func parseProfilePayload(_ payload: String) -> String? {
    let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let urlString: String
    if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
      urlString = "https://\(trimmed)"
    } else {
      urlString = trimmed
    }

    guard let url = URL(string: urlString),
      let host = url.host?.lowercased(),
      host == "bsky.app" || host == "www.bsky.app"
    else {
      return nil
    }

    let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
    guard components.count >= 2, components[0].lowercased() == "profile" else {
      return nil
    }

    let handleOrDID = components[1].trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    guard !handleOrDID.isEmpty else { return nil }
    return handleOrDID
  }

  public static func generateQRCode(from string: String, size: CGFloat = 200) -> PlatformImage? {
    let data = Data(string.utf8)
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")

    guard let outputImage = filter.outputImage else { return nil }

    let scaleX = size / outputImage.extent.size.width
    let scaleY = size / outputImage.extent.size.height
    let transformedImage = outputImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

    let context = CIContext(options: nil)
    guard let cgImage = context.createCGImage(transformedImage, from: transformedImage.extent) else {
      return nil
    }
    #if os(iOS)
      return UIImage(cgImage: cgImage)
    #elseif os(macOS)
      return NSImage(cgImage: cgImage, size: CGSize(width: size, height: size))
    #endif
  }

  /// Decodes the first QR code payload embedded in raw image data (e.g. from PhotosPicker).
  public static func decodeQRCode(from imageData: Data) -> String? {
    guard let ciImage = CIImage(data: imageData) else { return nil }
    let detector = CIDetector(
      ofType: CIDetectorTypeQRCode,
      context: nil,
      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
    )
    let features = detector?.features(in: ciImage) ?? []
    for case let qrFeature as CIQRCodeFeature in features {
      if let payload = qrFeature.messageString, !payload.isEmpty {
        return payload
      }
    }
    return nil
  }
}
