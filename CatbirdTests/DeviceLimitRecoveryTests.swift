import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Device limit recovery across approval surfaces")
struct DeviceLimitRecoveryTests {
  private static let deviceLimitError = MlsError.InvalidState(message: "Invalid state: DeviceLimitReached")
  private static let currentDeviceID = "11111111-1111-4111-8111-111111111111"
  private static let waitingDeviceID = "22222222-2222-4222-8222-222222222222"

  private static var waitingPeer: DeviceApprovalPeer {
    DeviceApprovalPeer(
      deviceId: waitingDeviceID,
      displayName: "iPad Air",
      name: "iPad Air",
      addedAt: Date(),
      lastActiveAt: nil
    )
  }

  @MainActor
  private static func makeTestAppState() async -> AppState {
    let did = "did:plc:devicelimit\(UUID().uuidString.prefix(8).lowercased())"
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: did, client: client)
  }

  // MARK: - DeviceApprovalModel

  @MainActor
  @Test("DeviceApprovalModel classifies DeviceLimitReached without misdirecting to remove waiting device")
  func deviceApprovalModelLimitReached() async {
    let appState = await Self.makeTestAppState()
    let model = DeviceApprovalModel()
    model.customApproverForTesting = { _ in
      throw Self.deviceLimitError
    }

    await model.approve(Self.waitingPeer, appState: appState)

    #expect(model.failure?.reason == .deviceLimitReached)
    #expect(model.failure?.isDeviceLimitReached == true)
    #expect(model.failure?.message.contains("maximum number of encrypted chat devices") == true)
    #expect(model.failure?.message.contains("remove it in Devices") == false)
    #expect(model.failure?.detail == "Invalid state: DeviceLimitReached")
  }

  // MARK: - ChatCheckupModel

  @MainActor
  @Test("ChatCheckupModel flags DeviceLimitReached and resets on subsequent non-limit failure")
  func chatCheckupModelLimitReached() async {
    let appState = await Self.makeTestAppState()
    let model = ChatCheckupModel()
    model.customApproverForTesting = { _ in
      throw Self.deviceLimitError
    }

    await model.approve(Self.waitingPeer, appState: appState)

    #expect(model.actionFailureIsDeviceLimit == true)
    #expect(model.actionFailure?.contains("maximum number of encrypted chat devices") == true)
    #expect(model.actionFailure?.contains("remove it in Devices") == false)

    model.customApproverForTesting = { _ in
      throw URLError(.notConnectedToInternet)
    }

    await model.approve(Self.waitingPeer, appState: appState)

    #expect(model.actionFailureIsDeviceLimit == false)
    #expect(model.actionFailure?.contains("Check your connection") == true)
  }

  // MARK: - DeviceManagementViewModel

  @MainActor
  @Test("DeviceManagementViewModel counts active and dormant devices and separates pending devices")
  func deviceManagementCapacityStatus() {
    let now = Date()
    let viewModel = DeviceManagementViewModel()
    viewModel.currentDeviceId = Self.currentDeviceID
    viewModel.devices = [
      DeviceRowModel(
        deviceId: Self.currentDeviceID,
        deviceName: "iPhone 16 Pro",
        activityState: .active,
        currentDeviceId: Self.currentDeviceID,
        now: now
      ),
      DeviceRowModel(
        deviceId: "aaaa1111-1111-4111-8111-111111111111",
        deviceName: "MacBook Pro",
        activityState: .active,
        currentDeviceId: Self.currentDeviceID,
        now: now
      ),
      DeviceRowModel(
        deviceId: "aaaa2222-1111-4111-8111-111111111111",
        deviceName: "iPad mini",
        activityState: .dormant,
        currentDeviceId: Self.currentDeviceID,
        now: now
      ),
      DeviceRowModel(
        deviceId: "aaaa3333-1111-4111-8111-111111111111",
        deviceName: "Work iPhone",
        activityState: .dormant,
        currentDeviceId: Self.currentDeviceID,
        now: now
      ),
      DeviceRowModel(
        deviceId: "aaaa4444-1111-4111-8111-111111111111",
        deviceName: "Old iPhone 13",
        activityState: .dormant,
        currentDeviceId: Self.currentDeviceID,
        now: now
      ),
      DeviceRowModel(
        deviceId: Self.waitingDeviceID,
        deviceName: "iPad Air",
        activityState: .pendingApproval,
        currentDeviceId: Self.currentDeviceID,
        now: now
      ),
      DeviceRowModel(
        deviceId: "aaaa5555-1111-4111-8111-111111111111",
        deviceName: "Revoked Phone",
        activityState: .revoked,
        currentDeviceId: Self.currentDeviceID,
        now: now
      )
    ]

    #expect(viewModel.activeDeviceCount == 5)
    #expect(viewModel.activeDevicesSectionHeader == "Active Devices · 5 Active")
    #expect(viewModel.pendingApprovalDevices.map(\.deviceId) == [Self.waitingDeviceID])
    #expect(!viewModel.nonPendingDevices.contains { $0.deviceId == Self.waitingDeviceID })
  }

  @MainActor
  @Test("DeviceManagementViewModel surfaces inline notice on DeviceLimitReached and clears on dismiss or revoke")
  func deviceManagementLimitNoticeFlow() async {
    let now = Date()
    let viewModel = DeviceManagementViewModel()
    viewModel.currentDeviceId = Self.currentDeviceID
    let olderSibling = DeviceRowModel(
      deviceId: "aaaa4444-1111-4111-8111-111111111111",
      deviceName: "Old iPhone 13",
      activityState: .dormant,
      currentDeviceId: Self.currentDeviceID,
      now: now
    )
    let waitingDevice = DeviceRowModel(
      deviceId: Self.waitingDeviceID,
      deviceName: "iPad Air",
      activityState: .pendingApproval,
      currentDeviceId: Self.currentDeviceID,
      now: now
    )
    viewModel.devices = [olderSibling, waitingDevice]
    viewModel.customApproverForTesting = { _ in
      throw Self.deviceLimitError
    }

    await viewModel.approveDevice(waitingDevice)

    #expect(viewModel.deviceLimitNotice != nil)
    #expect(viewModel.deviceLimitNotice?.message.contains("iPad Air") == true)
    #expect(viewModel.deviceLimitNotice?.message.contains("older active or inactive device") == true)
    #expect(viewModel.deleteError == nil)

    viewModel.dismissDeviceLimitNotice()
    #expect(viewModel.deviceLimitNotice == nil)

    // Re-trigger and confirm removing a sibling clears the inline notice.
    await viewModel.approveDevice(waitingDevice)
    #expect(viewModel.deviceLimitNotice != nil)

    viewModel.customRevokerForTesting = { _ in nil }
    await viewModel.deleteDevice(olderSibling)
    #expect(viewModel.deviceLimitNotice == nil)
  }

  @MainActor
  @Test("DeviceManagementViewModel routes non-limit approval errors through DeviceApprovalFailure")
  func deviceManagementNonLimitApprovalFailure() async {
    let viewModel = DeviceManagementViewModel()
    let waitingDevice = DeviceRowModel(
      deviceId: Self.waitingDeviceID,
      deviceName: "iPad Air",
      activityState: .pendingApproval,
      currentDeviceId: Self.currentDeviceID
    )
    let mismatchError = MlsError.Cryptography(
      message: "target device 22222222-2222-4222-8222-222222222222 signaturePublicKey mismatch between mls-ds and PDS"
    )
    viewModel.customApproverForTesting = { _ in
      throw mismatchError
    }

    await viewModel.approveDevice(waitingDevice)

    #expect(viewModel.deviceLimitNotice == nil)
    #expect(viewModel.failedAction == .approve)
    #expect(viewModel.deleteError != nil)
    let alertMessage = viewModel.actionAlertMessage(for: mismatchError)
    #expect(alertMessage.contains("isn’t safe"))
    #expect(!alertMessage.contains("Couldn’t update your devices"))
  }

  // MARK: - SignOutPreflightCoordinator

  @Test("SignOutPreflightCoordinator builds Review Devices alert on DeviceLimitReached")
  func signOutPreflightLimitAlert() {
    let alert = SignOutPreflightCoordinator.approvalFailureAlert(
      for: Self.deviceLimitError,
      deviceName: "iPad Air"
    )

    #expect(alert.title == "Device Limit Reached")
    #expect(alert.offersDeviceReview == true)
    #expect(alert.message.contains("maximum number of encrypted chat devices"))
    #expect(alert.message.contains("You’re still signed in."))
    #expect(!alert.message.contains("remove it in Devices"))
  }

  @Test("SignOutPreflightCoordinator keeps standard alert without Review Devices on other errors")
  func signOutPreflightOtherAlert() {
    let alert = SignOutPreflightCoordinator.approvalFailureAlert(
      for: URLError(.notConnectedToInternet),
      deviceName: "iPad Air"
    )

    #expect(alert.title == "Couldn’t Approve Device")
    #expect(alert.offersDeviceReview == false)
    #expect(alert.message.contains("Check your connection"))
    #expect(alert.message.contains("You’re still signed in."))
  }

  @MainActor
  @Test("SignOutPreflightCoordinator.approveThenSignOut surfaces DeviceLimitReached alert and keeps user signed in")
  func signOutPreflightApproveThenSignOutLimit() async {
    let appState = await Self.makeTestAppState()
    let coordinator = SignOutPreflightCoordinator()
    coordinator.customApproverForTesting = { _ in
      throw Self.deviceLimitError
    }

    coordinator.approveThenSignOut(Self.waitingPeer, using: appState)
    for _ in 0..<20 where coordinator.isApproving {
      try? await Task.sleep(for: .milliseconds(10))
    }

    #expect(!coordinator.isApproving)
    #expect(!coordinator.isSigningOut)
    #expect(coordinator.alert?.title == "Device Limit Reached")
    #expect(coordinator.alert?.offersDeviceReview == true)
    #expect(coordinator.alert?.message.contains("You’re still signed in.") == true)
  }
}
