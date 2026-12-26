//
//  PhotoCropShapeStrip.swift
//  Catbird
//

#if os(iOS)
  import SwiftUI
  import UIKit

  /// The crop shapes, each previewed with the photo being edited: the common ones in a
  /// row, the rest in a popover. The popover lies over the photo because giving the
  /// shapes more room below it would resize the canvas, which discards the crop.
  struct PhotoCropShapeStrip: View {
    let image: UIImage
    let model: PhotoCropModel

    @Environment(\.catbirdTheme) private var theme
    @State private var thumbnail: UIImage?
    @State private var showsRatios = false

    var body: some View {
      HStack(alignment: .top, spacing: Space.xs) {
        ForEach(PhotoCropShape.primary, id: \.self) { shape in
          button(for: shape)
        }
        moreButton
      }
      .padding(.horizontal, Space.screenMargin)
      .task(id: model.quarterTurns) {
        thumbnail = await Self.thumbnail(of: image, quarterTurns: model.quarterTurns)
      }
    }

    /// Shows the chosen ratio once there is one, so the row always names the current shape.
    private var moreButton: some View {
      let ratio = PhotoCropShape.primary.contains(model.shape) ? nil : model.shape
      return PhotoCropShapeButton(
        shape: ratio,
        imageAspect: model.imageAspect,
        thumbnail: thumbnail,
        isSelected: ratio != nil
      ) {
        showsRatios = true
      }
      .accessibilityLabel(Text("More shapes", comment: "Opens the list of other crop shapes"))
      .accessibilityValue(Text(verbatim: ratio?.accessibilityLabel ?? ""))
      .accessibilityIdentifier("photoCrop.moreShapes")
      .popover(isPresented: $showsRatios, arrowEdge: .bottom) {
        // The editor is dark whatever the app's theme, and a popover would
        // follow the theme.
        ratioGrid
          .presentationCompactAdaptation(.popover)
          .presentationBackground(theme.surface(.elevated))
          .preferredColorScheme(.dark)
      }
    }

    private var ratioGrid: some View {
      VStack(spacing: Space.sm) {
        ForEach(PhotoCropShape.ratios(forImageAspect: model.imageAspect), id: \.self) { row in
          HStack(alignment: .top, spacing: Space.xs) {
            ForEach(row, id: \.self) { shape in
              button(for: shape)
            }
          }
        }
      }
      .padding(Space.lg)
    }

    private func button(for shape: PhotoCropShape) -> some View {
      PhotoCropShapeButton(
        shape: shape,
        imageAspect: model.imageAspect,
        thumbnail: thumbnail,
        isSelected: model.shape == shape
      ) {
        model.select(shape)
        showsRatios = false
      }
      .accessibilityLabel(Text(verbatim: shape.accessibilityLabel))
    }

    private static func thumbnail(of image: UIImage, quarterTurns: Int) async -> UIImage? {
      let longestSide = max(image.size.width, image.size.height)
      guard longestSide > 0 else { return nil }
      let scale = min(1, 240 / longestSide)
      let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
      return await image.byPreparingThumbnail(ofSize: size)?.turnedCounterclockwise(quarterTurns)
    }
  }

  private struct PhotoCropShapeButton: View {
    /// Nil for the button that opens the other shapes, while none of them is chosen.
    let shape: PhotoCropShape?
    let imageAspect: CGFloat
    let thumbnail: UIImage?
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      Button(action: action) {
        VStack(spacing: Space.xs) {
          preview
            .frame(width: ControlHeight.lg, height: ControlHeight.lg)
          Text(verbatim: shape?.title ?? String(localized: "More"))
            .appFont(AppTextRole.caption.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? theme.accentText : theme.text(.secondary))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
        }
        .padding(.vertical, Space.xs)
        .frame(minWidth: Space.x6l, maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .catbirdAnimation(Motion.instant, value: isSelected)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var preview: some View {
      if let shape {
        preview(of: shape)
      } else {
        Image(systemName: "aspectratio")
          .appFont(AppTextRole.title2)
          .foregroundStyle(theme.text(.secondary))
      }
    }

    private func preview(of shape: PhotoCropShape) -> some View {
      let size = shape.previewSize(side: ControlHeight.lg, imageAspect: imageAspect)
      return theme.surface(.elevated)
        .overlay {
          if let thumbnail {
            Image(uiImage: thumbnail)
              .resizable()
              .scaledToFill()
          }
        }
        .frame(width: size.width, height: size.height)
        .catbirdClip(.xs)
        .overlay {
          Radius.xs.shape.strokeBorder(
            isSelected ? theme.accentChrome : theme.border(.prominent),
            style: StrokeStyle(
              lineWidth: isSelected ? 2 : 1,
              dash: shape == .free ? [Space.xs, Space.hairline] : []
            )
          )
        }
    }
  }

  extension UIImage {
    /// The image drawn upright after the given number of counterclockwise quarter turns.
    fileprivate func turnedCounterclockwise(_ quarterTurns: Int) -> UIImage {
      guard quarterTurns != 0 else { return self }
      let turned =
        quarterTurns.isMultiple(of: 2)
        ? size : CGSize(width: size.height, height: size.width)
      let format = UIGraphicsImageRendererFormat()
      format.scale = scale
      return UIGraphicsImageRenderer(size: turned, format: format).image { context in
        context.cgContext.translateBy(x: turned.width / 2, y: turned.height / 2)
        context.cgContext.rotate(by: -CGFloat(quarterTurns) * .pi / 2)
        draw(
          in: CGRect(
            x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height
          ))
      }
    }
  }
#endif
