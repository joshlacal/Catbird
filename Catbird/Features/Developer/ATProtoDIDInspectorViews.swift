//
//  ATProtoDIDInspectorViews.swift
//  Catbird
//
//  DID identity summary card, extension field notice, and inline filter/tree
//  controls for `ATProtoRecordInspectorSheet`.
//

import SwiftUI

// MARK: - DID Identity Card

struct ATProtoDIDIdentityCard: View {
  let inspected: ATProtoInspectedDIDDocument
  let copiedFieldID: String?
  let onCopy: (String, String, String) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "DID Identity",
        subtitle: "Resolved via Petrel IdentityResolver"
      )

      VStack(alignment: .leading, spacing: Space.xs) {
        ATProtoEnvelopeFieldRow(
          id: "did.id",
          title: String(localized: "DID", comment: "Envelope row title for DID."),
          value: inspected.did,
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
        CatbirdHairline()
        ATProtoEnvelopeFieldRow(
          id: "did.handle",
          title: String(localized: "Handle", comment: "Envelope row title for account handle."),
          value: inspected.handle.map { "@\($0)" }
            ?? String(localized: "None claimed", comment: "Fallback when a DID document claims no handle."),
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
        CatbirdHairline()
        ATProtoEnvelopeFieldRow(
          id: "did.pds",
          title: String(localized: "Hosting PDS", comment: "Envelope row title for PDS endpoint."),
          value: inspected.pdsEndpoint?.absoluteString
            ?? String(localized: "Unresolved", comment: "Fallback when PDS endpoint is unavailable."),
          copiedFieldID: copiedFieldID,
          onCopy: onCopy
        )
        if !inspected.collections.isEmpty {
          CatbirdHairline()
          collectionsRow
        }
      }
      .padding(Space.md)
      .catbirdCard(.embed)
    }
  }

  private var collectionsRow: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text("Collections (\(inspected.collections.count))")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.xs) {
          ForEach(inspected.collections, id: \.self) { collection in
            CatbirdBadge(Text(verbatim: collection), tone: .neutral)
          }
        }
      }
    }
    .padding(.vertical, Space.xs)
  }
}

// MARK: - Extension Summary & Payload Controls

struct ATProtoExtensionSummaryNotice: View {
  let viaClient: String?
  let extensionKeys: [String]

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.xs) {
        Image(systemName: "sparkles")
          .foregroundStyle(theme.semantic(.info))
          .accessibilityHidden(true)
        Text("Unrecognized & Extension Fields")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
      }
      if let viaClient {
        Text(verbatim: "via: \(viaClient)")
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))
      }
      if !extensionKeys.isEmpty {
        Text(verbatim: extensionKeys.joined(separator: ", "))
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(.info))
  }
}

struct ATProtoInspectorControlsSection: View {
  @Binding var filterQuery: String
  let showsTreeControls: Bool
  let copiedFieldID: String?
  let onExpandAll: () -> Void
  let onCollapseAll: () -> Void
  let onCopyJSON: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdTextField(
        text: $filterQuery,
        prompt: String(
          localized: "Filter keys, values, CIDs, or facets…",
          comment: "Placeholder for the inline filter field in ATProto Record Inspector."
        ),
        leadingSystemImage: "line.3.horizontal.decrease",
        autocorrectionDisabled: true
      )

      if showsTreeControls {
        HStack(spacing: Space.sm) {
          Button("Expand All", action: onExpandAll)
            .buttonStyle(.catbird(.quiet, size: .sm))

          Button("Collapse All", action: onCollapseAll)
            .buttonStyle(.catbird(.quiet, size: .sm))

          Spacer(minLength: Space.xs)

          Button(action: onCopyJSON) {
            Label(
              copiedFieldID == "controls.json" ? "Copied" : "Copy JSON",
              systemImage: copiedFieldID == "controls.json" ? "checkmark" : "doc.on.doc"
            )
          }
          .buttonStyle(.catbird(.tonal, size: .sm))
        }
      }
    }
  }
}

// MARK: - Tree Expansion & Platform Modifiers

enum ATProtoInspectorTreeExpansion {
  static func defaultExpandedIDs(in nodes: [ATProtoRecordTreeNode]) -> Set<String> {
    var ids: Set<String> = []
    for node in nodes where node.isExpandable {
      ids.insert(node.id)
      for child in node.children where child.isExpandable {
        ids.insert(child.id)
      }
    }
    return ids
  }

  static func allExpandableIDs(in nodes: [ATProtoRecordTreeNode]) -> Set<String> {
    var ids: Set<String> = []
    for node in nodes {
      if node.isExpandable { ids.insert(node.id) }
      ids.formUnion(allExpandableIDs(in: node.children))
    }
    return ids
  }
}

struct InspectorInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

struct InspectorSheetFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 560, idealWidth: 680, minHeight: 520, idealHeight: 680)
    #else
      content
    #endif
  }
}
