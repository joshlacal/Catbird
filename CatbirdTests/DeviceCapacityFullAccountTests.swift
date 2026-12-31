import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

#if os(iOS)
  import SwiftUI
  import UIKit
#endif

// MARK: - Simulated Full-Account Device Store

@MainActor
private final class FullAccountDeviceStore {
  static let currentDeviceID = "11111111-1111-4111-8111-111111111111"
  static let waitingDeviceID = "22222222-2222-4222-8222-222222222222"
  static let oldestSiblingID = "aaaa4444-1111-4111-8111-111111111111"

  let maxActiveDevices: Int
  private(set) var devices: [DeviceRowModel]
  private(set) var approvedDeviceIDs: [String] = []
  private(set) var revokedDeviceIDs: [String] = []

  init(maxActiveDevices: Int = 5, now: Date = Date()) {
    self.maxActiveDevices = maxActiveDevices
    self.devices = [
      Self.makeRow(id: Self.currentDeviceID, name: "iPhone 16 Pro", state: .active, now: now),
      Self.makeRow(id: "aaaa1111-1111-4111-8111-111111111111", name: "MacBook Pro", state: .active, now: now),
      Self.makeRow(id: "aaaa2222-1111-4111-8111-111111111111", name: "iPad mini", state: .dormant, now: now),
      Self.makeRow(id: "aaaa3333-1111-4111-8111-111111111111", name: "Work iPhone", state: .dormant, now: now),
      Self.makeRow(id: Self.oldestSiblingID, name: "Old iPhone 13", state: .dormant, now: now),
      Self.makeRow(id: Self.waitingDeviceID, name: "iPad Air", state: .pendingApproval, now: now)
    ]
  }

  var waitingPeer: DeviceApprovalPeer {
    DeviceApprovalPeer(
      deviceId: Self.waitingDeviceID,
      displayName: "iPad Air",
      name: "iPad Air",
      addedAt: Date(),
      lastActiveAt: nil
    )
  }

  var oldestSibling: DeviceRowModel {
    devices.first { $0.deviceId == Self.oldestSiblingID }!
  }

  var waitingDevice: DeviceRowModel {
    devices.first { $0.deviceId == Self.waitingDeviceID }!
  }

  var activeDeviceCount: Int {
    devices.filter { $0.activityState == .active || $0.activityState == .dormant }.count
  }

  var pendingDeviceIDs: [String] {
    devices.filter { $0.activityState == .pendingApproval }.map(\.deviceId)
  }

  func approve(deviceId: String) throws {
    if activeDeviceCount >= maxActiveDevices {
      throw MlsError.InvalidState(message: "Invalid state: DeviceLimitReached")
    }
    guard let idx = devices.firstIndex(where: { $0.deviceId == deviceId }) else { return }
    let existing = devices[idx]
    devices[idx] = Self.makeRow(id: existing.deviceId, name: existing.deviceName, state: .active, now: Date())
    approvedDeviceIDs.append(deviceId)
  }

  func revoke(deviceId: String) -> AppState.PendingMLSDeviceRevocationReceipt? {
    devices.removeAll { $0.deviceId == deviceId }
    revokedDeviceIDs.append(deviceId)
    return nil
  }

  func makeManagementViewModel() -> DeviceManagementViewModel {
    let viewModel = DeviceManagementViewModel()
    viewModel.currentDeviceId = Self.currentDeviceID
    viewModel.devices = devices
    viewModel.customApproverForTesting = { [weak self, weak viewModel] targetID in
      guard let self else { return }
      try self.approve(deviceId: targetID)
      viewModel?.devices = self.devices
    }
    viewModel.customRevokerForTesting = { [weak self] targetID in
      self?.revoke(deviceId: targetID)
    }
    return viewModel
  }

  private static func makeRow(
    id: String,
    name: String,
    state: MLSDeviceActivityState,
    now: Date
  ) -> DeviceRowModel {
    DeviceRowModel(
      deviceId: id,
      deviceName: name,
      activityState: state,
      currentDeviceId: Self.currentDeviceID,
      now: now
    )
  }
}

// MARK: - Full-Account Device Capacity & Retry Tests

