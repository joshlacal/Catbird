//
//  ThreadRailHitGeometry.swift
//  Catbird
//
//  Collapsed branch chip summary formatting and non-overlapping 44pt thread rail hit zones
//  that yield strictly to the row's avatar and post body links.
//

import CoreGraphics
import Foundation

// MARK: - Collapsed Branch Summary

/// Pure formatter for collapsed thread branch semantic chips (`"+N replies · @handle…"`).
enum ThreadCollapsedBranchSummary {
  static func text(hiddenCount: Int, firstResponderHandle: String?) -> String {
    let count = max(1, hiddenCount)
    let countText =
      count == 1
      ? String(
        localized: "+1 reply",
        comment: "Compact collapsed branch chip prefix when a single reply is hidden."
      )
      : String(
        localized: "+\(count) replies",
        comment: "Compact collapsed branch chip prefix when multiple replies are hidden; variable is count."
      )
    guard let rawHandle = firstResponderHandle?.trimmingCharacters(in: .whitespacesAndNewlines),
      !rawHandle.isEmpty
    else {
      return countText
    }
    let normalized = rawHandle.hasPrefix("@") ? rawHandle : "@\(rawHandle)"
    let trailing = count > 1 ? "…" : ""
    return "\(countText) · \(normalized)\(trailing)"
  }
}

// MARK: - Tappable Rail Hit Geometry

/// A tappable gutter strip covering a vertical thread connector line without stealing touches
/// from the row's avatar or post body links.
struct ThreadRailHitZone: Equatable, Sendable {
  let ownerID: String
  let railCenterX: CGFloat
  let rect: CGRect
  let canCollapse: Bool
  let canHighlight: Bool
}

private struct ContinuingRailEntry {
  let ownerID: String
  let railX: CGFloat
}

/// Computes non-overlapping 44pt-wide leading-gutter touch strips for thread connector rails.
///
/// Every zone strictly excludes the row's avatar rect and body text column so avatar taps,
/// inline links, media, and action buttons always retain top hit-testing priority.
enum ThreadRailHitGeometry {
  static let hitStripWidth: CGFloat = ControlHeight.minHitTarget

  /// Avatar rect excluded from rail hit zones for post rows.
  static func avatarExclusionRect(for metrics: ThreadRowMetrics) -> CGRect? {
    guard metrics.row.isPost else { return nil }
    return CGRect(
      x: metrics.markerLeading,
      y: metrics.markerTop,
      width: metrics.markerSize,
      height: metrics.markerSize
    )
  }

  /// Leading x of the post body/link column excluded from rail hit zones.
  static func bodyColumnLeadingX(for metrics: ThreadRowMetrics) -> CGFloat {
    if metrics.row.isPost {
      return metrics.markerLeading + metrics.markerSize + ThreadReplyGeometry.postTextSpacing
    }
    return metrics.markerLeading
  }

  static func zones(
    for metrics: ThreadRowMetrics,
    rowHeight: CGFloat,
    rowWidth: CGFloat,
    isRTL: Bool = false
  ) -> [ThreadRailHitZone] {
    guard rowHeight > 0, rowWidth > 0 else { return [] }
    let continuingEntries = Self.continuingEntries(for: metrics.row)
    var result = Self.continuingZones(entries: continuingEntries, metrics: metrics, rowHeight: rowHeight)
    let rightmostEdgeX = continuingEntries.last.map { ($0.railX + metrics.outgoingLineX) / 2 } ?? 0

    if let incoming = Self.incomingZone(
      for: metrics,
      rowHeight: rowHeight,
      rightmostContinuingEdgeX: rightmostEdgeX
    ) {
      result.append(incoming)
    }

    if let outgoing = Self.outgoingZone(
      for: metrics,
      rowHeight: rowHeight,
      rightmostContinuingEdgeX: rightmostEdgeX
    ) {
      result.append(outgoing)
    }

    return isRTL ? Self.mirrored(result, rowWidth: rowWidth) : result
  }

  /// Resolves the best matching rail hit zone for `point`, preferring collapsible zones and closest rail center.
  static func hitZone(at point: CGPoint, in zones: [ThreadRailHitZone]) -> ThreadRailHitZone? {
    let matches = zones.filter { $0.rect.contains(point) }
    guard !matches.isEmpty else { return nil }
    return matches.min { lhs, rhs in
      if lhs.canCollapse != rhs.canCollapse {
        return lhs.canCollapse && !rhs.canCollapse
      }
      return abs(point.x - lhs.railCenterX) < abs(point.x - rhs.railCenterX)
    }
  }

  private static func continuingEntries(for row: ThreadRow) -> [ContinuingRailEntry] {
    row.continuingRails.enumerated().compactMap { level, continues in
      guard continues,
        row.railOwnerIDs.indices.contains(level),
        !row.railOwnerIDs[level].isEmpty
      else { return nil }
      return ContinuingRailEntry(
        ownerID: row.railOwnerIDs[level],
        railX: ThreadReplyGeometry.railX(level: level)
      )
    }
  }

