//
//  AudioVisualizerService+StudioFrame.swift
//  Catbird
//
//  Studio frame renderer shared by AudioVisualizerPreview and exported video frames.
//

import CoreGraphics
import CoreText
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

struct AudioVisualizerFrameSpec: Sendable {
  let currentTime: TimeInterval
  let duration: TimeInterval
  let waveformPoints: [WaveformPoint]
  let username: String
  let accentColor: Color
  let videoSize: CGSize
  let showProfileOverlay: Bool
  let foregroundColor: Color

  init(
    currentTime: TimeInterval,
    duration: TimeInterval,
    waveformPoints: [WaveformPoint],
    username: String,
    accentColor: Color,
    videoSize: CGSize,
    showProfileOverlay: Bool = true,
    foregroundColor: Color = .white
  ) {
    self.currentTime = currentTime
    self.duration = duration
    self.waveformPoints = waveformPoints
    self.username = username
    self.accentColor = accentColor
    self.videoSize = videoSize
    self.showProfileOverlay = showProfileOverlay
    self.foregroundColor = foregroundColor
  }
}

/// Frozen before the first suspension and reused across retries of this export.
struct AudioVisualizerExportStyle: Sendable {
  let username: String
  let accentColor: Color
  let foregroundColor: Color
  let showProfileOverlay: Bool
  let avatarURL: String?

  @MainActor
  func prepareFrame(
    duration: TimeInterval, waveformPoints: [WaveformPoint], videoSize: CGSize,
    loadAvatar: @MainActor (String) async -> CGImage?
  ) async throws -> AudioVisualizerStudioFrame {
    try Task.checkCancellation()
    var avatar: CGImage?
    if showProfileOverlay, let avatarURL {
      avatar = await loadAvatar(avatarURL)
      try Task.checkCancellation()
    }
    let spec = AudioVisualizerFrameSpec(
      currentTime: 0, duration: duration, waveformPoints: waveformPoints, username: username,
      accentColor: accentColor, videoSize: videoSize, showProfileOverlay: showProfileOverlay,
      foregroundColor: foregroundColor
    )
    return AudioVisualizerStudioFrame(spec: spec, avatar: avatar)
  }
}

extension AudioVisualizerService {
  func renderStudioFrameContent(context: CGContext, spec: AudioVisualizerFrameSpec) {
    let avatar = spec.showProfileOverlay ? self.profileImageCache : nil
    AudioVisualizerStudioFrame(spec: spec, avatar: avatar).draw(in: context, at: spec.currentTime)
  }
}

/// The writer queue renders only these immutable inputs. The preview's cache stays on the main actor.
struct AudioVisualizerStudioFrame: Sendable {
  let spec: AudioVisualizerFrameSpec
  let avatar: CGImage?

  func draw(in context: CGContext, at currentTime: TimeInterval) {
    context.setFillColor(studioCGColor(spec.accentColor, alpha: 1))
    context.fill(CGRect(origin: .zero, size: spec.videoSize))

    if spec.showProfileOverlay {
      drawStudioProfileImage(context: context)
    }

    drawStudioWaveform(context: context, currentTime: currentTime)

    let timeRemaining = max(0, spec.duration - currentTime)
    let timerText = Duration.seconds(Int(timeRemaining.isFinite ? max(0, timeRemaining) : 0))
      .formatted(.time(pattern: .minuteSecond))
    drawStudioText(
      context: context,
      text: timerText,
      position: .bottomLeft,
      monospacedDigits: true
    )
    drawStudioText(
      context: context,
      text: "@\(spec.username)",
      position: .bottomRight,
      monospacedDigits: false
    )
  }

  private func drawStudioProfileImage(context: CGContext) {
    let diameter = min(192, spec.videoSize.height * 0.27)
    let rect = CGRect(
      x: (spec.videoSize.width - diameter) / 2,
      y: spec.videoSize.height * 0.12,
      width: diameter,
      height: diameter
    )

    context.saveGState()
    context.addEllipse(in: rect)
    context.clip()

    if let profileImage = avatar {
      context.translateBy(x: 0, y: rect.maxY)
      context.scaleBy(x: 1, y: -1)
      let flippedRect = CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.height)
      context.draw(profileImage, in: flippedRect)
    } else {
      drawStudioAvatarPlaceholder(context: context, rect: rect, foregroundColor: spec.foregroundColor)
    }

