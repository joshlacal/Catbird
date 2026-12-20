import Foundation
import Testing
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Camera Capture Configuration Tests")
struct CameraCaptureViewTests {
  #if os(iOS)
  @MainActor
  private final class RecordingCameraPicker: CameraPickerConfiguring {
    enum Operation: Equatable {
      case setSourceType(UIImagePickerController.SourceType)
      case setMediaTypes([String])
      case setCameraDevice(UIImagePickerController.CameraDevice)
      case setCameraCaptureMode(UIImagePickerController.CameraCaptureMode)
      case setVideoQuality(UIImagePickerController.QualityType)
    }

    private(set) var operations: [Operation] = []
    private(set) var invariantViolations: [String] = []

    var sourceType: UIImagePickerController.SourceType = .photoLibrary {
      didSet {
        operations.append(.setSourceType(sourceType))
      }
    }

    var mediaTypes: [String] = [UTType.image.identifier] {
      didSet {
        operations.append(.setMediaTypes(mediaTypes))
      }
    }

    var cameraDevice: UIImagePickerController.CameraDevice = .rear {
      didSet {
        if sourceType != .camera {
          invariantViolations.append("cameraDevice set while sourceType != .camera")
        }
        operations.append(.setCameraDevice(cameraDevice))
      }
    }

    var cameraCaptureMode: UIImagePickerController.CameraCaptureMode = .photo {
      didSet {
        if sourceType != .camera {
          invariantViolations.append("cameraCaptureMode set while sourceType != .camera")
        }
        let requiredMediaType = cameraCaptureMode == .video
          ? UTType.movie.identifier
          : UTType.image.identifier
        if !mediaTypes.contains(requiredMediaType) {
          invariantViolations.append(
            "cameraCaptureMode \(cameraCaptureMode.rawValue) set before mediaTypes contained \(requiredMediaType)"
          )
        }
        operations.append(.setCameraCaptureMode(cameraCaptureMode))
      }
    }

    var videoQuality: UIImagePickerController.QualityType = .typeMedium {
      didSet {
        operations.append(.setVideoQuality(videoQuality))
      }
    }

    init(
      initialMediaTypes: [String] = [UTType.image.identifier],
      initialCameraDevice: UIImagePickerController.CameraDevice = .rear
    ) {
      self.mediaTypes = initialMediaTypes
      self.cameraDevice = initialCameraDevice
      self.operations = []
      self.invariantViolations = []
    }
  }

  private func makeCapabilities(
    cameraAvailable: Bool = true,
    mediaTypes: [String]? = [UTType.image.identifier, UTType.movie.identifier],
    availableDevices: Set<UIImagePickerController.CameraDevice> = [.rear, .front],
    captureModes: [UIImagePickerController.CameraDevice: [UIImagePickerController.CameraCaptureMode]] = [
      .rear: [.photo, .video],
      .front: [.photo, .video]
    ]
  ) -> CameraCaptureCapabilities {
    CameraCaptureCapabilities(
      isCameraSourceAvailable: { cameraAvailable },
      availableCameraMediaTypes: { mediaTypes },
      isCameraDeviceAvailable: { availableDevices.contains($0) },
      availableCaptureModes: { captureModes[$0] ?? [] }
    )
  }

  private func configurationFailure(
    from result: Result<Void, CameraCaptureConfigurationFailure>
  ) -> CameraCaptureConfigurationFailure? {
    switch result {
    case .success:
      return nil
    case .failure(let failure):
      return failure
    }
  }

  @MainActor
  @Test("Video mode assigns movie mediaTypes strictly before cameraCaptureMode")
  func videoModeSetsMediaTypesBeforeCaptureMode() throws {
    let picker = RecordingCameraPicker()

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .video,
      capabilities: makeCapabilities()
    )

    #expect(configurationFailure(from: result) == nil)
    #expect(picker.invariantViolations.isEmpty)
    #expect(picker.sourceType == .camera)
    #expect(picker.mediaTypes == [UTType.movie.identifier])
    #expect(picker.cameraCaptureMode == .video)
    #expect(picker.videoQuality == .typeHigh)

