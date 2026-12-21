import SwiftUI

// MARK: - Device Row

/// One of the account's devices on the Devices screen.
struct DeviceRow: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let device: DeviceRowModel
  let isCurrentDevice: Bool
  /// Approves a device that waits for approval on the chat server.
  var onApprove: (() -> Void)?
  /// Confirms, on this device, a sibling that is already active on the account.
  var onConfirm: (() -> Void)?
  let onDelete: () -> Void

  private var trustState: DeviceTrustState { device.trustState }

  private var canRemove: Bool {
    !isCurrentDevice && device.activityState != .revoked
  }

  /// The primary action shown as a button; Remove then moves into the row's menu.
  private var primaryAction: PrimaryAction? {
    if let onApprove {
      return PrimaryAction(
        title: "Approve", identifier: "device-approve-\(device.deviceId)", perform: onApprove)
    }
    if let onConfirm {
      return PrimaryAction(
        title: "Confirm", identifier: "device-confirm-\(device.deviceId)", perform: onConfirm)
    }
    return nil
  }

  private struct PrimaryAction {
    let title: String
    let identifier: String
    let perform: () -> Void
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack {
        VStack(alignment: .leading, spacing: Space.xs) {
          badges
          Text(verbatim: activityCaption)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
          if isCurrentDevice {
            Text("To remove this device, sign out from Account.")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
        }
        Spacer()
        actions
      }
    }
    .padding(.vertical, Space.xs)
    .swipeActions(edge: .trailing) { swipeButtons }
    .contextMenu { contextMenuButtons }
  }

  // MARK: - Content

  private var badges: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.sm) {
        Text(device.deviceName)
          .appFont(AppTextRole.headline)
          .lineLimit(2)
        if isCurrentDevice {
          CatbirdBadge("This Device", tone: .accent)
            .accessibilityIdentifier("device-this-device-badge")
        }
      }
      // Status and trust badges get their own line, and stack when they do not fit side by side.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) { statusBadges }
        VStack(alignment: .leading, spacing: Space.xs) { statusBadges }
      }
    }
  }

  @ViewBuilder
  private var statusBadges: some View {
    CatbirdBadge(Text(device.activityState.badgeTitle), tone: device.activityState.badgeTone)
      .accessibilityIdentifier("device-status-badge-\(device.activityState.rawValue)")
    // A witness-only row already says what is wrong in its status badge.
    if let title = trustState.badgeTitle, device.activityState != .witnessOnly {
      CatbirdBadge(Text(title), tone: trustState.badgeTone)
        .accessibilityIdentifier(trustState.accessibilityIdentifier)
    }
  }

  private var activityCaption: String {
    if isCurrentDevice {
      return String(localized: "Active now", comment: "Activity caption for the device in use.")
    }
    return device.activityState.unknownActivityCaption ?? Self.lastSeenCaption(device.lastSeenAt)
  }

  @ViewBuilder
  private var actions: some View {
    HStack(spacing: Space.xs) {
      if let primaryAction {
        Button(primaryAction.title) { primaryAction.perform() }
          .buttonStyle(.catbird(.primary, size: .sm))
          .accessibilityIdentifier(primaryAction.identifier)
      }
      if canRemove {
        if primaryAction != nil {
          moreMenu
        } else {
          Button("Remove", role: .destructive) { onDelete() }
            .buttonStyle(.catbird(.tonal, size: .sm))
            .frame(minHeight: ControlHeight.minHitTarget)
            .accessibilityLabel(
              Text("Remove \(device.deviceName)", comment: "Accessibility label for per-row device remove button")
            )
            .accessibilityIdentifier("device-remove-\(device.deviceId)")
        }
      }
    }
  }

  private var moreMenu: some View {
    Menu {
      Button(role: .destructive) {
        onDelete()
      } label: {
        Label("Remove Device", systemImage: "trash")
      }
      Button {
        copyDeviceID()
      } label: {
        Label("Copy Device ID", systemImage: "doc.on.doc")
      }
    } label: {
      Image(systemName: "ellipsis.circle")
        .foregroundStyle(catbirdTheme.text(.secondary))
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(
      Text("More actions for \(device.deviceName)", comment: "Accessibility label for per-row device actions menu")
    )
    .accessibilityIdentifier("device-actions-\(device.deviceId)")
  }

  @ViewBuilder
  private var swipeButtons: some View {
    if let onApprove {
      Button {
        onApprove()
      } label: {
        Label("Approve", systemImage: "checkmark.shield")
      }
      .tint(catbirdTheme.semantic(.success))
    } else if let onConfirm {
      Button {
        onConfirm()
      } label: {
        Label("Confirm", systemImage: "checkmark.shield")
      }
      .tint(catbirdTheme.semantic(.success))
    }
    if canRemove {
      Button(role: .destructive) {
        onDelete()
      } label: {
        Label("Remove", systemImage: "trash")
      }
    }
  }

  @ViewBuilder
  private var contextMenuButtons: some View {
    if let onApprove {
      Button {
        onApprove()
      } label: {
        Label("Approve Device", systemImage: "checkmark.shield")
      }
    } else if let onConfirm {
      Button {
        onConfirm()
      } label: {
        Label("Confirm Device", systemImage: "checkmark.shield")
      }
    }
    if canRemove {
      Button(role: .destructive) {
        onDelete()
      } label: {
        Label("Remove Device", systemImage: "trash")
      }
    }
    Button {
      copyDeviceID()
    } label: {
      Label("Copy Device ID", systemImage: "doc.on.doc")
    }
  }

  // MARK: - Helpers

  private func copyDeviceID() {
    PlatformPasteboard.copy(device.deviceId)
  }

  static func lastSeenCaption(_ date: Date, now: Date = Date()) -> String {
    let components = Calendar.current.dateComponents([.day, .hour, .minute], from: date, to: now)
    if let days = components.day, days > 0 {
      return String(
        localized: "Last seen \(days) days ago",
        comment: "Relative timestamp showing how many days ago a device was last active."
      )
    } else if let hours = components.hour, hours > 0 {
      return String(
        localized: "Last seen \(hours) hours ago",
        comment: "Relative timestamp showing how many hours ago a device was last active."
      )
    } else if let minutes = components.minute, minutes > 0 {
      return String(
        localized: "Last seen \(minutes) minutes ago",
        comment: "Relative timestamp showing how many minutes ago a device was last active."
      )
    }
    return String(
      localized: "Last seen just now", comment: "Relative timestamp showing a device was active moments ago.")
  }
}

// MARK: - Pasteboard

private enum PlatformPasteboard {
  static func copy(_ string: String) {
    #if os(iOS)
      UIPasteboard.general.string = string
    #elseif os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(string, forType: .string)
    #endif
  }
}