    context.restoreGState()
    context.setStrokeColor(studioCGColor(spec.foregroundColor, alpha: 1))
    context.setLineWidth(4)
    context.strokeEllipse(in: rect)
  }

  private func drawStudioAvatarPlaceholder(
    context: CGContext,
    rect: CGRect,
    foregroundColor: Color
  ) {
    context.setFillColor(studioCGColor(foregroundColor, alpha: 0.15))
    context.fillEllipse(in: rect)

    let iconSize = rect.width * 0.5
    let iconRect = CGRect(
      x: rect.midX - iconSize / 2,
      y: rect.midY - iconSize / 2 + 10,
      width: iconSize,
      height: iconSize
    )
    context.setFillColor(studioCGColor(foregroundColor, alpha: 0.6))

    let headSize = iconSize * 0.3
    let headRect = CGRect(
      x: iconRect.midX - headSize / 2,
      y: iconRect.minY,
      width: headSize,
      height: headSize
    )
    context.fillEllipse(in: headRect)

    let bodyRect = CGRect(
      x: iconRect.midX - iconSize * 0.2,
      y: iconRect.minY + headSize + 5,
      width: iconSize * 0.4,
      height: iconSize * 0.5
    )
    context.fill(bodyRect.insetBy(dx: 0, dy: -bodyRect.height * 0.2))
  }

  private func drawStudioWaveform(context: CGContext, currentTime: TimeInterval) {
    let waveformY = spec.showProfileOverlay ? spec.videoSize.height * 0.48 : spec.videoSize.height * 0.35
    let waveformHeight = spec.showProfileOverlay ? spec.videoSize.height * 0.24 : spec.videoSize.height * 0.30
    let horizontalInset = spec.videoSize.width * 0.16
    let waveformRect = CGRect(
      x: horizontalInset,
      y: waveformY,
      width: spec.videoSize.width - horizontalInset * 2,
      height: waveformHeight
    )

    let centerY = waveformRect.midY
    let maxHeight = waveformRect.height * 0.85
    let barCount = 48
    let slotWidth = waveformRect.width / CGFloat(barCount)
    let progress = spec.duration > 0 ? min(max(currentTime / spec.duration, 0), 1) : 0

    for index in 0..<barCount {
      let originX = waveformRect.minX + CGFloat(index) * slotWidth
      let barProgress = Double(index) / Double(barCount)
      let amplitude = studioBarAmplitude(
        at: index,
        barProgress: barProgress,
        waveformPoints: spec.waveformPoints,
        currentTime: currentTime
      )
      let height = max(20, amplitude * maxHeight)
      let alpha: CGFloat = barProgress <= progress ? 1.0 : 0.35
      context.setFillColor(studioCGColor(spec.foregroundColor, alpha: alpha))

      let drawnWidth = max(4, slotWidth * 0.48)
      let barRect = CGRect(
        x: originX + (slotWidth - drawnWidth) / 2,
        y: centerY - height / 2,
        width: drawnWidth,
        height: height
      )
      let corner = drawnWidth / 2
      let path = CGPath(roundedRect: barRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
      context.addPath(path)
      context.fillPath()
    }
  }

  private func studioBarAmplitude(
    at index: Int,
    barProgress: Double,
    waveformPoints: [WaveformPoint],
    currentTime: TimeInterval
  ) -> CGFloat {
    if waveformPoints.isEmpty {
      let phase = currentTime * 2 + Double(index) * 0.35
      return CGFloat(sin(phase) * 0.3 + 0.55)
    }
    let pointIndex = min(Int(barProgress * Double(waveformPoints.count - 1)), waveformPoints.count - 1)
    return max(CGFloat(waveformPoints[pointIndex].amplitude), 0.18)
  }

  private func drawStudioText(
    context: CGContext,
    text: String,
    position: TextPosition,
    monospacedDigits: Bool
  ) {
    let font = studioTextFont(size: 32, monospacedDigits: monospacedDigits)
    let textColor = studioPlatformColor(spec.foregroundColor)
    let attributed = NSAttributedString(
      string: text,
      attributes: [.font: font, .foregroundColor: textColor]
    )
    let textSize = attributed.size()
    let margin: CGFloat = 44
    let originX: CGFloat =
      (position == .topLeft || position == .bottomLeft)
      ? margin
      : spec.videoSize.width - textSize.width - margin
    let originY: CGFloat =
      (position == .topLeft || position == .topRight)
      ? margin
      : spec.videoSize.height - textSize.height - margin

    context.saveGState()
    attributed.draw(in: CGRect(x: originX, y: originY, width: textSize.width, height: textSize.height))
    context.restoreGState()
  }

  private func studioTextFont(size: CGFloat, monospacedDigits: Bool) -> CTFont {
    let baseFont =
      CTFontCreateUIFontForLanguage(.system, size, nil)
      ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
    guard monospacedDigits else { return baseFont }
    let baseDescriptor = CTFontCopyFontDescriptor(baseFont)
    let monoDescriptor = CTFontDescriptorCreateCopyWithFeature(
      baseDescriptor,
      kNumberSpacingType as CFNumber,
      kMonospacedNumbersSelector as CFNumber
    )
    return CTFontCreateWithFontDescriptor(monoDescriptor, size, nil)
  }

  #if os(iOS)
    private func studioPlatformColor(_ color: Color) -> UIColor {
      UIColor(color)
    }
  #else
    private func studioPlatformColor(_ color: Color) -> NSColor {
      NSColor(color)
    }
  #endif

  private func studioCGColor(_ color: Color, alpha: CGFloat) -> CGColor {
    studioPlatformColor(color).withAlphaComponent(alpha).cgColor
  }
}

extension CGContext {
  /// Runs `draw` with this context as the one that text is drawn in.
  func drawText(_ draw: () -> Void) {
    #if os(iOS)
      UIGraphicsPushContext(self)
      defer { UIGraphicsPopContext() }
    #else
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: self, flipped: true)
      defer { NSGraphicsContext.restoreGraphicsState() }
    #endif
    draw()
  }
}
