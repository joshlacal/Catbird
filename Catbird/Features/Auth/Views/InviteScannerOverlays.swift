//
//  InviteScannerOverlays.swift
//  Catbird
//
//  Floating viewfinder control dock, fallback views, and manual handle entry sheet
//  for InviteScannerView.
//

import PhotosUI
import SwiftUI

// MARK: - InviteScannerControlDock

/// Floating bottom control dock offering torch toggle, photo-library QR import, and handle entry.
struct InviteScannerControlDock: View {
  let isTorchOn: Bool
  let isTorchAvailable: Bool
  @Binding var selectedPhotoItem: PhotosPickerItem?
  let onToggleTorch: () -> Void
  let onOpenManualEntry: () -> Void

  var body: some View {
    HStack(spacing: Space.md) {
      Button(action: onToggleTorch) {
        dockItemLabel(
          systemImage: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill",
          title: String(
            localized: "Torch",
            comment: "Scanner control button toggling the camera flashlight."
          )
        )
      }
      .buttonStyle(.plain)
      .disabled(!isTorchAvailable)
      .accessibilityLabel(
        Text("Flashlight", comment: "VoiceOver label for the QR scanner torch toggle.")
      )
      .accessibilityValue(
        Text(
          isTorchOn ? "On" : "Off",
          comment: "VoiceOver state value for the QR scanner flashlight."
        )
      )

      PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
        dockItemLabel(
          systemImage: "photo.on.rectangle.angled",
          title: String(
            localized: "Photos",
            comment: "Scanner control button importing a QR code from Photos."
          )
        )
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Import QR from Photos",
          comment: "VoiceOver label for importing a QR code from the photo library."
        )
      )

      Button(action: onOpenManualEntry) {
        dockItemLabel(
          systemImage: "at",
          title: String(
            localized: "Handle",
            comment: "Scanner control button opening manual Bluesky handle entry."
          )
        )
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Enter Handle",
          comment: "VoiceOver label for opening manual handle entry from the scanner."
        )
      )
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
    .background(CatbirdScrim.statusBackdrop, in: Radius.xl.shape)
  }

  private func dockItemLabel(systemImage: String, title: String) -> some View {
    VStack(spacing: Space.xs) {
      Image(systemName: systemImage)
        .catbirdSymbol(.toolbar, weight: .medium)
        .foregroundStyle(CatbirdScrim.inkPrimary)

      Text(title)
        .appFont(AppTextRole.caption.weight(.medium))
        .foregroundStyle(CatbirdScrim.inkSecondary)
        .lineLimit(1)
    }
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
  }
}

// MARK: - InviteScannerPermissionDeniedView

/// Fallback screen when camera permission is denied or restricted.
struct InviteScannerPermissionDeniedView: View {
  @Binding var selectedPhotoItem: PhotosPickerItem?
  let onOpenSettings: () -> Void
  let onOpenManualEntry: () -> Void

  var body: some View {
    VStack(spacing: Space.xl) {
      Spacer()

      Image(systemName: "camera.badge.ellipsis")
        .catbirdSymbol(.hero, weight: .regular)
        .foregroundStyle(CatbirdScrim.inkSecondary)

      VStack(spacing: Space.sm) {
        Text("Camera Access Needed")
          .appFont(AppTextRole.title2.weight(.bold))
          .foregroundStyle(CatbirdScrim.inkPrimary)

        Text("Turn on camera access for Catbird in Settings to scan Bluesky profile QR codes.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(CatbirdScrim.inkSecondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.x3l)
      }

      Spacer()

      VStack(spacing: Space.md) {
        Button(action: onOpenSettings) {
          Text("Open Settings")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
          HStack(spacing: Space.sm) {
            Image(systemName: "photo.on.rectangle.angled")
            Text("Choose Photo")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

        Button("Enter Handle Manually", action: onOpenManualEntry)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(CatbirdScrim.inkSecondary)
          .frame(minHeight: ControlHeight.minHitTarget)
          .padding(.top, Space.xs)
      }
      .padding(.horizontal, Space.xxl)
      .padding(.bottom, Space.xxl)
    }
  }
}

// MARK: - InviteScannerUnavailableView

/// Fallback screen when live QR scanning is unavailable on the current device.
struct InviteScannerUnavailableView: View {
  @Binding var selectedPhotoItem: PhotosPickerItem?
  let onOpenManualEntry: () -> Void

  var body: some View {
    VStack(spacing: Space.xl) {
      Spacer()

      Image(systemName: "qrcode.viewfinder")
        .catbirdSymbol(.hero, weight: .regular)
        .foregroundStyle(CatbirdScrim.inkSecondary)

      VStack(spacing: Space.sm) {
        Text("QR Scanning Unavailable")
          .appFont(AppTextRole.title2.weight(.bold))
          .foregroundStyle(CatbirdScrim.inkPrimary)

        Text(
          "QR code scanning isn’t available on this device. You can import a photo or enter a handle instead."
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(CatbirdScrim.inkSecondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, Space.x3l)
      }

      Spacer()

      VStack(spacing: Space.md) {
        Button(action: onOpenManualEntry) {
          Text("Enter Handle Manually")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
          HStack(spacing: Space.sm) {
            Image(systemName: "photo.on.rectangle.angled")
            Text("Choose Photo")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      }
      .padding(.horizontal, Space.xxl)
      .padding(.bottom, Space.xxl)
    }
  }
}

// MARK: - InviteManualHandleSheet

/// Sheet allowing direct Bluesky handle entry from the QR scanner.
struct InviteManualHandleSheet: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Binding var manualHandleInput: String
  let onCancel: () -> Void
  let onSubmit: () -> Void

  var body: some View {
    NavigationStack {
      VStack(spacing: Space.xl) {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text("Bluesky Handle", comment: "Field label for manually entering a Bluesky handle.")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.secondary))

          manualHandleField
        }
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.xl)

        Spacer()

        Button(action: onSubmit) {
          Text("Go to Profile")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .disabled(manualHandleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .padding(.horizontal, Space.xl)
        .padding(.bottom, Space.xxl)
      }
      .background(catbirdTheme.surface(.grouped))
      .navigationTitle("Enter Handle")
      .modifier(ScannerInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", action: onCancel)
        }
      }
    }
    .catbirdSheetChrome(usesGroupedBackground: true)
  }

  @ViewBuilder
  private var manualHandleField: some View {
    let fieldLabel = String(
      localized: "Bluesky Handle",
      comment: "Accessibility label for manually entering a Bluesky handle."
    )
    #if os(iOS)
      CatbirdTextField(
        text: $manualHandleInput,
        prompt: "alice.bsky.social",
        label: fieldLabel,
        leadingSystemImage: "at",
        autocorrectionDisabled: true,
        keyboardType: .URL,
        textContentType: .username,
        autocapitalization: .never,
        submitLabel: .go,
        onSubmit: onSubmit
      )
    #else
      CatbirdTextField(
        text: $manualHandleInput,
        prompt: "alice.bsky.social",
        label: fieldLabel,
        leadingSystemImage: "at",
        autocorrectionDisabled: true,
        submitLabel: .go,
        onSubmit: onSubmit
      )
    #endif
  }
}

// MARK: - View Modifiers

struct ScannerDarkNavBarModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    #else
      content
    #endif
  }
}

struct ScannerInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
