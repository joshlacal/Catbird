//
//  OCRTextSelectionView.swift
//  Catbird
//

import OSLog
import SwiftUI

// MARK: - OCR Text Selection

/// Lets someone pick the lines of text Vision found in an image and insert them
/// into alt text. Lines are highlighted where they sit on the image and listed in
/// reading order below it; either can toggle a line.
struct OCRTextSelectionView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let image: Image
  let imageData: Data
  var isPushedInNavigationStack: Bool = false
  let onTextSelected: (String) -> Void

  @State private var regions: [DetectedTextRegion] = []
  @State private var selectedIDs: Set<UUID> = []
  @State private var phase: Phase = .detecting

  private enum Phase: Equatable {
    case detecting
    case loaded
    case failed(String)
  }

  private let detector = OCRTextDetector()

  private var selectedText: String {
    regions.filter { selectedIDs.contains($0.id) }.map(\.text).joined(separator: " ")
  }

  private var allSelected: Bool {
    !regions.isEmpty && selectedIDs.count == regions.count
  }

  var body: some View {
    if isPushedInNavigationStack {
      screenContent
    } else {
      NavigationStack {
        screenContent
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button {
                dismiss()
              } label: {
                Label {
                  Text("Cancel", comment: "Closes the text selection sheet without inserting text")
                } icon: {
                  Image(systemName: "xmark")
                }
              }
            }
          }
      }
    }
  }

  private var screenContent: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.surface(.canvas))
      .navigationTitle(Text("Select Text", comment: "Title of the sheet for picking text found in an image"))
      .modifier(InlineTitleModifier())
      .task {
        await detectText()
      }
  }

  // MARK: - States

  @ViewBuilder
  private var content: some View {
    switch phase {
    case .detecting:
      VStack(spacing: Space.lg) {
        BirdSpinner(size: AvatarSize.xl, mood: .curious)
        Text("Finding text…", comment: "Shown while text in an image is being recognized")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
    case .failed(let message):
      CatbirdNotice(
        tone: .danger,
        title: Text("Couldn’t Read This Image", comment: "Title when text recognition fails"),
        message: Text(message),
        actionTitle: Text("Try Again", comment: "Retries text recognition"),
        action: { Task { await detectText() } }
      )
      .padding(Space.screenMargin)
    case .loaded where regions.isEmpty:
      VStack(spacing: Space.lg) {
        imageCard
        VStack(spacing: Space.xs) {
          Text("No Text Found", comment: "Title when an image has no recognizable text")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
          Text("Catbird couldn’t find any text in this image.", comment: "Explains that no text was recognized")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .multilineTextAlignment(.center)
        }
      }
      .padding(Space.screenMargin)
    case .loaded:
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          imageCard
          linesSection
        }
        .padding(Space.screenMargin)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        insertBar
      }
    }
  }

  // MARK: - Image

  private var imageCard: some View {
    image
      .resizable().scaledToFit()
      .overlay {
        GeometryReader { proxy in
          ForEach(regions) { region in
            RegionHighlight(
              isSelected: selectedIDs.contains(region.id),
              frame: region.frame(in: proxy.size)
            ) {
              toggle(region)
            }
          }
        }
      }
      .frame(maxWidth: .infinity)
      .catbirdCard(.embed, radius: .lg)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Image with \(regions.count) lines of text", comment: "Accessibility label for the image in the text selection sheet; the variable is a line count"))
  }

  // MARK: - Lines

  private var linesSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        title: Text("Found Text", comment: "Header for the list of text lines recognized in an image"),
        subtitle: Text("Tap lines on the image or in this list.", comment: "Instructions for selecting recognized text")
      ) {
        Button {
          Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
            selectedIDs = allSelected ? [] : Set(regions.map(\.id))
          }
        } label: {
          if allSelected {
            Text("Clear", comment: "Deselects all recognized text lines")
          } else {
            Text("Select All", comment: "Selects all recognized text lines")
          }
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
      }

      ForEach(regions) { region in
        LineRow(text: region.text, isSelected: selectedIDs.contains(region.id)) {
          toggle(region)
        }
      }
    }
  }

  // MARK: - Insert Bar

  private var insertBar: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if selectedIDs.isEmpty {
        Text("Nothing selected yet", comment: "Shown in the insert bar before any text line is chosen")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
      } else {
        Text(selectedText)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      Button {
        onTextSelected(selectedText)
        dismiss()
      } label: {
        Text("Insert Text", comment: "Inserts the chosen text lines into the description")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, size: .lg))
      .disabled(selectedIDs.isEmpty)
    }
    .padding(Space.lg)
    .catbirdGlass(in: Radius.xl.shape)
    .padding(.horizontal, Space.sm)
    .padding(.bottom, Space.sm)
  }

  // MARK: - Actions

  private func toggle(_ region: DetectedTextRegion) {
    Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
      if selectedIDs.contains(region.id) {
        selectedIDs.remove(region.id)
      } else {
        selectedIDs.insert(region.id)
      }
    }
  }

  private func detectText() async {
    phase = .detecting
    do {
      let found = try await detector.detectText(in: imageData)
      regions = DetectedTextRegion.readingOrder(found)
      selectedIDs = []
      phase = .loaded
    } catch {
      Logger(subsystem: "blue.catbird", category: "OCRTextSelection")
        .error("Failed to detect text in image: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "read text from this image", comment: "Action phrase when OCR text selection fails")
      ) {
        phase = .failed(message)
      }
    }
  }
}