  private static func continuingZones(
    entries: [ContinuingRailEntry],
    metrics: ThreadRowMetrics,
    rowHeight: CGFloat
  ) -> [ThreadRailHitZone] {
    let halfStrip = Self.hitStripWidth / 2
    let gutterLimitX = metrics.markerLeading
    var zones: [ThreadRailHitZone] = []

    for (idx, entry) in entries.enumerated() {
      let prevMidX: CGFloat = idx > 0 ? (entries[idx - 1].railX + entry.railX) / 2 : 0
      let nextMidX: CGFloat =
        idx + 1 < entries.count
        ? (entry.railX + entries[idx + 1].railX) / 2
        : gutterLimitX
      let minX = max(0, max(prevMidX, entry.railX - halfStrip))
      let maxX = min(gutterLimitX, min(nextMidX, entry.railX + halfStrip))
      guard maxX > minX else { continue }
      zones.append(
        ThreadRailHitZone(
          ownerID: entry.ownerID,
          railCenterX: entry.railX,
          rect: CGRect(x: minX, y: 0, width: maxX - minX, height: rowHeight),
          canCollapse: true,
          canHighlight: true
        ))
    }
    return zones
  }

  private static func incomingZone(
    for metrics: ThreadRowMetrics,
    rowHeight: CGFloat,
    rightmostContinuingEdgeX: CGFloat
  ) -> ThreadRailHitZone? {
    let row = metrics.row
    guard row.lineIn, let parentID = row.parentID else { return nil }
    let halfStrip = Self.hitStripWidth / 2
    let railX = metrics.incomingLineX
    let canCollapseParent = row.depth > 1

    if metrics.incomingLineBends {
      let minX = max(0, railX - halfStrip)
      let maxX = min(metrics.markerLeading, railX + halfStrip)
      let topHeight = min(rowHeight, metrics.markerCenterY + ThreadReplyGeometry.lineGap)
      guard maxX > minX, topHeight > 0 else { return nil }
      return ThreadRailHitZone(
        ownerID: parentID,
        railCenterX: railX,
        rect: CGRect(x: minX, y: 0, width: maxX - minX, height: topHeight),
        canCollapse: canCollapseParent,
        canHighlight: true
      )
    }

    let maxHeight = max(0, metrics.markerTop - ThreadReplyGeometry.lineGap)
    let bodyLimitX = Self.bodyColumnLeadingX(for: metrics)
    let minX = max(rightmostContinuingEdgeX, max(0, railX - halfStrip))
    let maxX = min(bodyLimitX - Space.xs, railX + halfStrip)
    guard maxX > minX, maxHeight > 0 else { return nil }
    return ThreadRailHitZone(
      ownerID: parentID,
      railCenterX: railX,
      rect: CGRect(x: minX, y: 0, width: maxX - minX, height: maxHeight),
      canCollapse: canCollapseParent,
      canHighlight: true
    )
  }

  private static func outgoingZone(
    for metrics: ThreadRowMetrics,
    rowHeight: CGFloat,
    rightmostContinuingEdgeX: CGFloat
  ) -> ThreadRailHitZone? {
    let row = metrics.row
    guard row.lineOut else { return nil }
    let startY = metrics.outgoingLineStartY(rowHeight: rowHeight)
    guard startY < rowHeight else { return nil }

    let halfStrip = Self.hitStripWidth / 2
    let railX = metrics.outgoingLineX
    let bodyLimitX = Self.bodyColumnLeadingX(for: metrics)
    let minX = max(rightmostContinuingEdgeX, max(0, railX - halfStrip))
    let maxX = min(bodyLimitX - Space.xs, railX + halfStrip)
    guard maxX > minX else { return nil }

    return ThreadRailHitZone(
      ownerID: row.id,
      railCenterX: railX,
      rect: CGRect(x: minX, y: startY, width: maxX - minX, height: rowHeight - startY),
      canCollapse: row.kind == .reply,
      canHighlight: true
    )
  }

  private static func mirrored(_ zones: [ThreadRailHitZone], rowWidth: CGFloat) -> [ThreadRailHitZone] {
    zones.map { zone in
      let mirroredRect = CGRect(
        x: max(0, rowWidth - zone.rect.maxX),
        y: zone.rect.minY,
        width: zone.rect.width,
        height: zone.rect.height
      )
      return ThreadRailHitZone(
        ownerID: zone.ownerID,
        railCenterX: rowWidth - zone.railCenterX,
        rect: mirroredRect,
        canCollapse: zone.canCollapse,
        canHighlight: zone.canHighlight
      )
    }
  }
}
