//
//  ATProtoInspectorEnvelopeViews.swift
//  Catbird
//
//  Record envelope summary card, CID mismatch banner, and copyable field rows
//  for `ATProtoRecordInspectorSheet`.
//

import Petrel
import SwiftUI

// MARK: - CID Mismatch Notice

struct ATProtoCIDMismatchBanner: View {
  let pinnedCID: String
  let liveCID: String
  let uri: ATProtocolURI
  let isFeedPost: Bool
  let copiedFieldID: String?
  let onCopy: (String, String, String) -> Void
  let onOpenRevisionHistory: (ATProtocolURI) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.xs) {
        Image(systemName: "clock.arrow.circlepath")
          .foregroundStyle(theme.semantic(.warning))
          .accessibilityHidden(true)
        Text("Quoted Record Changed (CID Mismatch)")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
      }

      Text("The quoting post pinned an older CID than the live record currently served by the author’s PDS.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      ATProtoEnvelopeFieldRow(
        id: "cid.pinned",
        title: String(localized: "Pinned CID (Quote)", comment: "Envelope row title for quote strongRef pinned CID."),
        value: pinnedCID,
        copiedFieldID: copiedFieldID,
        onCopy: onCopy
      )
      CatbirdHairline()
      ATProtoEnvelopeFieldRow(
        id: "cid.live",
        title: String(localized: "Live CID (Current)", comment: "Envelope row title for live hydrated record CID."),
        value: liveCID,
        copiedFieldID: copiedFieldID,
        onCopy: onCopy
      )

      if isFeedPost {
        Button {
          PlatformHaptics.selection()
          onOpenRevisionHistory(uri)
        } label: {
          Label("View Edit History", systemImage: "clock.arrow.circlepath")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.outline, size: .sm))
      }
    }
    .padding(Space.md)
    .catbirdCard(.notice(.warning))
  }
}

// MARK: - Record Envelope Card

struct ATProtoRecordEnvelopeCard: View {
  let inspected: ATProtoInspectedRecord
  let copiedFieldID: String?
  let onCopy: (String, String, String) -> Void
  let onInspectDID: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Record Envelope",
        subtitle: "Resolved directly through Petrel"
      )

      VStack(alignment: .leading, spacing: Space.xs) {
        ATProtoEnvelopeFieldRow(
          id: "env.uri",
          title: String(localized: "AT-URI", comment: "Envelope row title for AT-URI."),
          value: inspected.resolvedURI.uriString(),
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
        CatbirdHairline()

        ATProtoEnvelopeFieldRow(
          id: "env.collection",
          title: String(localized: "Collection NSID", comment: "Envelope row title for Lexicon collection NSID."),
          value: inspected.collection,
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
        CatbirdHairline()

        ATProtoEnvelopeFieldRow(
          id: "env.rkey",
          title: String(localized: "Record Key (RKey)", comment: "Envelope row title for record key."),
          value: inspected.rkey,
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
        CatbirdHairline()

        ATProtoAuthorEnvelopeRow(
          handle: inspected.authorHandle,
          did: inspected.authorDID,
          verified: inspected.handleVerified,
          copiedFieldID: copiedFieldID,
          onInspectDID: onInspectDID,
          onCopy: onCopy
        )
        CatbirdHairline()

        ATProtoEnvelopeFieldRow(
          id: "env.cid",
          title: String(localized: "Live Record CID", comment: "Envelope row title for record CID."),
          value: inspected.liveCID ?? String(localized: "Unavailable", comment: "Fallback when CID is missing."),
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
        CatbirdHairline()

        ATProtoEnvelopeFieldRow(
          id: "env.pds",
          title: String(localized: "Hosting PDS", comment: "Envelope row title for hosting PDS endpoint."),
          value: inspected.pdsEndpoint?.absoluteString
            ?? String(localized: "Unresolved", comment: "Fallback when PDS URL is unavailable."),
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
      }
      .padding(Space.md)
      .catbirdCard(.embed)
    }
  }
}

// MARK: - Envelope Rows

struct ATProtoAuthorEnvelopeRow: View {
  let handle: String?
  let did: String
  let verified: Bool?
  let copiedFieldID: String?
  let onInspectDID: (String) -> Void
  let onCopy: (String, String, String) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Button {
        PlatformHaptics.selection()
        onInspectDID(did)
      } label: {
        VStack(alignment: .leading, spacing: Space.hairline) {
          HStack(spacing: Space.xs) {
            Text("Author")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))
            if let verified {
              CatbirdBadge(
                verified ? "Handle Verified" : "Unverified",
                tone: verified ? .success : .warning
              )
            }
          }
          if let handle, !handle.isEmpty {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.footnote.weight(.semibold))
              .foregroundStyle(theme.accentText)
              .lineLimit(1)
          }
          HStack(spacing: Space.xs) {
            Text(verbatim: did)
              .appFont(AppTextRole.caption.monospaced())
              .foregroundStyle(theme.accentText)
              .lineLimit(2)
              .multilineTextAlignment(.leading)
            Image(systemName: "chevron.forward")
              .appFont(AppTextRole.caption2.weight(.semibold))
              .foregroundStyle(theme.accentChrome)
              .accessibilityHidden(true)
          }
        }
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        String(
          localized: "Inspect DID document for \(did)",
          comment: "VoiceOver label for tapping author DID in record envelope."
        )
      )

      ATProtoCopyIconButton(
        id: "env.did",
        value: did,
        label: String(localized: "Author DID", comment: "Copied label for author DID."),
        copiedFieldID: copiedFieldID,
        onCopy: onCopy
      )
    }
  }
}

struct ATProtoEnvelopeFieldRow: View {
  let id: String
  let title: String
  let value: String
  let copiedFieldID: String?
  let onCopy: (String, String, String) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: title)
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
        Text(verbatim: value)
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.primary))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      ATProtoCopyIconButton(
        id: id,
        value: value,
        label: title,
        copiedFieldID: copiedFieldID,
        onCopy: onCopy
      )
    }
  }
}

struct ATProtoCopyIconButton: View {
  let id: String
  let value: String
  let label: String
  let copiedFieldID: String?
  let onCopy: (String, String, String) -> Void

  @Environment(\.catbirdTheme) private var theme

  private var isCopied: Bool { copiedFieldID == id }

  var body: some View {
    Button {
      onCopy(value, id, label)
    } label: {
      Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(isCopied ? theme.semantic(.success) : theme.text(.secondary))
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      String(
        localized: "Copy \(label)",
        comment: "VoiceOver label for a record envelope copy button."
      )
    )
    .catbirdAnimation(Motion.instant, value: isCopied)
  }
}
