#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import os

private let cameraCaptureLogger = Logger(
  subsystem: Bundle.main.bundleIdentifier ?? "Catbird",
  category: "CameraCapture"
)

@MainActor
protocol CameraPickerConfiguring: AnyObject {
  var sourceType: UIImagePickerController.SourceType { get set }
  var mediaTypes: [String] { get set }
  var cameraDevice: UIImagePickerController.CameraDevice { get set }
  var cameraCaptureMode: UIImagePickerController.CameraCaptureMode { get set }
  var videoQuality: UIImagePickerController.QualityType { get set }
}

extension UIImagePickerController: CameraPickerConfiguring {}

struct CameraCaptureCapabilities: Sendable {
  let isCameraSourceAvailable: @MainActor @Sendable () -> Bool
  let availableCameraMediaTypes: @MainActor @Sendable () -> [String]?
  let isCameraDeviceAvailable: @MainActor @Sendable (UIImagePickerController.CameraDevice) -> Bool
  let availableCaptureModes: @MainActor @Sendable (UIImagePickerController.CameraDevice) -> [UIImagePickerController.CameraCaptureMode]

  static let live = Self(
    isCameraSourceAvailable: {
      UIImagePickerController.isSourceTypeAvailable(.camera)
    },
    availableCameraMediaTypes: {
      UIImagePickerController.availableMediaTypes(for: .camera)
    },
    isCameraDeviceAvailable: { device in
      UIImagePickerController.isCameraDeviceAvailable(device)
    },
    availableCaptureModes: { device in
      (UIImagePickerController.availableCaptureModes(for: device) ?? [])
        .compactMap { UIImagePickerController.CameraCaptureMode(rawValue: $0.intValue) }
    }
  )
}

enum CameraCaptureConfigurationFailure: Error, Equatable, Sendable {
  case cameraUnavailable
  case unsupportedMediaType(String)
  case unsupportedCaptureMode(UIImagePickerController.CameraCaptureMode)
}

extension CameraCaptureMode {
  /// Media types the camera must offer for this mode to open at all.
  var requiredMediaTypeIdentifiers: [String] {
    switch self {
    case .photo, .photoOrVideo: [UTType.image.identifier]
    case .video: [UTType.movie.identifier]
    }
  }

  /// Media types added when the camera has them. Offering photo and movie together is what
  /// makes the system camera show its switch between the two; a camera without movie
  /// support opens for photos only.
  var optionalMediaTypeIdentifiers: [String] {
    switch self {
    case .photo, .video: []
    case .photoOrVideo: [UTType.movie.identifier]
    }
  }

  /// The mode the camera opens in.
  var pickerCaptureMode: UIImagePickerController.CameraCaptureMode {
    switch self {
    case .photo, .photoOrVideo: .photo
    case .video: .video
    }
  }
}

@MainActor
enum CameraCaptureConfigurator {
  static func configure(
    _ picker: any CameraPickerConfiguring,
    for mode: CameraCaptureMode,
    capabilities: CameraCaptureCapabilities = .live
  ) -> Result<Void, CameraCaptureConfigurationFailure> {
    guard capabilities.isCameraSourceAvailable() else {
      return .failure(.cameraUnavailable)
    }

    let requiredMediaTypes = mode.requiredMediaTypeIdentifiers
    let supportedMediaTypes = capabilities.availableCameraMediaTypes() ?? []
    if let missing = requiredMediaTypes.first(where: { !supportedMediaTypes.contains($0) }) {
      return .failure(.unsupportedMediaType(missing))
    }

    picker.sourceType = .camera

    let requiredCaptureMode = mode.pickerCaptureMode
    let activeDevice = picker.cameraDevice
    let activeDeviceSupportsMode =
      capabilities.isCameraDeviceAvailable(activeDevice)
      && capabilities.availableCaptureModes(activeDevice).contains(requiredCaptureMode)

    if !activeDeviceSupportsMode {
      let alternateDevice: UIImagePickerController.CameraDevice = activeDevice == .rear ? .front : .rear
      if capabilities.isCameraDeviceAvailable(alternateDevice),
         capabilities.availableCaptureModes(alternateDevice).contains(requiredCaptureMode) {
        picker.cameraDevice = alternateDevice
      } else {
        return .failure(.unsupportedCaptureMode(requiredCaptureMode))
      }
    }

    // UIImagePickerController throws NSInvalidArgumentException if cameraCaptureMode is
    // assigned before mediaTypes contains the matching UTType identifier.
    let offeredMediaTypes =
      requiredMediaTypes + mode.optionalMediaTypeIdentifiers.filter(supportedMediaTypes.contains)
    picker.mediaTypes = offeredMediaTypes
    picker.cameraCaptureMode = requiredCaptureMode

    if offeredMediaTypes.contains(UTType.movie.identifier) {
      picker.videoQuality = .typeHigh
    }

    return .success(())
  }
}

