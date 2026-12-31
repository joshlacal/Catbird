import Foundation
import SwiftUI

// MARK: - Device Management Capacity & Limit Notice

extension DeviceManagementViewModel {
  /// Inline notice displayed when approving a waiting device hits the account's active device cap.
  struct DeviceLimitNotice: Equatable, Sendable {
    let message: String

    init(deviceName: String) {
      self.message = String(
        localized:
          "You’ve reached the maximum number of encrypted chat devices on this account. Remove an older active or inactive device below to free a slot, then approve \(deviceName).",
        comment:
          "Inline notice in Devices when approving a waiting device hits the active device limit. The placeholder is the waiting device's name."
      )
    }
  }

  /// Count of approved devices occupying active slots on the encrypted chat server
  /// (both recently active and dormant/inactive approved devices).
  var activeDeviceCount: Int {
    devices.filter { $0.activityState == .active || $0.activityState == .dormant }.count
  }

  /// Section header text showing the account's current active device count.
  var activeDevicesSectionHeader: String {
    String(
      localized: "Active Devices · \(activeDeviceCount) Active",
      comment: "Section header above active devices showing how many active device slots are in use."
    )
  }

  /// Devices shown in the primary Active Devices section (excludes devices waiting for approval).
  var nonPendingDevices: [DeviceRowModel] {
    devices.filter { $0.activityState != .pendingApproval }
  }

  /// Devices waiting for approval from an active device.
  var pendingApprovalDevices: [DeviceRowModel] {
    devices.filter { $0.activityState == .pendingApproval }
  }

  /// Dismisses the inline device-limit notice.
  func dismissDeviceLimitNotice() {
    deviceLimitNotice = nil
  }

  /// Records a failed device approval using typed `DeviceApprovalFailure` classification.
  /// `DeviceLimitReached` surfaces an inline notice instead of a generic alert.
  func handleApprovalFailure(_ failure: DeviceApprovalFailure, for device: DeviceRowModel, rawError: Error? = nil) {
    if failure.isDeviceLimitReached {
      deviceLimitNotice = DeviceLimitNotice(deviceName: device.deviceName)
      approvalFailureMessage = nil
      deleteError = nil
    } else {
      deviceLimitNotice = nil
      failedAction = .approve
      approvalFailureMessage = failure.message
      deleteError =
        rawError
        ?? NSError(
          domain: "DeviceManagement",
          code: 7,
          userInfo: [NSLocalizedDescriptionKey: failure.message]
        )
    }
  }

  /// Plain-language message shown in the Devices action-failure alert.
  func actionAlertMessage(for error: Error) -> String {
    if failedAction == .approve {
      return approvalFailureMessage ?? DeviceApprovalFailure(error: error, deviceName: "this device").message
    }
    return UserFacingError.message(
      for: error,
      action: String(
        localized: "update your devices",
        comment: "Action phrase when removing or updating an MLS device fails"
      )
    )
      ?? String(
        localized: "Couldn’t update your devices. Try again.",
        comment: "Fallback error when updating MLS devices fails"
      )
  }
}

/// Dismissible warm-amber inline notice shown when device approval hits the active device cap.
struct DeviceLimitNoticeSection: View {
  let notice: DeviceManagementViewModel.DeviceLimitNotice
  let onDismiss: () -> Void

  var body: some View {
    Section {
      CatbirdNotice(
        tone: .warning,
        title: Text(
          String(
            localized: "Device Limit Reached",
            comment: "Inline notice title when approving a device hits the active device limit."
          )
        ),
        message: Text(notice.message),
        onDismiss: onDismiss
      )
      .accessibilityIdentifier("device-management-device-limit-banner")
      .catbirdNoticeRow()
    }
  }
}

/// Renders the grouped Active Devices section (with active device count header) and
/// the Waiting for Approval section for pending sibling devices.
struct DeviceManagementListSections: View {
  let viewModel: DeviceManagementViewModel

  var body: some View {
    if !viewModel.nonPendingDevices.isEmpty {
      Section {
        ForEach(viewModel.nonPendingDevices, id: \.deviceId) { device in
          deviceRow(for: device)
        }
      } header: {
        Text(viewModel.activeDevicesSectionHeader)
          .monospacedDigit()
          .accessibilityIdentifier("device-management-active-count-header")
      }
    }
    if !viewModel.pendingApprovalDevices.isEmpty {
      Section {
        ForEach(viewModel.pendingApprovalDevices, id: \.deviceId) { device in
          deviceRow(for: device)
        }
      } header: {
        Text(
          String(
            localized: "Waiting for Approval",
            comment: "Section header for devices awaiting approval in Devices settings."
          )
        )
        .accessibilityIdentifier("device-management-pending-header")
      }
    }
  }

  private func deviceRow(for device: DeviceRowModel) -> some View {
    DeviceRow(
      device: device,
      isCurrentDevice: device.isCurrentDevice(currentDeviceId: viewModel.currentDeviceId),
      onApprove: device.activityState == .pendingApproval
        && !device.isCurrentDevice(currentDeviceId: viewModel.currentDeviceId)
        ? {
          Task {
            await viewModel.approveDevice(device)
          }
        }
        : nil,
      onConfirm: device.trustState.canConfirm
        ? {
          Task {
            await viewModel.approveDevice(device)
          }
        }
        : nil,
      onDelete: {
        guard device.canRevoke(currentDeviceId: viewModel.currentDeviceId) else { return }
        viewModel.deviceToDelete = device
        viewModel.showDeleteConfirmation = true
      }
    )
  }
}