@Suite("Full-account device capacity recovery", .serialized)
struct DeviceCapacityFullAccountTests {
  @MainActor
  private static func makeTestAppState() async -> AppState {
    let did = "did:plc:capacity\(UUID().uuidString.prefix(8).lowercased())"
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: did, client: client)
  }

  @MainActor
  @Test("Full account hits limit in DeviceApprovalModel, opens Manage Devices, revokes sibling, and retries approval")
  func deviceApprovalFullAccountManageDevicesAndRetry() async {
    let appState = await Self.makeTestAppState()
    let store = FullAccountDeviceStore(maxActiveDevices: 5)
    let peer = store.waitingPeer
    let approvalModel = DeviceApprovalModel(
      initialState: .approved(waiting: [peer], otherApprovedCount: 4)
    )
    approvalModel.customApproverForTesting = { targetID in
      try store.approve(deviceId: targetID)
    }

    // 1. Account is at capacity: approval fails with typed DeviceLimitReached.
    await approvalModel.approve(peer, appState: appState)
    #expect(approvalModel.failure?.reason == .deviceLimitReached)
    #expect(approvalModel.failure?.isDeviceLimitReached == true)
    #expect(approvalModel.presentedSheet == nil)
    #expect(store.approvedDeviceIDs.isEmpty)

    // 2. Follow the Review Devices / Manage Devices link from the failure CTA.
    #expect(DeviceApprovalCard.label(for: .reviewDevices) == "Review Devices")
    approvalModel.presentedSheet = .devices
    #expect(approvalModel.presentedSheet == .devices)

    // 3. In Device Management, confirm full capacity and remove an older device to free a slot.
    let managementVM = store.makeManagementViewModel()
    #expect(managementVM.activeDeviceCount == 5)
    #expect(managementVM.activeDevicesSectionHeader == "Active Devices · 5 Active")
    await managementVM.deleteDevice(store.oldestSibling)
    #expect(managementVM.activeDeviceCount == 4)
    #expect(managementVM.activeDevicesSectionHeader == "Active Devices · 4 Active")
    #expect(store.revokedDeviceIDs == [FullAccountDeviceStore.oldestSiblingID])

    // 4. Return from Devices and retry approval: succeeds and clears failure state.
    approvalModel.presentedSheet = nil
    await approvalModel.approve(peer, appState: appState)
    #expect(approvalModel.failure == nil)
    #expect(store.approvedDeviceIDs == [FullAccountDeviceStore.waitingDeviceID])
    #expect(store.activeDeviceCount == 5)
    #expect(store.pendingDeviceIDs.isEmpty)
  }

  @MainActor
  @Test("Full account hits limit in DeviceManagementViewModel, revokes older sibling, and retries approval in place")
  func deviceManagementFullAccountRevokeAndRetry() async {
    let store = FullAccountDeviceStore(maxActiveDevices: 5)
    let viewModel = store.makeManagementViewModel()
    let waiting = store.waitingDevice
    let olderSibling = store.oldestSibling

    // 1. Full account shows 5 active devices and surfaces inline limit notice on approve.
    #expect(viewModel.activeDeviceCount == 5)
    #expect(viewModel.activeDevicesSectionHeader == "Active Devices · 5 Active")
    await viewModel.approveDevice(waiting)
    #expect(viewModel.deviceLimitNotice != nil)
    #expect(viewModel.deviceLimitNotice?.message.contains("iPad Air") == true)
    #expect(viewModel.deleteError == nil)
    #expect(store.approvedDeviceIDs.isEmpty)

    // 2. Removing an older dormant device frees a slot and clears the inline notice.
    await viewModel.deleteDevice(olderSibling)
    #expect(viewModel.deviceLimitNotice == nil)
    #expect(viewModel.deleteError == nil)
    #expect(viewModel.activeDeviceCount == 4)
    #expect(viewModel.activeDevicesSectionHeader == "Active Devices · 4 Active")

    // 3. Retrying approval now succeeds and promotes the waiting device to active.
    await viewModel.approveDevice(waiting)
    #expect(viewModel.deviceLimitNotice == nil)
    #expect(viewModel.approvalFailureMessage == nil)
    #expect(viewModel.deleteError == nil)
    #expect(store.approvedDeviceIDs == [FullAccountDeviceStore.waitingDeviceID])
    #expect(viewModel.activeDeviceCount == 5)
    #expect(viewModel.activeDevicesSectionHeader == "Active Devices · 5 Active")
    #expect(viewModel.pendingApprovalDevices.isEmpty)
  }

  @MainActor
  @Test("Full account hits limit in ChatCheckupModel, frees slot in Devices, and retries approval")
  func chatCheckupFullAccountFreeSlotAndRetry() async {
    let appState = await Self.makeTestAppState()
    let store = FullAccountDeviceStore(maxActiveDevices: 5)
    let peer = store.waitingPeer
    let checkupModel = ChatCheckupModel()
    checkupModel.customApproverForTesting = { targetID in
      try store.approve(deviceId: targetID)
    }

    // 1. Approval hits capacity limit and enables the inline Review Devices link.
    await checkupModel.approve(peer, appState: appState)
    #expect(checkupModel.actionFailureIsDeviceLimit == true)
    #expect(checkupModel.actionFailure?.contains("maximum number of encrypted chat devices") == true)
    #expect(store.approvedDeviceIDs.isEmpty)

    // 2. User opens Devices and removes an older sibling to free a slot.
    let managementVM = store.makeManagementViewModel()
    await managementVM.deleteDevice(store.oldestSibling)
    #expect(store.activeDeviceCount == 4)

    // 3. Retrying approval in Chat Checkup succeeds and clears the failure banner.
    await checkupModel.approve(peer, appState: appState)
    #expect(checkupModel.actionFailure == nil)
    #expect(checkupModel.actionFailureIsDeviceLimit == false)
    #expect(store.approvedDeviceIDs == [FullAccountDeviceStore.waitingDeviceID])
    #expect(store.activeDeviceCount == 5)
  }

  @MainActor
  @Test("Full account hits limit in SignOutPreflightCoordinator, opens Review Devices, frees slot, and retries")
  func signOutPreflightFullAccountReviewDevicesAndRetry() async {
    let appState = await Self.makeTestAppState()
    let store = FullAccountDeviceStore(maxActiveDevices: 5)
    let peer = store.waitingPeer
    let coordinator = SignOutPreflightCoordinator()
    coordinator.customApproverForTesting = { targetID in
      try store.approve(deviceId: targetID)
    }

    // 1. Approving before sign-out hits capacity limit and offers Review Devices.
    coordinator.approveThenSignOut(peer, using: appState)
    for _ in 0..<20 where coordinator.isApproving {
      try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(coordinator.alert?.title == "Device Limit Reached")
    #expect(coordinator.alert?.offersDeviceReview == true)
    #expect(!coordinator.isSigningOut)

    // 2. Follow Review Devices link, remove older sibling, and dismiss Devices.
    coordinator.alert = nil
    coordinator.isShowingDevices = true
    let managementVM = store.makeManagementViewModel()
    await managementVM.deleteDevice(store.oldestSibling)
    coordinator.isShowingDevices = false
    #expect(store.activeDeviceCount == 4)

    // 3. Retry approval: succeeds without surfacing an alert.
    coordinator.approveThenSignOut(peer, using: appState)
    for _ in 0..<20 where coordinator.isApproving {
      try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(coordinator.alert == nil)
    #expect(store.approvedDeviceIDs == [FullAccountDeviceStore.waitingDeviceID])
    #expect(store.activeDeviceCount == 5)
  }

  #if os(iOS)
    @MainActor
    @Test("SignOutPreflightModifier presents Review Devices alert action on full-account DeviceLimitReached")
    func signOutPreflightAlertPresentsReviewDevicesLink() async throws {
      let appState = await Self.makeTestAppState()
      let store = FullAccountDeviceStore(maxActiveDevices: 5)
      let coordinator = SignOutPreflightCoordinator()
      coordinator.customApproverForTesting = { targetID in
        try store.approve(deviceId: targetID)
      }

      let view = Color.clear
        .signOutPreflight(coordinator: coordinator, appState: appState)
        .environment(appState)
      let host = UIHostingController(rootView: view)
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = host
      window.isHidden = false
      defer { window.isHidden = true }
      host.view.layoutIfNeeded()

      coordinator.approveThenSignOut(store.waitingPeer, using: appState)

      var alert: UIAlertController?
      let deadline = Date().addingTimeInterval(10)
      while alert == nil && Date() < deadline {
        try await Task.sleep(for: .milliseconds(50))
        alert = host.presentedViewController as? UIAlertController
      }

      let presented = try #require(alert)
      #expect(presented.title == "Device Limit Reached")
      let titles = presented.actions.compactMap(\.title)
      #expect(titles.contains("Review Devices"), "\(titles)")
      #expect(titles.contains("OK"), "\(titles)")
    }
  #endif
}
