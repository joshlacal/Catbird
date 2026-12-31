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

// MARK: - Archival Folio Primitives

/// Quiet uppercase section header with optional trailing action and bottom hairline rule.
struct RepositoryFolioSectionHeader: View {
  let title: LocalizedStringResource
  var trailingActionTitle: LocalizedStringResource?
  var trailingAction: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.caption.weight(.medium))
          .textCase(.uppercase)
          .tracking(0.6)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityAddTraits(.isHeader)

        Spacer(minLength: Space.sm)

        if let trailingActionTitle, let trailingAction {
          Button(action: trailingAction) {
            Text(trailingActionTitle)
              .appFont(AppTextRole.footnote.weight(.medium))
              .foregroundStyle(theme.accentText)
              .frame(minHeight: ControlHeight.minHitTarget, alignment: .trailing)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.bottom, trailingActionTitle == nil ? Space.sm : 0)

      CatbirdHairline(extent: .fullWidth)
    }
  }
}

/// Hairline-divided key-value archival row with tabular numerals or monospaced identifiers.
struct RepositoryFolioRow: View {
  let label: LocalizedStringResource
  let value: String
  var isMonospaced: Bool = false
  var valueTone: CatbirdTone?
  var showsHairline: Bool = true

  @Environment(\.catbirdTheme) private var theme

  private var valueColor: Color {
    if let valueTone {
      return valueTone.color(in: theme)
    }
    return theme.text(.primary)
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
          .appFont(
            isMonospaced
              ? AppTextRole.caption.monospaced()
              : AppTextRole.footnote.monospacedDigits()
          )
          .foregroundStyle(valueColor)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .padding(.vertical, Space.md)

      if showsHairline {
        CatbirdHairline(extent: .fullWidth)
      }
    }
  }
}

/// Formatting helpers for ATProto identifiers (DIDs, CIDs, commit hashes, record keys).
enum RepositoryIdentifierFormat {
  static func truncatedDID(_ did: String) -> String {
    guard did.count > 20 else { return did }
    return "\(did.prefix(12))…\(did.suffix(4))"
  }

  static func truncatedHash(_ hash: String, prefixLength: Int = 12, suffixLength: Int = 4) -> String {
    guard hash.count > prefixLength + suffixLength + 1 else { return hash }
    return "\(hash.prefix(prefixLength))…\(hash.suffix(suffixLength))"
  }

  static func truncatedRecordURI(recordKey: String) -> String {
    let suffix = recordKey.count > 6 ? String(recordKey.suffix(6)) : recordKey
    return "at://…\(suffix)"
  }

  static func displayHandle(_ handle: String) -> String {
    handle.hasPrefix("@") ? handle : "@\(handle)"
  }
}

// MARK: - Statistics & Metadata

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
        .appFont(AppTextRole.body.weight(.medium).monospacedDigits())
        .foregroundStyle(theme.text(.primary))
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
        .appFont(AppTextRole.title2.weight(.bold).monospacedDigits())
        .foregroundStyle(toneColor)
    }
    .padding(Space.lg)
    .catbirdCard(.notice(tone), radius: .sm)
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
            CatbirdNotice(
              tone: .warning,
              message: Text("Raw CBOR data for debugging purposes only")
            )

          VStack(alignment: .leading, spacing: Space.sm) {
            Text(
              "CBOR Data (\(rawCBORData.count) bytes)",
              comment: "Section header showing raw CBOR payload size in bytes."
            )
              .appFont(AppTextRole.headline.monospacedDigits())

            Text(verbatim: rawCBORData.map { String(format: "%02x", $0) }.joined(separator: " "))
              .appFont(AppTextRole.caption.monospaced())
                .foregroundStyle(theme.text(.primary))
              .padding(Space.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
              .background(theme.surface(.card))
              .catbirdClip(.sm)
          }

          ForEach(Array(extraSections.enumerated()), id: \.offset) { _, section in
            VStack(alignment: .leading, spacing: Space.sm) {
              Text(section.title)
                .appFont(AppTextRole.headline)

              Text(verbatim: section.content)
                .appFont(AppTextRole.caption.monospaced())
                  .foregroundStyle(theme.text(.primary))
                .padding(Space.lg)
                  .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface(.card))
                .catbirdClip(.sm)
            }
          }
        }
        .padding(Space.lg)
          .catbirdMeasure(.prose)
      }
        .background(theme.surface(.canvas))
      .navigationTitle("Raw Data")
        .modifier(RepositoryInlineTitleDisplayModeModifier())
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

// MARK: - Cross-Platform Navigation Modifiers

struct RepositoryInlineTitleDisplayModeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

struct RepositoryLargeTitleDisplayModeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.large)
    #else
      content
    #endif
  }
}
