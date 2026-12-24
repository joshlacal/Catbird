//
//  PhotoCropShapeStrip.swift
//  Catbird
//

#if os(iOS)
  import SwiftUI
  import UIKit

  /// A row of crop shapes, each previewed with the photo being edited.
  struct PhotoCropShapeStrip: View {
    let image: UIImage
    let model: PhotoCropModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnail: UIImage?

    var body: some View {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.xs) {
            ForEach(PhotoCropShape.choices(forImageAspect: model.imageAspect), id: \.self) { shape in
              PhotoCropShapeButton(
                shape: shape,
                imageAspect: model.imageAspect,
                thumbnail: thumbnail,
                isSelected: model.shape == shape
              ) {
                model.select(shape)
              }
              .id(shape)
            }
          }
          .padding(.horizontal, Space.screenMargin)
        }
        .onChange(of: model.shape) { _, shape in
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            proxy.scrollTo(shape, anchor: .center)
          }
        }
      }
      .task(id: model.quarterTurns) {
        thumbnail = await Self.thumbnail(of: image, quarterTurns: model.quarterTurns)
      }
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
    let shape: PhotoCropShape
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
          Text(verbatim: shape.title)
            .appFont(AppTextRole.caption.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? theme.accentText : theme.text(.secondary))
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, Space.xs)
        .frame(minWidth: Space.x6l, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .catbirdAnimation(Motion.instant, value: isSelected)
      .accessibilityLabel(Text(verbatim: shape.accessibilityLabel))
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var preview: some View {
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
