//
//  ATProtoPrettyJSONView.swift
//  Catbird
//
//  UTF-8 byteSlice facet highlight card and Pretty Raw JSON code viewer
//  for `ATProtoRecordInspectorSheet`.
//

import SwiftUI

// MARK: - ByteSlice Facet Highlight Card

/// Visualizes a UTF-8 byteSlice range highlighted directly against the post text.
struct ATProtoByteSliceHighlightCard: View {
  let highlight: ATProtoByteSliceHighlight

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  private var increasedContrast: Bool {
    theme.isHighContrast || contrast == .increased
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.xs) {
        Text(verbatim: "UTF-8 [\(highlight.byteStart)..\(highlight.byteEnd) / \(highlight.totalUTF8Bytes)B]")
          .appFont(AppTextRole.caption2.monospaced())
          .foregroundStyle(theme.text(.tertiary))
        Spacer(minLength: 0)
        if !highlight.isValidRange {
          CatbirdBadge(Text("Out of range"), tone: .warning)
        }
      }

      if !highlight.slice.isEmpty || !highlight.before.isEmpty || !highlight.after.isEmpty {
        highlightedText
          .appFont(AppTextRole.footnote.monospaced())
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.surface(.elevated), in: Radius.sm.shape)
    .overlay {
      Radius.sm.shape.strokeBorder(
        theme.border(increasedContrast ? .prominent : .subtle),
        lineWidth: 1
      )
    }
  }

  private var highlightedText: Text {
    var attributed = AttributedString(highlight.before)
    attributed.foregroundColor = theme.text(.secondary)

    var slicePart = AttributedString(highlight.slice)
    slicePart.foregroundColor = theme.onAccent
    slicePart.backgroundColor = theme.accentChrome

    var afterPart = AttributedString(highlight.after)
    afterPart.foregroundColor = theme.text(.secondary)

    attributed.append(slicePart)
    attributed.append(afterPart)
    return Text(attributed)
  }
}

// MARK: - Pretty Raw JSON View

struct ATProtoPrettyJSONView: View {
  let jsonString: String
  let filterQuery: String
  let onCopyJSON: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private struct JSONLine: Identifiable {
    let number: Int
    let text: String
    let matchesFilter: Bool

    var id: Int { number }
  }

  private var displayedLines: [JSONLine] {
    let allLines = jsonString.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
      JSONLine(number: $0.offset + 1, text: String($0.element), matchesFilter: false)
    }
    let trimmed = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return allLines }
    let lowered = trimmed.lowercased()
    return allLines.compactMap { line in
      guard line.text.lowercased().contains(lowered) else { return nil }
      return JSONLine(number: line.number, text: line.text, matchesFilter: true)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text(
          displayedLines.count == 1 ? "1 line" : "\(displayedLines.count) lines",
          comment: "Line count header in the raw JSON viewer."
        )
        .appFont(AppTextRole.caption.monospaced())
        .foregroundStyle(theme.text(.secondary))

        Spacer(minLength: Space.sm)

        Button {
          onCopyJSON()
        } label: {
          Label("Copy JSON", systemImage: "doc.on.doc")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .accessibilityIdentifier("recordInspector.copyJSONInline")
      }

      if displayedLines.isEmpty {
        CatbirdEmptyState(
          "No matching JSON lines",
          message: "Clear or broaden the filter to view the full record payload."
        )
      } else {
        ScrollView(.horizontal, showsIndicators: true) {
          LazyVStack(alignment: .leading, spacing: Space.hairline) {
            ForEach(displayedLines) { line in
              HStack(alignment: .top, spacing: Space.sm) {
                Text(verbatim: String(format: "%3d", line.number))
                  .appFont(AppTextRole.caption2.monospaced())
                  .foregroundStyle(theme.text(.tertiary))
                  .frame(minWidth: Space.xxl, alignment: .trailing)
                  .accessibilityHidden(true)

                Text(verbatim: line.text)
                  .appFont(AppTextRole.caption.monospaced())
                  .foregroundStyle(line.matchesFilter ? theme.accentText : theme.text(.primary))
                  .textSelection(.enabled)
                  .fixedSize(horizontal: true, vertical: false)
              }
            }
          }
          .padding(Space.md)
        }
        .catbirdCard(.embed)
      }
    }
  }
}