struct CameraCaptureView: UIViewControllerRepresentable {
  let mode: CameraCaptureMode
  let onCapture: (CapturedMedia) -> Void
  let onCancel: () -> Void
  private let capabilities: CameraCaptureCapabilities

  init(
    mode: CameraCaptureMode,
    onCapture: @escaping (CapturedMedia) -> Void,
    onCancel: @escaping () -> Void,
    capabilities: CameraCaptureCapabilities = .live
  ) {
    self.mode = mode
    self.onCapture = onCapture
    self.onCancel = onCancel
    self.capabilities = capabilities
  }

  func makeUIViewController(context: Context) -> UIViewController {
    makeController(coordinator: context.coordinator)
  }

  @MainActor
  func makeController(coordinator: Coordinator) -> UIViewController {
    let picker = UIImagePickerController()
    switch CameraCaptureConfigurator.configure(picker, for: mode, capabilities: capabilities) {
    case .success:
      picker.delegate = coordinator
      return picker
    case .failure(let failure):
      cameraCaptureLogger.error(
        "Camera capture unavailable for mode \(String(describing: mode)): \(String(describing: failure))"
      )
      coordinator.cancelUnavailablePresentation()
      return UIViewController()
    }
  }

  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
    context.coordinator.parent = self
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  @MainActor
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var parent: CameraCaptureView
    private var hasFinished = false
    private(set) var pendingActionTask: Task<Void, Never>?

    init(parent: CameraCaptureView) {
      self.parent = parent
    }

    func cancelUnavailablePresentation() {
      guard !hasFinished else { return }
      hasFinished = true
      pendingActionTask = Task { @MainActor [weak self] in
        defer { self?.pendingActionTask = nil }
        self?.parent.onCancel()
      }
    }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      handlePickedMedia(info: info)
    }

    func handlePickedMedia(
      info: [UIImagePickerController.InfoKey: Any],
      importVideo: @escaping @Sendable (URL) async throws -> URL = { sourceURL in
        let store = try CapturedVideoStore.applicationStore()
        return try await store.importVideo(from: sourceURL)
      }
    ) {
      guard !hasFinished else { return }
      hasFinished = true

      let pickedVideo: Bool
      switch parent.mode {
      case .photo: pickedVideo = false
      case .video: pickedVideo = true
      case .photoOrVideo: pickedVideo = (info[.mediaType] as? String) == UTType.movie.identifier
      }

      if !pickedVideo {
        if let image = info[.originalImage] as? UIImage,
           let data = image.jpegData(compressionQuality: 0.9) {
          cameraCaptureLogger.info("Captured photo with \(data.count) bytes")
          parent.onCapture(.photo(data))
          return
        }
        cameraCaptureLogger.error("Photo capture completed without usable image")
        parent.onCancel()
      } else {
        guard let sourceURL = info[.mediaURL] as? URL else {
          cameraCaptureLogger.error("Video capture completed without media URL")
          parent.onCancel()
          return
        }

        pendingActionTask = Task { @MainActor [weak self] in
          defer { self?.pendingActionTask = nil }
          let accessedSecurityScope = sourceURL.startAccessingSecurityScopedResource()
          defer {
            if accessedSecurityScope {
              sourceURL.stopAccessingSecurityScopedResource()
            }
          }

          do {
            let destinationURL = try await importVideo(sourceURL)
            cameraCaptureLogger.info("Captured video into managed draft storage")
            self?.parent.onCapture(.video(destinationURL))
          } catch {
            cameraCaptureLogger.error("Failed to preserve captured video: \(error.localizedDescription)")
            self?.parent.onCancel()
          }
        }
      }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      guard !hasFinished else { return }
      hasFinished = true
      cameraCaptureLogger.info("Camera capture cancelled")
      parent.onCancel()
    }
  }
}
#endif
