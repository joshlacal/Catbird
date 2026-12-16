//
//  ClusterTrendingTopicsView.swift
//  Catbird
//
//  Localized "Trending in Your Communities" source bar and velocity formatter,
//  built strictly on CatbirdTokens, CatbirdTheme, and Kit primitives.
//

import SwiftUI
import Petrel

// MARK: - Velocity Formatting

enum ClusterTrendVelocityFormatter {
  static func compactCount(_ count: Int) -> String {
    if count >= 1_000_000 {
      return String(format: "%.1fM", Double(count) / 1_000_000.0)
    } else if count >= 1_000 {
      return String(format: "%.1fK", Double(count) / 1_000.0)
    } else {
      return "\(max(0, count))"
    }
  }

  static func postsLabel(count: Int, locale: Locale = .current) -> String {
    let formatted = compactCount(count)
    var resource = LocalizedStringResource(
      "\(formatted) posts",
      comment: "Post velocity count for a localized community trend."
    )
    resource.locale = locale
    return String(localized: resource)
  }

  static func authorsLabel(count: Int, locale: Locale = .current) -> String {
    let formatted = compactCount(count)
    var resource = LocalizedStringResource(
      "\(formatted) people",
      comment: "Unique author velocity count for a localized community trend."
    )
    resource.locale = locale
    return String(localized: resource)
  }

  static func liftBadgeText(lift: Double, locale: Locale = .current) -> String? {
    guard lift >= 2.0 else { return nil }
    let multiplier = String(format: "%.1f", lift)
    var resource = LocalizedStringResource(
      "\(multiplier)× usual",
      comment: "Velocity multiplier showing how much faster a community trend is growing compared to baseline."
    )
    resource.locale = locale
    return String(localized: resource)
  }
}

// MARK: - Source Switcher Bar

struct ClusterTrendSourceBar: View {
  let selectedSource: TrendingTopicsSource
  let onSelect: (TrendingTopicsSource) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        CatbirdChip(
          title: LocalizedStringKey("Your Communities"),
          systemImage: "sparkles",
          isSelected: selectedSource == .communities,
          size: .sm
        ) {
          Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
            onSelect(.communities)
          }
        }
        CatbirdChip(
          title: LocalizedStringKey("Global"),
          systemImage: "globe",
          isSelected: selectedSource == .global,
          size: .sm
        ) {
          Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
            onSelect(.global)
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
    }
  }
}
