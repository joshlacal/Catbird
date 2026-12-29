//
//  LiveDurationDialView.swift
//  Catbird
//

import Foundation
import SwiftUI

/// Pure value helpers for Catbird's continuous live broadcast duration dial (15m to 6h in 15m steps).
enum LiveBroadcastDuration {
  static let minMinutes = 15
  static let maxMinutes = 360
  static let stepMinutes = 15
  static let stepCount = maxMinutes / stepMinutes

  /// Snaps and clamps any minute count to the canonical 15...360 minute grid.
  static func clamped(_ minutes: Int) -> Int {
    let clampedValue = min(max(minutes, minMinutes), maxMinutes)
    let rounded = Int((Double(clampedValue) / Double(stepMinutes)).rounded()) * stepMinutes
    return min(max(rounded, minMinutes), maxMinutes)
  }

  /// Steps `minutes` by `delta` increments of `stepMinutes`, clamped to `minMinutes...maxMinutes`.
  static func stepped(from minutes: Int, by steps: Int) -> Int {
    clamped(minutes + steps * stepMinutes)
  }

  /// Normalized arc progress in `(0, 1]` where `360` minutes fills a full circle.
  static func progress(for minutes: Int) -> Double {
    Double(clamped(minutes)) / Double(maxMinutes)
  }

  /// Converts a clockwise angle from 12 o'clock (in radians, `0..<2π`) to snapped duration minutes.
  static func minutes(forClockwiseRadians radians: Double) -> Int {
    let twoPi = Double.pi * 2
    let normalized = radians.truncatingRemainder(dividingBy: twoPi)
    let positive = normalized < 0 ? normalized + twoPi : normalized
    let fraction = positive / twoPi
    let rawSteps = Int((fraction * Double(stepCount)).rounded())
    let snappedSteps = rawSteps == 0 ? stepCount : min(max(rawSteps, 1), stepCount)
    return snappedSteps * stepMinutes
  }

  /// Computes the local expiration timestamp for a live session starting at `startDate`.
  static func endDate(from startDate: Date = Date(), durationMinutes: Int) -> Date {
    startDate.addingTimeInterval(TimeInterval(clamped(durationMinutes) * 60))
  }

  /// Formats the computed local end time (e.g. `3:15 PM`).
  static func formattedEndTime(
    from startDate: Date = Date(),
    durationMinutes: Int,
    locale: Locale = .current
  ) -> String {
    endDate(from: startDate, durationMinutes: durationMinutes).formatted(
      Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
    )
  }
}

