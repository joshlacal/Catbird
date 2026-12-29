//
//  StaleQuoteVerification.swift
//  Catbird
//
//  Detects when a quoted post's hydrated live CID differs from the strongRef CID
//  pinned inside the quoting post's record (`app.bsky.embed.record` or
//  `app.bsky.embed.recordWithMedia`), and renders the semantic status chip.
//

import Foundation
import Petrel
import SwiftUI

// MARK: - Stale Quote Model & Checker

/// Represents a detected mismatch between the CID pinned by a quoting post's
/// `strongRef` and the live hydrated CID of the quoted record.
struct StaleQuoteState: Equatable, Hashable, Sendable {
  let quotedURI: ATProtocolURI
  let pinnedCID: String
  let liveCID: String
  let hasRevisionHistory: Bool

  /// Compact monospaced diff summary expanded in ATProto Developer Mode.
  var compactCIDDiffSummary: String {
    "\(Self.shortCID(pinnedCID)) → \(Self.shortCID(liveCID))"
  }

  static func shortCID(_ cid: String) -> String {
    guard cid.count > 14 else { return cid }
    return "\(cid.prefix(8))…\(cid.suffix(4))"
  }
}

enum StaleQuoteChecker {
  /// Extracts the pinned `ComAtprotoRepoStrongRef` from a quoting post's record
  /// (`app.bsky.embed.record` or `app.bsky.embed.recordWithMedia`).
  static func pinnedStrongRef(from parentRecord: ATProtocolUnknown) -> ComAtprotoRepoStrongRef? {
    if let feedPost = parentRecord.decoded(AppBskyFeedPost.self),
      let embed = feedPost.embed
    {
      switch embed {
      case .appBskyEmbedRecord(let recordEmbed):
        return recordEmbed.record
      case .appBskyEmbedRecordWithMedia(let recordWithMedia):
        return recordWithMedia.record.record
      default:
        return nil
      }
    }

    guard let data = try? parentRecord.toData(),
      let embed = data["embed"]?.objectValue
    else {
      return nil
    }

    if let directRecord = embed["record"]?.objectValue {
      if let nestedRecord = directRecord["record"]?.objectValue,
        let ref = strongRef(from: nestedRecord)
      {
        return ref
      }
      if let ref = strongRef(from: directRecord) {
        return ref
      }
    }
    return nil
  }

  /// Compares the parent post's pinned quote `strongRef.cid` against the hydrated
  /// `recordView.cid`. Returns `nil` when CIDs match or no pinned CID is available.
  static func check(
    parentRecord: ATProtocolUnknown?,
    recordView: AppBskyEmbedRecord.ViewRecord
  ) -> StaleQuoteState? {
    guard let parentRecord,
      let pinnedRef = pinnedStrongRef(from: parentRecord)
    else {
      return nil
    }
    guard refersToSameRecord(pinnedRef.uri, recordView.uri) else {
      return nil
    }
    return check(
      pinnedCID: pinnedRef.cid.string,
      liveCID: recordView.cid.string,
      quotedURI: recordView.uri,
      editedAt: recordView.editedAt
    )
  }

  /// Compares an explicit pinned CID string against the hydrated live CID string.
  /// Returns `nil` when `pinnedCID` is missing, empty, or identical to `liveCID`.
  static func check(
    pinnedCID: String?,
    liveCID: String,
    quotedURI: ATProtocolURI,
    editedAt: ATProtocolDate? = nil
  ) -> StaleQuoteState? {
    guard let pinnedCID = pinnedCID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !pinnedCID.isEmpty
    else {
      return nil
    }
    let normalizedLive = liveCID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedLive.isEmpty, pinnedCID != normalizedLive else {
      return nil
    }
    return StaleQuoteState(
      quotedURI: quotedURI,
      pinnedCID: pinnedCID,
      liveCID: normalizedLive,
      hasRevisionHistory: editedAt != nil
    )
  }

  private static func strongRef(from dict: [String: ATProtoData]) -> ComAtprotoRepoStrongRef? {
    guard let uriString = dict["uri"]?.stringValue,
      let cidString = dict["cid"]?.stringValue,
      let uri = try? ATProtocolURI(uriString: uriString),
      let cid = try? CIDString(cidString: cidString)
    else {
      return nil
    }
    return ComAtprotoRepoStrongRef(uri: uri, cid: cid)
  }

  private static func refersToSameRecord(_ lhs: ATProtocolURI, _ rhs: ATProtocolURI) -> Bool {
    if lhs.uriString() == rhs.uriString() {
      return true
    }
    // A quote pinned with a handle authority may hydrate with the canonical DID authority.
    return lhs.collection == rhs.collection
      && lhs.recordKey == rhs.recordKey
      && lhs.collection != nil
      && lhs.recordKey != nil
  }
}

// MARK: - SwiftUI Stale-Quote Status Chip

/// Subtle semantic trust/integrity chip rendered on quoted post cards when the live
/// record CID differs from the quoting post's pinned `strongRef.cid`.
struct StaleQuoteStatusChip: View {
  let state: StaleQuoteState
  let isDeveloperMode: Bool
  let onTap: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  private var increasedContrast: Bool {
    theme.isHighContrast || contrast == .increased
  }

  var body: some View {
    Button {
      PlatformHaptics.selection()
      onTap()
    } label: {
      chipSurface
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabelText)
    .accessibilityHint(
      Text(
        "Inspects the edit history or record CID mismatch",
        comment: "VoiceOver hint for the stale-quote status chip."
      )
    )
    .accessibilityIdentifier("quote.staleCidChip")
  }

  private var chipSurface: some View {
    let warningColor = theme.semantic(.warning)
    return VStack(alignment: .leading, spacing: Space.hairline) {
      HStack(spacing: Space.xs) {
        Image(systemName: "clock.arrow.circlepath")
          .foregroundStyle(warningColor)
          .accessibilityHidden(true)
        Text("Edited since quoted")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
      }
      if isDeveloperMode {
        Text(verbatim: state.compactCIDDiffSummary)
          .appFont(AppTextRole.caption2.monospaced())
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .background(
      Radius.md.shape.fill(warningColor.opacity(increasedContrast ? 0.22 : 0.14))
    )
    .overlay {
      Radius.md.shape.strokeBorder(
        warningColor.opacity(increasedContrast ? 0.55 : 0.3),
        lineWidth: increasedContrast ? 1.5 : 1
      )
    }
  }

  private var accessibilityLabelText: String {
    if isDeveloperMode {
      return String(
        localized: "Edited since quoted, CID changed from \(state.pinnedCID) to \(state.liveCID)",
        comment: "VoiceOver label for stale-quote chip in developer mode."
      )
    }
    return String(
      localized: "Edited since quoted",
      comment: "VoiceOver label for stale-quote status chip."
    )
  }
}