// MARK: - Region Highlight

/// The box drawn over one recognized line on the image.
private struct RegionHighlight: View {
  @Environment(\.catbirdTheme) private var theme

  let isSelected: Bool
  let frame: CGRect
  let onTap: () -> Void

  var body: some View {
    // Breathing room so the outline sits around the glyphs, not on them.
    let box = frame.insetBy(dx: -Space.xs, dy: -Space.xs)
    Button(action: onTap) {
      highlight
        .frame(width: box.width, height: box.height)
        .contentShape(Radius.xs.shape)
    }
    .buttonStyle(.plain)
    .position(x: box.midX, y: box.midY)
    // The line list below carries the accessible control for each line.
    .accessibilityHidden(true)
  }

  @ViewBuilder
  private var highlight: some View {
    if isSelected {
      Color.clear
        .catbirdCard(.notice(.accent), radius: .xs)
        .overlay {
          Radius.xs.shape.strokeBorder(theme.accentChrome, lineWidth: 3)
        }
    } else {
      Radius.xs.shape
        .strokeBorder(theme.accentChrome, lineWidth: 1.5)
    }
  }
}

// MARK: - Line Row

private struct LineRow: View {
  @Environment(\.catbirdTheme) private var theme

  let text: String
  let isSelected: Bool
  let onTap: () -> Void

  var body: some View {
    Button(action: onTap) {
      HStack(alignment: .firstTextBaseline, spacing: Space.md) {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .catbirdSymbol(.row)
          .foregroundStyle(isSelected ? theme.accentChrome : theme.text(.tertiary))
          .accessibilityHidden(true)
        Text(verbatim: text)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.minHitTarget)
      .modifier(LineRowBackground(isSelected: isSelected))
      .contentShape(Radius.md.shape)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }
}

private struct LineRowBackground: ViewModifier {
  let isSelected: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if isSelected {
      content.catbirdCard(.notice(.accent))
    } else {
      content.catbirdCard(.embed)
    }
  }
}

private struct InlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

// MARK: - Geometry

extension DetectedTextRegion {
  /// The region's rectangle in a view of `size` showing the whole image.
  /// Vision's normalized boxes put the origin at the bottom left.
  func frame(in size: CGSize) -> CGRect {
    CGRect(
      x: boundingBox.minX * size.width,
      y: (1 - boundingBox.maxY) * size.height,
      width: boundingBox.width * size.width,
      height: boundingBox.height * size.height
    )
  }

  /// Top-to-bottom, then left-to-right for lines that share a row.
  static func readingOrder(_ regions: [DetectedTextRegion]) -> [DetectedTextRegion] {
    regions.sorted { lhs, rhs in
      let tolerance = min(lhs.boundingBox.height, rhs.boundingBox.height) / 2
      if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) < tolerance {
        return lhs.boundingBox.minX < rhs.boundingBox.minX
      }
      return lhs.boundingBox.midY > rhs.boundingBox.midY
    }
  }
}

#Preview {
  OCRTextSelectionView(
    image: Image(systemName: "photo"),
    imageData: Data(),
    onTextSelected: { _ in }
  )
}
