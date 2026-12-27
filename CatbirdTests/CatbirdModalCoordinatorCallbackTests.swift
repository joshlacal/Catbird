#if DEBUG && os(iOS)
  import Testing
  import UIKit
  import UniformTypeIdentifiers
  @testable import Catbird

  @Suite("CatbirdModalCoordinator callbacks", .serialized)
  @MainActor
  struct CatbirdModalCoordinatorCallbackTests {
    @Test func attachingOnModalBlockedChangeEmitsCurrentBlockedState() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      harness.coordinator.presentDrafts { _ in }
      await harness.waitUntil {
        harness.coordinator.activeDraftsController?.presentingViewController != nil
      }
      #expect(harness.coordinator.isBlockedByOtherModal)

      var blockedEvents: [Bool] = []
      harness.coordinator.onModalBlockedChange = { blockedEvents.append($0) }
      #expect(blockedEvents == [true])

      await harness.dismissAllPresented()
      await harness.waitUntil { !harness.coordinator.isBlockedByOtherModal }
      #expect(blockedEvents == [true, false])
    }

    @Test func dismissingFallbackCameraNotifiesModalBlockedCleared() async throws {
      let harness = try await ModalCoordinatorTestHarness.make()
      defer { harness.cleanup() }

      harness.coordinator.cameraCapabilities = CameraCaptureCapabilities(
        isCameraSourceAvailable: { true },
        availableCameraMediaTypes: { [UTType.image.identifier] },
        isCameraDeviceAvailable: { _ in true },
        availableCaptureModes: { _ in [.photo] }
      )

      var blockedEvents: [Bool] = []
      harness.coordinator.onModalBlockedChange = { blockedEvents.append($0) }
      harness.coordinator.presentCamera(mode: .photo) { _ in }
      await harness.waitUntil {
        harness.coordinator.activeCameraController?.presentingViewController != nil
      }
      #expect(harness.coordinator.activeCameraController is CatbirdModalContainerController)
      #expect(blockedEvents == [true])

      await harness.dismissAllPresented()
      await harness.waitUntil { !harness.coordinator.isBlockedByOtherModal }
      #expect(harness.coordinator.activeCameraController == nil)
      #expect(blockedEvents == [true, false])
    }
  }
#endif
