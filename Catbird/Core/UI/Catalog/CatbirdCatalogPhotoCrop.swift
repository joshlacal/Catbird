//
//  CatbirdCatalogPhotoCrop.swift
//  Catbird
//

#if DEBUG
  import SwiftUI
  #if os(iOS)
    import UIKit
  #endif

  /// The photo editor over the composer's full-screen cover, with a photo that has
  /// letterbox bars to crop away. `-CatbirdCatalogPortraitPhoto 1` uses a tall photo.
  struct CatalogPhotoCropSurface: View {
    #if os(iOS)
      @State private var isPresented = true
      @State private var result: UIImage?

      var body: some View {
        VStack(spacing: Space.lg) {
          if let result {
            Image(uiImage: result)
              .resizable()
              .scaledToFit()
            Text(verbatim: "\(Int(result.size.width)) x \(Int(result.size.height))")
              .appFont(AppTextRole.body)
          }
          Button("Edit photo") { isPresented = true }
            .buttonStyle(.catbird(.primary, size: .md))
        }
        .padding(Space.lg)
        .fullScreenCover(isPresented: $isPresented) {
          PhotoEditorSheet(image: Self.photo) { result = $0 }
        }
      }

      private static let photo: UIImage = {
        let isPortrait = UserDefaults.standard.bool(forKey: "CatbirdCatalogPortraitPhoto")
        let size = isPortrait ? CGSize(width: 900, height: 1600) : CGSize(width: 1600, height: 900)
        let bar: CGFloat = 120
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
          let bounds = CGRect(origin: .zero, size: size)
          context.cgContext.setFillColor(gray: 0, alpha: 1)
          context.fill(bounds)
          let picture = isPortrait ? bounds.insetBy(dx: 0, dy: bar) : bounds.insetBy(dx: bar, dy: 0)
          context.cgContext.setFillColor(red: 0.3, green: 0.7, blue: 0.85, alpha: 1)
          context.fill(picture)
          context.cgContext.setFillColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)
          context.cgContext.fillEllipse(
            in: CGRect(
              x: picture.midX - 180, y: picture.midY - 260, width: 360, height: 360
            ))
          context.cgContext.setFillColor(red: 0.3, green: 0.65, blue: 0.35, alpha: 1)
          context.fill(
            CGRect(
              x: picture.minX, y: picture.maxY - 220, width: picture.width, height: 220
            ))
        }
      }()
    #else
      var body: some View {
        Text(verbatim: "The photo crop surface is iOS only.")
      }
    #endif
  }
#endif
