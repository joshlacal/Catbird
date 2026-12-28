//
//  RepositoryBrowserComponents.swift
//  Catbird
//
//  Shared UI components for the Repository Browser views.
//

import Foundation
import SwiftUI

// MARK: - Status & Confidence Badges

struct RepositoryStatusBadge: View {
  let status: RepositoryParsingStatus

  var body: some View {
    CatbirdBadge(
      Text(status.displayName),
      systemImage: status.systemImage,
      tone: status.badgeTone
    )
  }
}

struct RepositoryConfidenceBadge: View {
  let confidence: Double

  private var tone: CatbirdBadgeTone {
    if confidence >= 0.9 {
      return .success
    } else if confidence >= 0.7 {
      return .warning
    } else {
      return .danger
    }
  }

  var body: some View {
    CatbirdBadge(
      Text(confidence, format: .percent.precision(.fractionLength(0))),
      tone: tone
    )
  }
}

// MARK: - Statistics & Metadata

struct RepositoryStatisticBadge: View {
  let label: LocalizedStringResource
  let value: String
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .center, spacing: Space.hairline) {
      Text(verbatim: value)
        .appFont(AppTextRole.caption.weight(.semibold))
      Text(label)
        .appFont(AppTextRole.caption2)
        .foregroundStyle(theme.text(.secondary))
    }
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .background(theme.surface(.card))
    .catbirdClip(.sm)
  }
}

struct RepositoryMetadataItem: View {
  let label: LocalizedStringResource
  let value: String
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(label)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
      Text(verbatim: value)
        .appFont(AppTextRole.body.weight(.medium))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .background(theme.surface(.card))
    .catbirdClip(.sm)
  }
}

struct RepositoryAnalyticsCard: View {
  let title: LocalizedStringResource
  let value: String
  let icon: String
  let tone: CatbirdTone
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let toneColor = tone.color(in: theme)
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack {
        Image(systemName: icon)
          .foregroundStyle(toneColor)
        Text(title)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
        Spacer()
      }

      Text(verbatim: value)
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(toneColor)
    }
    .padding(Space.lg)
    .catbirdCard(.notice(tone), radius: .sm)
  }
}

// MARK: - Archival Folio Primitives

enum ArchivalIdentifierFormatter {
  static func displayHandle(_ handle: String) -> String {
    handle.hasPrefix("@") ? handle : "@\(handle)"
  }

  static func truncatedDID(_ did: String) -> String {
    guard did.count > 22 else { return did }
    return "\(did.prefix(12))…\(did.suffix(4))"
  }

  static func truncatedHash(_ value: String) -> String {
    guard value.count > 20 else { return value }
    return "\(value.prefix(12))…\(value.suffix(4))"
  }

  static func truncatedRecordURI(recordKey: String) -> String {
    guard recordKey.count > 6 else { return "at://…\(recordKey)" }
    return "at://…\(recordKey.suffix(4))"
  }
}

struct ArchivalSectionLabel<Trailing: View>: View {
  let title: LocalizedStringResource
  @ViewBuilder var trailing: () -> Trailing
  @Environment(\.catbirdTheme) private var theme

  init(
    _ title: LocalizedStringResource,
    @ViewBuilder trailing: @escaping () -> Trailing
  ) {
    self.title = title
    self.trailing = trailing
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.caption2.weight(.semibold))
          .textCase(.uppercase)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityAddTraits(.isHeader)

        Spacer(minLength: Space.sm)

        trailing()
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      CatbirdHairline()
    }
  }
}

extension ArchivalSectionLabel where Trailing == EmptyView {
  init(_ title: LocalizedStringResource) {
    self.init(title) { EmptyView() }
  }
}

struct ArchivalKeyValueRow: View {
  let label: LocalizedStringResource
  let value: String
  var isMonospaced: Bool = false
  var tone: CatbirdTone?
  var showsHairline: Bool = true
  @Environment(\.catbirdTheme) private var theme

  private var valueColor: Color {
    if let tone {
      return tone.color(in: theme)
    }
    return theme.text(.primary)
  }