/// Precision rotary dial for tuning live broadcast duration in 15-minute increments from 15m to 6h,
/// paired with an accessible stepper fallback.
struct LiveDurationDialView: View {
  @Binding var durationMinutes: Int
  var referenceDate: Date = Date()

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.locale) private var locale
  @State private var isDragging = false

  private let dialDiameter: CGFloat = 192
  private let trackWidth: CGFloat = Space.md
  private let knobDiameter: CGFloat = Space.xxl

  private var snappedMinutes: Int {
    LiveBroadcastDuration.clamped(durationMinutes)
  }

  private var progress: Double {
    LiveBroadcastDuration.progress(for: snappedMinutes)
  }

  private var durationText: String {
    LiveStatusManager.displayDuration(minutes: snappedMinutes, locale: locale)
  }

  private var endTimeText: String {
    LiveBroadcastDuration.formattedEndTime(
      from: referenceDate,
      durationMinutes: snappedMinutes,
      locale: locale
    )
  }

  var body: some View {
    VStack(spacing: Space.lg) {
      if dynamicTypeSize.isAccessibilitySize {
        // Preserve the full text size and keep the draggable track clear.
        readout
          .accessibilityHidden(true)  // The adjustable dial announces both values.
      }
      rotaryDial
      accessibleStepperControls
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.sm)
  }

  private var readout: some View {
    VStack(spacing: Space.xs) {
      Text(durationText)
        .appFont(AppTextRole.title3.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text("Ends \(endTimeText)", comment: "Computed local end time shown with the live broadcast duration dial")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .monospacedDigit()
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func dialTicks(radius: CGFloat) -> some View {
    let hour = theme.text(.secondary)
    let quarter = theme.border(.prominent)
    let step = Angle.degrees(360 / Double(LiveBroadcastDuration.stepCount))

    // The ticks are decorations on a single track, with no individual hit targets.
    return Canvas { context, size in
      context.translateBy(x: size.width / 2, y: size.height / 2)
      for index in 0..<LiveBroadcastDuration.stepCount {
        let isHour = index.isMultiple(of: 4)
        let height = isHour ? Space.sm : Space.xs
        let rect = CGRect(
          x: -Space.hairline / 2, y: -radius - height / 2, width: Space.hairline, height: height
        )
        context.fill(Capsule(style: .continuous).path(in: rect), with: .color(isHour ? hour : quarter))
        context.rotate(by: step)
      }
    }
    .frame(width: dialDiameter, height: dialDiameter)
    .allowsHitTesting(false)
  }

  private var rotaryDial: some View {
    let radius = (dialDiameter - knobDiameter) / 2
    let knobAngle = progress * Double.pi * 2 - Double.pi / 2
    let knobOffsetX = cos(knobAngle) * radius
    let knobOffsetY = sin(knobAngle) * radius

    return ZStack {
      // Inactive circular dial track
      Circle()
        .stroke(theme.border(.subtle), style: StrokeStyle(lineWidth: trackWidth, lineCap: .round))
        .frame(width: radius * 2, height: radius * 2)

      dialTicks(radius: radius - trackWidth)

      // Active duration arc
      Circle()
        .trim(from: 0, to: progress)
        .stroke(
          theme.accentChrome,
          style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
        )
        .rotationEffect(.degrees(-90))
        .frame(width: radius * 2, height: radius * 2)
        .catbirdAnimation(Motion.gesture, value: progress)

      // Tactile rotary knob
      Circle()
        .fill(theme.surface(.elevated))
        .overlay {
          Circle()
            .stroke(theme.accentChrome, lineWidth: Space.hairline)
        }
        .frame(width: knobDiameter, height: knobDiameter)
        .catbirdElevation(.raised)
        .offset(x: knobOffsetX, y: knobOffsetY)
        .catbirdAnimation(Motion.gesture, value: progress)

      if dynamicTypeSize.isAccessibilitySize {
        Image(systemName: "timer")
          .catbirdSymbol(.hero)
          .foregroundStyle(theme.text(.secondary))
      } else {
        readout
          .padding(.horizontal, Space.lg)
      }
    }
    .frame(width: dialDiameter, height: dialDiameter)
    .contentShape(Circle())
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { value in
          isDragging = true
          updateDuration(from: value.location)
        }
        .onEnded { value in
          updateDuration(from: value.location)
          isDragging = false
        }
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Broadcast duration", comment: "Accessibility label for live broadcast duration dial"))
    .accessibilityValue(
      Text(
        "\(durationText), ends at \(endTimeText)",
        comment: "Accessibility value for live broadcast duration dial"
      )
    )
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment:
        stepDuration(by: 1)
      case .decrement:
        stepDuration(by: -1)
      @unknown default:
        break
      }
    }
  }

  private var accessibleStepperControls: some View {
    HStack(spacing: Space.md) {
      CatbirdIconButton(
        systemImage: "minus",
        label: Text("Decrease duration by 15 minutes", comment: "Accessibility label for decreasing live duration"),
        size: .sm,
        style: .tonal
      ) {
        stepDuration(by: -1)
      }
      .disabled(snappedMinutes <= LiveBroadcastDuration.minMinutes)

      Text("15m steps · up to 6h", comment: "Hint caption for live duration dial range and increments")
        .appFont(AppTextRole.caption)
        .monospacedDigit()
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)

      CatbirdIconButton(
        systemImage: "plus",
        label: Text("Increase duration by 15 minutes", comment: "Accessibility label for increasing live duration"),
        size: .sm,
        style: .tonal
      ) {
        stepDuration(by: 1)
      }
      .disabled(snappedMinutes >= LiveBroadcastDuration.maxMinutes)
    }
  }

  private func updateDuration(from location: CGPoint) {
    let center = CGPoint(x: dialDiameter / 2, y: dialDiameter / 2)
    let deltaX = location.x - center.x
    let deltaY = location.y - center.y
    let distance = hypot(deltaX, deltaY)
    guard distance >= Space.lg else { return }

    // Measure angle clockwise from 12 o'clock (-π/2 in standard atan2 coordinates).
    let radians = atan2(deltaY, deltaX) + Double.pi / 2
    let nextMinutes = LiveBroadcastDuration.minutes(forClockwiseRadians: radians)
    if nextMinutes != durationMinutes {
      durationMinutes = nextMinutes
      PlatformHaptics.selection()
    }
  }

  private func stepDuration(by steps: Int) {
    let nextMinutes = LiveBroadcastDuration.stepped(from: snappedMinutes, by: steps)
    if nextMinutes != durationMinutes {
      durationMinutes = nextMinutes
      PlatformHaptics.selection()
    }
  }
}

/// Tokenized live broadcast preview card rendered inside `LiveStatusEditorSheet`.
struct LiveStatusPreviewCard: View {
  let imageURLString: String?
  let title: String
  let description: String?
  let apexDomain: String?
  let endTimeText: String

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      ZStack(alignment: .bottomLeading) {
        if let imageURLString, !imageURLString.isEmpty, let imageURL = URL(string: imageURLString) {
          AsyncImage(url: imageURL) { phase in
            switch phase {
            case .success(let image):
              image
                .resizable()
                .aspectRatio(16.0 / 9.0, contentMode: .fill)
                .clipped()
            default:
              BrandGradient.current(theme: theme)
                .aspectRatio(16.0 / 9.0, contentMode: .fill)
            }
          }
        } else {
          BrandGradient.current(theme: theme)
            .aspectRatio(16.0 / 9.0, contentMode: .fill)
        }

        CatbirdScrim.bottomGradient
          .allowsHitTesting(false)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text("LIVE", comment: "Badge indicating a live broadcast in the editor preview card")
            .appFont(AppTextRole.caption2.weight(.bold))
            .foregroundStyle(CatbirdScrim.inkPrimary)
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.hairline)
            .background(CatbirdScrim.statusBackdrop)
            .catbirdClipCapsule()

          Text(title)
            .appFont(AppTextRole.headline.weight(.bold))
            .foregroundStyle(CatbirdScrim.inkPrimary)
            .lineLimit(2)

          HStack(spacing: Space.sm) {
            if let apexDomain, !apexDomain.isEmpty {
              Text(verbatim: apexDomain)
                .appFont(AppTextRole.caption)
                .foregroundStyle(CatbirdScrim.inkSecondary)
            }

            Text("Ends \(endTimeText)", comment: "Computed local expiry timestamp on live preview card")
              .appFont(AppTextRole.caption)
              .monospacedDigit()
              .foregroundStyle(CatbirdScrim.inkSecondary)
          }
        }
        .padding(Space.md)
      }
      .aspectRatio(16.0 / 9.0, contentMode: .fit)
      .catbirdClip(.md)

      if let description, !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(2)
      }
    }
    .padding(.vertical, Space.xs)
    .accessibilityElement(children: .combine)
  }
}
