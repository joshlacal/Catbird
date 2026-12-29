//
//  ATProtoRecordTreeView.swift
//  Catbird
//
//  Interactive collapsible Lexicon tree for `ATProtoRecordInspectorSheet`.
//

import Petrel
import SwiftUI

// MARK: - Interactive Lexicon Tree View

struct ATProtoRecordTreeView: View {
  let nodes: [ATProtoRecordTreeNode]
  @Binding var expandedIDs: Set<String>
  let onNavigate: (ATProtoInspectorTarget) -> Void
  let onCopyValue: (String, String) -> Void

  var body: some View {
    if nodes.isEmpty {
      CatbirdEmptyState(
        "No matching fields",
        message: "Try a different key, value, CID, or Lexicon type filter."
      )
    } else {
      VStack(alignment: .leading, spacing: Space.xs) {
        ForEach(nodes) { node in
          ATProtoRecordTreeNodeView(
            node: node,
            depth: 0,
            expandedIDs: $expandedIDs,
            onNavigate: onNavigate,
            onCopyValue: onCopyValue
          )
        }
      }
      .padding(Space.md)
      .catbirdCard(.embed)
    }
  }
}

// MARK: - Recursive Tree Node View

private struct ATProtoRecordTreeNodeView: View {
  let node: ATProtoRecordTreeNode
  let depth: Int
  @Binding var expandedIDs: Set<String>
  let onNavigate: (ATProtoInspectorTarget) -> Void
  let onCopyValue: (String, String) -> Void

  @Environment(\.catbirdTheme) private var theme

  private var isExpanded: Bool {
    expandedIDs.contains(node.id)
  }

  private var clampedIndent: CGFloat {
    CGFloat(min(depth, 5)) * Space.md
  }

  private var activeByteSliceHighlight: ATProtoByteSliceHighlight? {
    for badge in node.badges {
      if case .byteSliceFacet(let highlight, _) = badge {
        return highlight
      }
    }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      nodeRow
      if let facetHighlight = activeByteSliceHighlight {
        ATProtoByteSliceHighlightCard(highlight: facetHighlight)
          .padding(.leading, clampedIndent + Space.md)
          .padding(.bottom, Space.xs)
      }
      if node.isExpandable, isExpanded {
        VStack(alignment: .leading, spacing: Space.xs) {
          ForEach(node.children) { child in
            ATProtoRecordTreeNodeView(
              node: child,
              depth: depth + 1,
              expandedIDs: $expandedIDs,
              onNavigate: onNavigate,
              onCopyValue: onCopyValue
            )
          }
        }
        .padding(.leading, Space.xs)
        .overlay(alignment: .leading) {
          Rectangle()
            .fill(theme.border(.subtle))
            .frame(width: 1)
            .padding(.leading, clampedIndent + Space.xs)
        }
      }
    }
    .catbirdAnimation(Motion.instant, value: isExpanded)
  }

  private var nodeRow: some View {
    HStack(alignment: .center, spacing: Space.xs) {
      if node.isExpandable {
        Button {
          PlatformHaptics.selection()
          toggleExpanded()
        } label: {
          HStack(alignment: .center, spacing: Space.xs) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
              .appFont(AppTextRole.caption2.weight(.semibold))
              .foregroundStyle(theme.text(.tertiary))
              .frame(width: Space.md)
              .accessibilityHidden(true)

            ATProtoTreeNodeLabelView(node: node, onNavigate: onNavigate)
          }
          .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          String(
            localized: "\(node.key), \(node.valueKind.scalarDisplayText)",
            comment: "VoiceOver label for an expandable record tree node."
          )
        )
        .accessibilityHint(
          isExpanded
            ? Text("Collapses section", comment: "VoiceOver hint for an expanded tree node.")
            : Text("Expands section", comment: "VoiceOver hint for a collapsed tree node.")
        )
      } else {
        HStack(alignment: .center, spacing: Space.xs) {
          Spacer().frame(width: Space.md)
          ATProtoTreeNodeLabelView(node: node, onNavigate: onNavigate)
        }
        .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
      }

      Spacer(minLength: Space.xs)

      ATProtoTreeNodeTrailingActions(
        node: node,
        onNavigate: onNavigate,
        onCopyValue: onCopyValue
      )
    }
    .padding(.leading, clampedIndent)
  }

  private func toggleExpanded() {
    if expandedIDs.contains(node.id) {
      expandedIDs.remove(node.id)
    } else {
      expandedIDs.insert(node.id)
    }
  }
}

// MARK: - Node Label & Badges

private struct ATProtoTreeNodeLabelView: View {
  let node: ATProtoRecordTreeNode
  let onNavigate: (ATProtoInspectorTarget) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
        Text(verbatim: node.key)
          .appFont(AppTextRole.footnote.weight(.semibold).monospaced())
          .foregroundStyle(node.isExtensionField ? theme.semantic(.warning) : theme.text(.primary))
          .lineLimit(1)