  private var valueFontRole: AppTextRole {
    isMonospaced
      ? AppTextRole.caption.monospaced()
      : AppTextRole.footnote.monospacedDigits()
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: Space.lg) {
        Text(label)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .layoutPriority(1)

        Spacer(minLength: Space.sm)

        Text(verbatim: value)
          .appFont(valueFontRole)
          .foregroundStyle(valueColor)
          .lineLimit(1)
          .truncationMode(.middle)
          .multilineTextAlignment(.trailing)
      }
      .padding(.vertical, Space.md)

      if showsHairline {
        CatbirdHairline()
      }
    }
  }
}

struct ArchivalEmptyState: View {
  let systemImage: String
  let title: LocalizedStringResource
  let message: LocalizedStringResource
  var actionTitle: LocalizedStringResource?
  var action: (() -> Void)?
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.lg) {
      Image(systemName: systemImage)
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)

      VStack(spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.title3.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .accessibilityAddTraits(.isHeader)

        Text(message)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
      }

      if let actionTitle, let action {
        Button(action: action) {
          Text(actionTitle)
        }
        .buttonStyle(.catbird(.tonal))
      }
    }
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .catbirdMeasure(.prose)
  }
}

struct ArchivalInlineTitleDisplayModeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

// MARK: - Debug Raw Data

struct RepositoryRawDataSection {
  let title: LocalizedStringResource
  let content: String
}

#if DEBUG
  struct RepositoryRawDataView: View {
    let rawCBORData: Data
    let extraSections: [RepositoryRawDataSection]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.catbirdTheme) private var theme

    init(rawCBORData: Data, extraSections: [RepositoryRawDataSection] = []) {
      self.rawCBORData = rawCBORData
      self.extraSections = extraSections
    }

    var body: some View {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: Space.lg) {
            HStack(spacing: Space.sm) {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(CatbirdTone.warning.color(in: theme))

              Text("Raw CBOR data for debugging purposes only")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.lg)
            .catbirdCard(.notice(.warning), radius: .sm)

            VStack(alignment: .leading, spacing: Space.sm) {
              Text(
                "CBOR Data (\(rawCBORData.count) bytes)",
                comment: "Section header showing raw CBOR payload size in bytes."
              )
              .appFont(AppTextRole.headline)

              Text(verbatim: rawCBORData.map { String(format: "%02x", $0) }.joined(separator: " "))
                .appFont(AppTextRole.caption.monospaced())
                .padding(Space.lg)
                .background(theme.surface(.card))
                .catbirdClip(.sm)
            }

            ForEach(Array(extraSections.enumerated()), id: \.offset) { _, section in
              VStack(alignment: .leading, spacing: Space.sm) {
                Text(section.title)
                  .appFont(AppTextRole.headline)

                Text(verbatim: section.content)
                  .appFont(AppTextRole.caption.monospaced())
                  .padding(Space.lg)
                  .background(theme.surface(.card))
                  .catbirdClip(.sm)
              }
            }
          }
          .padding(Space.lg)
        }
        .navigationTitle("Raw Data")
        .modifier(InlineToolbarTitleDisplayModeModifier())
        .toolbar {
          ToolbarItem(placement: .automatic) {
            Button("Done") {
              dismiss()
            }
          }
        }
      }
    }
  }
#endif

/// Adds the "Raw Data" toolbar button and its sheet in debug builds only.
/// Release builds get the content unchanged.
struct RepositoryRawDataSheet: ViewModifier {
  let rawCBORData: Data
  let extraSections: [RepositoryRawDataSection]
  #if DEBUG
    @State private var showingRawData = false
  #endif

  init(rawCBORData: Data, extraSections: [RepositoryRawDataSection] = []) {
    self.rawCBORData = rawCBORData
    self.extraSections = extraSections
  }

  func body(content: Content) -> some View {
    #if DEBUG
      content
        .toolbar {
          ToolbarItem(placement: .automatic) {
            Button("Raw Data") {
              showingRawData = true
            }
          }
        }
        .sheet(isPresented: $showingRawData) {
          RepositoryRawDataView(rawCBORData: rawCBORData, extraSections: extraSections)
        }
    #else
      content
    #endif
  }
}

private struct InlineToolbarTitleDisplayModeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
