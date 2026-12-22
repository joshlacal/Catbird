//
//  PhotoEditorSheet.swift
//  Catbird
//
//  Created by Claude Code
//

import SwiftUI

#if os(iOS)
import Mantis
import UIKit

/// Bridge that lets the SwiftUI Done button drive the underlying Mantis CropViewController.
/// In customizable mode Mantis omits its own Done button, so we trigger the crop ourselves.
@MainActor
private final class CropController {
  weak var cropViewController: CropViewController?

  func performCrop() {
    cropViewController?.crop()
  }

  func setSquareAspectRatio() {
    cropViewController?.didSelectRatio(ratio: 1.0)
  }
}

/// A sheet that presents Mantis crop editor for editing images with custom toolbar
struct PhotoEditorSheet: View {
  let image: UIImage
  let onComplete: (UIImage) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var cropController = CropController()

  var body: some View {
    ZStack {
      // Mantis crop view controller
      MantisWrapper(
        image: image,
        controller: cropController,
        onCrop: { cropped in
          onComplete(cropped)
          dismiss()
        },
        onCancel: {
          dismiss()
        }
      )
      .ignoresSafeArea()

      // Custom toolbar overlay with material styling
      VStack {
        Spacer()

        HStack(spacing: Space.md) {
          // Cancel button
          Button(action: {
            dismiss()
          }) {
            HStack(spacing: Space.sm) {
              Image(systemName: "xmark")
              Text("Cancel")
            }
          }
          .buttonStyle(.catbird(.glass, size: .lg))

          Spacer()

          // Quick 1:1 square preset (non-destructive until Done)
          Button(action: {
            cropController.setSquareAspectRatio()
          }) {
            HStack(spacing: Space.xs) {
              Image(systemName: "square")
              Text("1:1")
            }
          }
          .buttonStyle(.catbird(.glass, size: .lg))
          .accessibilityLabel("Crop to Square")

          // Done button with checkmark — drives Mantis's crop() so the delegate fires.
          Button(action: {
            cropController.performCrop()
          }) {
            HStack(spacing: Space.sm) {
              Image(systemName: "checkmark")
              Text("Done")
            }
          }
          .buttonStyle(.catbird(.primary, size: .lg))
        }
        .padding(.horizontal, Space.xl)
        .padding(.bottom, Space.x4l)
      }
    }
    .interactiveDismissDisabled(true) // Prevent swipe-to-dismiss
  }
}

/// Internal wrapper for Mantis crop controller
private struct MantisWrapper: UIViewControllerRepresentable {
  let image: UIImage
  let controller: CropController
  let onCrop: (UIImage) -> Void
  let onCancel: () -> Void

  func makeUIViewController(context: Context) -> some UIViewController {
    var config = Mantis.Config()

    // Enable rotation dial
      config.cropViewConfig.showAttachedRotationControlView = true
      config.cropViewConfig.builtInRotationControlViewType = .rotationDial()

    // Allow user to pick from preset ratios; defaultRatio: 0 = free aspect
    config.presetFixedRatioType = .canUseMultiplePresetFixedRatio(defaultRatio: 0)

      // Use embedded toolbar mode so Mantis's built-in Cancel/Done bar is suppressed.
      // We supply our own Cancel/Done buttons via the SwiftUI overlay, while Mantis still
      // shows the rotation dial + ratio/reset option buttons.
      config.cropToolbarConfig.mode = .embedded
      let cropViewController = Mantis.cropViewController(image: image, config: config)
    cropViewController.delegate = context.coordinator
    controller.cropViewController = cropViewController

    return cropViewController
  }

  func updateUIViewController(_ uiViewController: UIViewControllerType, context: Context) {
    // No updates needed
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(onCrop: onCrop, onCancel: onCancel)
  }

  class Coordinator: NSObject, CropViewControllerDelegate {
    let onCrop: (UIImage) -> Void
    let onCancel: () -> Void

    init(onCrop: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
      self.onCrop = onCrop
      self.onCancel = onCancel
    }

    func cropViewControllerDidCrop(
      _ cropViewController: CropViewController,
      cropped: UIImage,
      transformation: Transformation,
      cropInfo: CropInfo
    ) {
      onCrop(cropped)
    }

    func cropViewControllerDidCancel(
      _ cropViewController: CropViewController,
      original: UIImage
    ) {
      onCancel()
    }

    func cropViewControllerDidFailToCrop(
      _ cropViewController: CropViewController,
      original: UIImage
    ) {
      onCancel()
    }

    func cropViewControllerDidBeginResize(
      _ cropViewController: CropViewController
    ) {
      // Optional: track analytics
    }

    func cropViewControllerDidEndResize(
      _ cropViewController: CropViewController,
      original: UIImage,
      cropInfo: CropInfo
    ) {
      // Optional: track analytics
    }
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
