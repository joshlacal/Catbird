//
//  PhotoEditorSheet.swift
//  Catbird
//
//  Created by Claude Code
//

import SwiftUI

#if os(iOS)
import UIKit

  /// Full-screen crop editor: the photo, a row of shapes to crop it to, and the actions.
  ///
  /// The controls sit below the photo rather than over it, so they never cover a frame edge.
struct PhotoEditorSheet: View {
  let image: UIImage
  let onComplete: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model: PhotoCropModel
    @State private var cropFailed = false

    init(image: UIImage, onComplete: @escaping (UIImage) -> Void) {
      self.image = image
      self.onComplete = onComplete
      _model = State(initialValue: PhotoCropModel(imageSize: image.size))
    }

    var body: some View {
      PhotoEditorContent(image: image, model: model) { cropped in
        onComplete(cropped)
        dismiss()
      } onFailure: {
        cropFailed = true
      } onCancel: {
        dismiss()
      }
      .catbirdForcedDarkTheme()
      .interactiveDismissDisabled(true)
      // The status bar follows the app's appearance, so in light mode it is black on black here.
      .statusBarHidden()
      .alert("Couldn't Crop Photo", isPresented: $cropFailed) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("Your photo hasn't changed. Try again, or tap Cancel to keep it as it is.")
    }
  }
}

  private struct PhotoEditorContent: View {
  let image: UIImage
    let model: PhotoCropModel
  let onCrop: (UIImage) -> Void
    let onFailure: () -> Void
  let onCancel: () -> Void

    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: Space.sm) {
        PhotoCropCanvas(image: image, model: model, onCrop: onCrop, onFailure: onFailure)
        PhotoCropShapeStrip(image: image, model: model)
        actions
    }
      .padding(.bottom, Space.sm)
      .background { theme.surface(.canvas).ignoresSafeArea() }
    }

    private var actions: some View {
      HStack(spacing: Space.sm) {
        Button("Cancel", action: onCancel)
          .buttonStyle(.catbird(.glass, size: .md))
        Spacer(minLength: 0)
        CatbirdIconButton(systemImage: "rotate.left", label: "Rotate Left", style: .glass) {
          model.rotate()
        }
        CatbirdIconButton(systemImage: "arrow.counterclockwise", label: "Reset Crop", style: .glass) {
          model.reset()
        }
        .disabled(!model.canReset)
        Spacer(minLength: 0)
        Button("Done") { model.crop() }
          .buttonStyle(.catbird(.primary, size: .md))
    }
      .padding(.horizontal, Space.screenMargin)
  }
}

#elseif os(macOS)

struct PhotoEditorSheet: View {
  let image: NSImage
  let onComplete: (NSImage) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var isCropping = false

  var body: some View {
    VStack(spacing: Space.lg) {
      Text("Photo Editing")
        .appFont(AppTextRole.title3.weight(.semibold))

      Image(nsImage: image)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(maxHeight: 220)
        .catbirdClip(.md)

      HStack(spacing: Space.md) {
        Button("Cancel") {
          dismiss()
        }
        .buttonStyle(.catbird(.outline, size: .md))

        Button("Crop to Square") {
          cropSquare()
        }
        .buttonStyle(.catbird(.primary, size: .md, isLoading: isCropping))
        .disabled(isCropping)
      }
    }
    .padding(Space.xl)
    .frame(minWidth: 360, minHeight: 340)
  }

  private func cropSquare() {
    guard let data = image.jpegData(compressionQuality: 0.95) else { return }
    isCropping = true
    Task {
      let cropped = await ComposerImagePreparation.squareCropped(data)
      await MainActor.run {
        isCropping = false
        if let croppedData = cropped?.data, let nsImage = NSImage(data: croppedData) {
          onComplete(nsImage)
          dismiss()
        }
      }
    }
  }
}

#endif