        if node.valueKind.isContainer {
          Text(verbatim: node.valueKind.scalarDisplayText)
            .appFont(AppTextRole.caption2.monospaced())
            .foregroundStyle(theme.text(.tertiary))
            .lineLimit(1)
        }
      }

      if !node.badges.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.xs) {
            ForEach(Array(node.badges.enumerated()), id: \.offset) { _, badge in
              badgeChip(for: badge)
            }
          }
        }
      }

      if !node.valueKind.isContainer {
        scalarValueView
      }
    }
  }

  @ViewBuilder
  private func badgeChip(for badge: ATProtoNodeBadge) -> some View {
    switch badge {
    case .strongRef:
      CatbirdBadge(Text(verbatim: "strongRef"), systemImage: "link", tone: .accent)
    case .blob(let mimeType, let size, _):
      let sizeSuffix =
        size.map { " · \(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file))" } ?? ""
      CatbirdBadge(
        Text(verbatim: "blob · \(mimeType)\(sizeSuffix)"),
        systemImage: "doc.fill",
        tone: .info
      )
    case .byteSliceFacet(let highlight, let featureTypes):
      let featureSuffix = featureTypes.first.map { shortFeatureName($0) } ?? "facet"
      CatbirdBadge(
        Text(verbatim: "\(featureSuffix) [\(highlight.byteStart)..\(highlight.byteEnd)]"),
        systemImage: "text.cursor",
        tone: highlight.isValidRange ? .success : .warning
      )
    case .cidLink:
      CatbirdBadge(Text(verbatim: "$link"), systemImage: "number", tone: .info)
    case .bytes(let count):
      CatbirdBadge(Text(verbatim: "$bytes (\(count)B)"), systemImage: "cpu", tone: .neutral)
    case .lexiconType(let typeName):
      CatbirdBadge(Text(verbatim: typeName), tone: .neutral)
    case .extensionField:
      CatbirdBadge(Text(verbatim: "extension"), systemImage: "sparkles", tone: .warning)
    }
  }

  @ViewBuilder
  private var scalarValueView: some View {
    if let linkTarget = node.linkTarget {
      Button {
        PlatformHaptics.selection()
        onNavigate(linkTarget.inspectorTarget)
      } label: {
        HStack(spacing: Space.xs) {
          Text(verbatim: node.valueKind.scalarDisplayText)
            .appFont(AppTextRole.caption.monospaced())
            .foregroundStyle(theme.accentText)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
          Image(systemName: "arrow.forward.circle")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.accentChrome)
            .accessibilityHidden(true)
        }
        .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        String(
          localized: "Inspect \(linkTarget.label)",
          comment: "VoiceOver label for tapping an AT-URI or DID inside the record tree."
        )
      )
    } else {
      Text(verbatim: node.valueKind.scalarDisplayText)
        .appFont(AppTextRole.caption.monospaced())
        .foregroundStyle(scalarColor)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var scalarColor: Color {
    switch node.valueKind {
    case .null, .bytes:
      return theme.text(.tertiary)
    case .bool:
      return theme.semantic(.info)
    case .integer, .float:
      return theme.semantic(.success)
    case .link:
      return theme.accentText
    case .string, .array, .object:
      return theme.text(.secondary)
    }
  }

  private func shortFeatureName(_ typeName: String) -> String {
    if let hashIndex = typeName.lastIndex(of: "#") {
      return String(typeName[typeName.index(after: hashIndex)...])
    }
    if let dotIndex = typeName.lastIndex(of: ".") {
      return String(typeName[typeName.index(after: dotIndex)...])
    }
    return typeName
  }
}

// MARK: - Trailing Actions

private struct ATProtoTreeNodeTrailingActions: View {
  let node: ATProtoRecordTreeNode
  let onNavigate: (ATProtoInspectorTarget) -> Void
  let onCopyValue: (String, String) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.xs) {
      if node.valueKind.isContainer, let linkTarget = node.linkTarget {
        Button {
          PlatformHaptics.selection()
          onNavigate(linkTarget.inspectorTarget)
        } label: {
          HStack(spacing: Space.xs) {
            Text("Inspect")
              .appFont(AppTextRole.caption.weight(.semibold))
            Image(systemName: "chevron.forward")
              .appFont(AppTextRole.caption2.weight(.semibold))
              .accessibilityHidden(true)
          }
          .foregroundStyle(theme.accentText)
          .padding(.horizontal, Space.sm)
          .padding(.vertical, Space.xs)
          .background(theme.surface(.elevated), in: Radius.capsule)
          .overlay {
            Radius.capsule.strokeBorder(theme.border(.subtle), lineWidth: 1)
          }
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          String(
            localized: "Traverse \(node.key) target in inspector",
            comment: "VoiceOver label for traversing a strongRef node inside the record inspector."
          )
        )
      }

      if let copyable = node.copyableValue, !copyable.isEmpty {
        Button {
          onCopyValue(copyable, node.key)
        } label: {
          Image(systemName: "doc.on.doc")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          String(
            localized: "Copy \(node.key)",
            comment: "VoiceOver label for copying a field value in the record tree."
          )
        )
      }
    }
  }
}
