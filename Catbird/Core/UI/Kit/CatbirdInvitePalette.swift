//
//  CatbirdInvitePalette.swift
//  Catbird
//
//  Canonical atmospheric sky palettes and contrast-locked QR plate tokens for
//  `CatbirdQRPassCard` (`InviteFriendsView` and `StarterPackQRCodeCard`).
//

import SwiftUI

/// Atmospheric sky palettes and contrast-locked QR plate tokens for `CatbirdQRPassCard`.
///
/// All ink/background pairs maintain >= 7:1 contrast across Light, Dim, and OLED True Black exports.
enum CatbirdInvitePalette {
  struct Entry: Sendable {
    let gradientColors: [Color]
    let isDark: Bool
    let inkPrimary: Color
    let inkSecondary: Color
    let border: Color
    let avatarPlaceholderFill: Color
    let avatarRing: Color
    let qrBackground: Color
    let qrForeground: Color
    let qrPlateBorder: Color
  }

  private static let lightInkPrimary = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 1.0)
  private static let lightInkSecondary = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 0.78)
  private static let lightBorder = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 0.12)
  private static let lightAvatarPlaceholder = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.45)
  private static let lightAvatarRing = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.80)

  private static let darkInkPrimary = CatbirdScrim.inkPrimary
  private static let darkInkSecondary = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.86)
  private static let darkBorder = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.22)
  private static let darkAvatarPlaceholder = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.20)
  private static let darkAvatarRing = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.32)

  /// Locked pure light QR backing plate and pure black modules (21:1 contrast).
  static let qrBackground = CatbirdScrim.inkPrimary
  static let qrForeground = CatbirdScrim.backdrop
  static let qrPlateBorder = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 0.10)

  /// Dawn rose sky.
  static let dawn = Entry(
    gradientColors: [
      Color(.sRGB, red: 1.0, green: 0.90, blue: 0.90, opacity: 1.0),
      Color(.sRGB, red: 0.98, green: 0.74, blue: 0.74, opacity: 1.0)
    ],
    isDark: false,
    inkPrimary: lightInkPrimary,
    inkSecondary: lightInkSecondary,
    border: lightBorder,
    avatarPlaceholderFill: lightAvatarPlaceholder,
    avatarRing: lightAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Sunlight amber sky.
  static let sunlight = Entry(
    gradientColors: [
      Color(.sRGB, red: 1.0, green: 0.95, blue: 0.78, opacity: 1.0),
      Color(.sRGB, red: 1.0, green: 0.80, blue: 0.44, opacity: 1.0)
    ],
    isDark: false,
    inkPrimary: lightInkPrimary,
    inkSecondary: lightInkSecondary,
    border: lightBorder,
    avatarPlaceholderFill: lightAvatarPlaceholder,
    avatarRing: lightAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Day cerulean sky.
  static let day = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.86, green: 0.94, blue: 1.0, opacity: 1.0),
      Color(.sRGB, red: 0.62, green: 0.82, blue: 0.99, opacity: 1.0)
    ],
    isDark: false,
    inkPrimary: lightInkPrimary,
    inkSecondary: lightInkSecondary,
    border: lightBorder,
    avatarPlaceholderFill: lightAvatarPlaceholder,
    avatarRing: lightAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Dusk plum-sunset sky.
  static let dusk = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.56, green: 0.21, blue: 0.27, opacity: 1.0),
      Color(.sRGB, red: 0.31, green: 0.14, blue: 0.44, opacity: 1.0)
    ],
    isDark: true,
    inkPrimary: darkInkPrimary,
    inkSecondary: darkInkSecondary,
    border: darkBorder,
    avatarPlaceholderFill: darkAvatarPlaceholder,
    avatarRing: darkAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Twilight indigo sky.
  static let twilight = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.24, green: 0.17, blue: 0.48, opacity: 1.0),
      Color(.sRGB, red: 0.11, green: 0.12, blue: 0.32, opacity: 1.0)
    ],
    isDark: true,
    inkPrimary: darkInkPrimary,
    inkSecondary: darkInkSecondary,
    border: darkBorder,
    avatarPlaceholderFill: darkAvatarPlaceholder,
    avatarRing: darkAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Night slate sky.
  static let night = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.14, green: 0.17, blue: 0.24, opacity: 1.0),
      Color(.sRGB, red: 0.07, green: 0.08, blue: 0.13, opacity: 1.0)
    ],
    isDark: true,
    inkPrimary: darkInkPrimary,
    inkSecondary: darkInkSecondary,
    border: darkBorder,
    avatarPlaceholderFill: darkAvatarPlaceholder,
    avatarRing: darkAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )
}