    let sourceIndex = try #require(picker.operations.firstIndex(of: .setSourceType(.camera)))
    let mediaTypesIndex = try #require(
      picker.operations.firstIndex(of: .setMediaTypes([UTType.movie.identifier]))
    )
    let captureModeIndex = try #require(
      picker.operations.firstIndex(of: .setCameraCaptureMode(.video))
    )
    #expect(sourceIndex < mediaTypesIndex)
    #expect(mediaTypesIndex < captureModeIndex)
  }

  @MainActor
  @Test("Photo mode assigns image mediaTypes strictly before cameraCaptureMode")
  func photoModeSetsMediaTypesBeforeCaptureMode() throws {
    let picker = RecordingCameraPicker(initialMediaTypes: [])

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .photo,
      capabilities: makeCapabilities()
    )

    #expect(configurationFailure(from: result) == nil)
    #expect(picker.invariantViolations.isEmpty)
    #expect(picker.sourceType == .camera)
    #expect(picker.mediaTypes == [UTType.image.identifier])
    #expect(picker.cameraCaptureMode == .photo)
    #expect(picker.videoQuality == .typeMedium)

    let sourceIndex = try #require(picker.operations.firstIndex(of: .setSourceType(.camera)))
    let mediaTypesIndex = try #require(
      picker.operations.firstIndex(of: .setMediaTypes([UTType.image.identifier]))
    )
    let captureModeIndex = try #require(
      picker.operations.firstIndex(of: .setCameraCaptureMode(.photo))
    )
    #expect(sourceIndex < mediaTypesIndex)
    #expect(mediaTypesIndex < captureModeIndex)
  }

  @MainActor
  @Test("Configuration fails safely without mutating picker when camera is unavailable")
  func cameraUnavailableFailsWithoutMutatingPicker() {
    let picker = RecordingCameraPicker()

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .video,
      capabilities: makeCapabilities(cameraAvailable: false)
    )

    #expect(configurationFailure(from: result) == .cameraUnavailable)
    #expect(picker.operations.isEmpty)
    #expect(picker.invariantViolations.isEmpty)
  }

  @MainActor
  @Test("Configuration fails safely when movie media type is unsupported")
  func unsupportedMovieMediaTypeFailsSafely() {
    let picker = RecordingCameraPicker()

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .video,
      capabilities: makeCapabilities(mediaTypes: [UTType.image.identifier])
    )

    #expect(configurationFailure(from: result) == .unsupportedMediaType(UTType.movie.identifier))
    #expect(picker.operations.isEmpty)
    #expect(picker.invariantViolations.isEmpty)
  }

  @MainActor
  @Test("Configuration fails safely when available camera media types is nil")
  func nilAvailableMediaTypesFailsSafely() {
    let picker = RecordingCameraPicker()

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .photo,
      capabilities: makeCapabilities(mediaTypes: nil)
    )

    #expect(configurationFailure(from: result) == .unsupportedMediaType(UTType.image.identifier))
    #expect(picker.operations.isEmpty)
    #expect(picker.invariantViolations.isEmpty)
  }

  @MainActor
  @Test("Configuration fails safely when no camera device supports the capture mode")
  func unsupportedCaptureModeFailsBeforeAssigningCaptureMode() {
    let picker = RecordingCameraPicker()

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .video,
      capabilities: makeCapabilities(
        captureModes: [
          .rear: [.photo],
          .front: [.photo]
        ]
      )
    )

    #expect(configurationFailure(from: result) == .unsupportedCaptureMode(.video))
    #expect(picker.invariantViolations.isEmpty)
    #expect(!picker.operations.contains(.setCameraCaptureMode(.video)))
  }

  @MainActor
  @Test("Configuration switches to alternate camera device when active device lacks requested mode")
  func fallsBackToAlternateCameraDeviceSupportingVideo() throws {
    let picker = RecordingCameraPicker(initialCameraDevice: .rear)

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .video,
      capabilities: makeCapabilities(
        captureModes: [
          .rear: [.photo],
          .front: [.photo, .video]
        ]
      )
    )

    #expect(configurationFailure(from: result) == nil)
    #expect(picker.invariantViolations.isEmpty)
    #expect(picker.cameraDevice == .front)
    #expect(picker.mediaTypes == [UTType.movie.identifier])
    #expect(picker.cameraCaptureMode == .video)

    let mediaTypesIndex = try #require(
      picker.operations.firstIndex(of: .setMediaTypes([UTType.movie.identifier]))
    )
    let captureModeIndex = try #require(
      picker.operations.firstIndex(of: .setCameraCaptureMode(.video))
    )
    #expect(mediaTypesIndex < captureModeIndex)
  }

  @MainActor
  @Test("Unavailable camera presentation returns a fallback controller and invokes onCancel asynchronously")
  func unavailablePresentationCancelsAsynchronously() async {
    var cancelCount = 0
    var captureCount = 0
    let view = CameraCaptureView(
      mode: .video,
      onCapture: { _ in captureCount += 1 },
      onCancel: { cancelCount += 1 },
      capabilities: makeCapabilities(cameraAvailable: false)
    )
    let coordinator = view.makeCoordinator()

    let controller = view.makeController(coordinator: coordinator)

    #expect(!(controller is UIImagePickerController))
    #expect(cancelCount == 0)
    #expect(captureCount == 0)

    await coordinator.pendingActionTask?.value

    #expect(cancelCount == 1)
    #expect(captureCount == 0)
  }

  @MainActor
  @Test("Coordinator imports captured video URL and delivers it once")
  func coordinatorImportsCapturedVideo() async throws {
    let expectedDestination = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("mov")
    let sourceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("mov")
    var capturedURLs: [URL] = []
    var cancelCount = 0

    let view = CameraCaptureView(
      mode: .video,
      onCapture: { media in
        if case .video(let url) = media {
          capturedURLs.append(url)
        }
      },
      onCancel: { cancelCount += 1 }
    )
    let coordinator = view.makeCoordinator()

    // Even if an auxiliary preview image is present, video mode must still prefer mediaURL.
    let previewImage = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    let info: [UIImagePickerController.InfoKey: Any] = [
      .originalImage: previewImage,
      .mediaURL: sourceURL
    ]

    coordinator.handlePickedMedia(info: info) { incomingURL in
      #expect(incomingURL == sourceURL)
      return expectedDestination
    }
    // Duplicate callback while import is in flight must be ignored.
    coordinator.handlePickedMedia(info: info) { _ in
      expectedDestination
    }

    await coordinator.pendingActionTask?.value

    #expect(capturedURLs == [expectedDestination])
    #expect(cancelCount == 0)
  }

  @MainActor
  @Test("Coordinator cancels cleanly when captured video import fails")
  func coordinatorCancelsWhenVideoImportFails() async {
    struct ImportFailure: Error {}
    let sourceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("mov")
    var captureCount = 0
    var cancelCount = 0

    let view = CameraCaptureView(
      mode: .video,
      onCapture: { _ in captureCount += 1 },
      onCancel: { cancelCount += 1 }
    )
    let coordinator = view.makeCoordinator()

    coordinator.handlePickedMedia(info: [.mediaURL: sourceURL]) { _ in
      throw ImportFailure()
    }

    await coordinator.pendingActionTask?.value

    #expect(captureCount == 0)
    #expect(cancelCount == 1)
  }

  @MainActor
  @Test("Coordinator delivers captured photo data in photo mode")
  func coordinatorDeliversPhotoData() {
    var capturedPhotoByteCount: Int?
    var cancelCount = 0
    let view = CameraCaptureView(
      mode: .photo,
      onCapture: { media in
        if case .photo(let data) = media {
          capturedPhotoByteCount = data.count
        }
      },
      onCancel: { cancelCount += 1 }
    )
    let coordinator = view.makeCoordinator()
    let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }

    coordinator.handlePickedMedia(info: [.originalImage: image])

    #expect((capturedPhotoByteCount ?? 0) > 0)
    #expect(cancelCount == 0)
  }

  @MainActor
  @Test("Photo-or-video mode offers both media types and opens on photo")
  func photoOrVideoModeOffersBothMediaTypes() throws {
    let picker = RecordingCameraPicker()
    let bothMediaTypes = [UTType.image.identifier, UTType.movie.identifier]

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .photoOrVideo,
      capabilities: makeCapabilities()
    )

    #expect(configurationFailure(from: result) == nil)
    #expect(picker.invariantViolations.isEmpty)
    #expect(picker.sourceType == .camera)
    #expect(picker.mediaTypes == bothMediaTypes)
    #expect(picker.cameraCaptureMode == .photo)
    #expect(picker.videoQuality == .typeHigh)

    let mediaTypesIndex = try #require(picker.operations.firstIndex(of: .setMediaTypes(bothMediaTypes)))
    let captureModeIndex = try #require(picker.operations.firstIndex(of: .setCameraCaptureMode(.photo)))
    #expect(mediaTypesIndex < captureModeIndex)
  }

  @MainActor
  @Test("Photo-or-video mode opens for photos only when the camera cannot record movies")
  func photoOrVideoModeFallsBackToPhoto() {
    let picker = RecordingCameraPicker()

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .photoOrVideo,
      capabilities: makeCapabilities(mediaTypes: [UTType.image.identifier])
    )

    #expect(configurationFailure(from: result) == nil)
    #expect(picker.invariantViolations.isEmpty)
    #expect(picker.mediaTypes == [UTType.image.identifier])
    #expect(picker.cameraCaptureMode == .photo)
    #expect(!picker.operations.contains(.setVideoQuality(.typeHigh)))
  }

  @MainActor
  @Test("Photo-or-video mode fails safely when the camera cannot take photos")
  func photoOrVideoModeNeedsImageSupport() {
    let picker = RecordingCameraPicker()

    let result = CameraCaptureConfigurator.configure(
      picker,
      for: .photoOrVideo,
      capabilities: makeCapabilities(mediaTypes: [UTType.movie.identifier])
    )

    #expect(configurationFailure(from: result) == .unsupportedMediaType(UTType.image.identifier))
    #expect(picker.operations.isEmpty)
  }

  @MainActor
  @Test("Photo-or-video mode delivers a photo when the camera reports an image")
  func photoOrVideoModeDeliversPhoto() {
    var capturedPhotoByteCount: Int?
    var capturedVideoCount = 0
    let view = CameraCaptureView(
      mode: .photoOrVideo,
      onCapture: { media in
        switch media {
        case .photo(let data): capturedPhotoByteCount = data.count
        case .video: capturedVideoCount += 1
        }
      },
      onCancel: {}
    )
    let coordinator = view.makeCoordinator()
    let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }

    coordinator.handlePickedMedia(info: [
      .mediaType: UTType.image.identifier,
      .originalImage: image
    ])

    #expect((capturedPhotoByteCount ?? 0) > 0)
    #expect(capturedVideoCount == 0)
  }

  @MainActor
  @Test("Photo-or-video mode delivers a video when the camera reports a movie")
  func photoOrVideoModeDeliversVideo() async {
    let sourceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("mov")
    let expectedDestination = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("mov")
    var capturedURLs: [URL] = []
    var capturedPhotoCount = 0
    let view = CameraCaptureView(
      mode: .photoOrVideo,
      onCapture: { media in
        switch media {
        case .photo: capturedPhotoCount += 1
        case .video(let url): capturedURLs.append(url)
        }
      },
      onCancel: {}
    )
    let coordinator = view.makeCoordinator()

    coordinator.handlePickedMedia(info: [
      .mediaType: UTType.movie.identifier,
      .mediaURL: sourceURL
    ]) { _ in
      expectedDestination
    }
    await coordinator.pendingActionTask?.value

    #expect(capturedURLs == [expectedDestination])
    #expect(capturedPhotoCount == 0)
  }
  #endif

  @Test("FAB quick actions gate photo and video independently by camera media type support")
  func fabQuickActionsGateByMediaTypes() {
    #expect(
      FAB.quickActions(
        hasCamera: false,
        availableCameraMediaTypes: [UTType.image.identifier, UTType.movie.identifier]
      ) == [.newPost, .browseDrafts]
    )
    #expect(
      FAB.quickActions(
        hasCamera: true,
        availableCameraMediaTypes: []
      ) == [.newPost, .browseDrafts]
    )
    #expect(
      FAB.quickActions(
        hasCamera: true,
        availableCameraMediaTypes: [UTType.image.identifier]
      ) == [.newPost, .browseDrafts, .takePhoto]
    )
    #expect(
      FAB.quickActions(
        hasCamera: true,
        availableCameraMediaTypes: [UTType.movie.identifier]
      ) == [.newPost, .browseDrafts, .recordVideo]
    )
    #expect(
      FAB.quickActions(
        hasCamera: true,
        availableCameraMediaTypes: [UTType.image.identifier, UTType.movie.identifier]
      ) == [.newPost, .browseDrafts, .takePhoto, .recordVideo]
    )
  }
}
