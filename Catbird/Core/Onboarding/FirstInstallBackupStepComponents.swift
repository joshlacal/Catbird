//
//  FirstInstallBackupStepComponents.swift
//  Catbird
//
//  Header and option card for the backup page of first-install setup.
//

import SwiftUI

// MARK: - Header

struct FirstInstallBackupHeader: View {
  let route: FirstInstallBackupRoute

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    VStack(spacing: Space.md) {
      Image(systemName: symbolName)
        .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
        .foregroundStyle(symbolColor)
        .accessibilityHidden(true)

      VStack(spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.title2.weight(.bold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("firstInstallSetup.backup.title")

        Text(subtitle)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var symbolName: String {
    switch route {
    case .checking, .protect: return "checkmark.shield.fill"
    case .existingBackup: return "clock.arrow.circlepath"
    case .pendingDevice: return "laptopcomputer.and.iphone"
    case .protected: return "checkmark.shield.fill"
    case .unavailable: return "exclamationmark.shield.fill"
    }
  }

  private var symbolColor: Color {
    switch route {
    case .protected: return catbirdTheme.semantic(.success)
    case .unavailable: return catbirdTheme.semantic(.warning)
    default: return catbirdTheme.semantic(.encryptionShield)
    }
  }

  private var title: LocalizedStringKey {
    switch route {
    case .checking, .protect: return "Protect your encrypted chats"
    case .existingBackup: return "You already have an encrypted backup"
    case .pendingDevice: return "Unlock your chats on this device"
    case .protected: return "Your encrypted chats are protected"
    case .unavailable: return "Protect your backup later"
    }
  }

  private var subtitle: LocalizedStringKey {
    switch route {
    case .checking:
      return "Checking your encrypted chat backup…"
    case .protect:
      return "Choose how you’ll unlock your chats if you get a new device or reinstall Catbird."
    case .existingBackup:
      return
        "This account backed up encrypted chats before. Restore them on this device, or start over with a new backup."
    case .pendingDevice:
      return
        "Your account already uses encrypted chat on another device. Link from it or restore your backup so this device can read your chats."
    case .protected:
      return
        "You can restore your chats on a new device. Manage this anytime in Settings → Account → Chat Backup & Recovery."
    case .unavailable:
      return "Encrypted chat is on. Your backup isn’t protected yet."
    }
  }
}

// MARK: - Methods Card

/// Read-only list explaining the choices the footer buttons offer.
struct FirstInstallBackupMethodsCard: View {
  enum Row: Hashable {
    case passkey
    case recoveryCode
    case restore
    case startFresh
    case linkDevice
  }

  let rows: [Row]

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.element) { index, row in
        if index > 0 {
          CatbirdHairline(extent: .contentInset(Space.lg))
        }
        rowView(row)
      }
    }
    .catbirdCard(.embed, radius: .lg)
  }

  private func rowView(_ row: Row) -> some View {
    HStack(alignment: .top, spacing: Space.md) {
      ZStack {
        Radius.md.shape
          .fill(catbirdTheme.surface(.elevated))
          .frame(width: AvatarSize.md, height: AvatarSize.md)

        Image(systemName: symbol(for: row))
          .catbirdSymbol(.row, weight: .semibold, renderingMode: .monochrome)
          .foregroundStyle(iconColor(for: row))
      }
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.sm) {
          Text(title(for: row))
            .appFont(AppTextRole.body.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))

          if row == .passkey {
            CatbirdBadge("Recommended", tone: .accent)
          }
        }

        Text(detail(for: row))
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(Space.lg)
    .accessibilityElement(children: .combine)
  }

  private func symbol(for row: Row) -> String {
    switch row {
    case .passkey: return "person.badge.key.fill"
    case .recoveryCode: return "key.fill"
    case .restore: return "arrow.counterclockwise"
    case .startFresh: return "trash.slash"
    case .linkDevice: return "laptopcomputer.and.iphone"
    }
  }

  private func iconColor(for row: Row) -> Color {
    row == .startFresh ? catbirdTheme.semantic(.danger) : catbirdTheme.accentChrome
  }

  private func title(for row: Row) -> LocalizedStringKey {
    switch row {
    case .passkey: return "Passkey"
    case .recoveryCode: return "Recovery Code"
    case .restore: return "Restore Backup"
    case .startFresh: return "Start Fresh"
    case .linkDevice: return "Link from Another Device"
    }
  }

  private func detail(for row: Row) -> LocalizedStringKey {
    switch row {
    case .passkey:
      return "Synced with iCloud Keychain or your password manager. Unlock your backup with Face ID or Touch ID."
    case .recoveryCode:
      return "A 40-character code to save in a password manager or print and keep somewhere safe."
    case .restore:
      return "Use your passkey, recovery code, or another signed-in device to bring back your chat history."
    case .startFresh:
      return
        "Lost every passkey and recovery code? Delete the old backup and start a new one. Old backed-up history can’t be recovered."
    case .linkDevice:
      return "Scan a code with a device that’s already signed in to approve this one and copy your backup."
    }
  }
}

// MARK: - Footer

/// Route-specific buttons pinned to the bottom of the backup page.
struct FirstInstallBackupFooter: View {
  struct Actions {
    let setUpPasskey: @MainActor () -> Void
    let createRecoveryCode: @MainActor () -> Void
    let restore: @MainActor () -> Void
    let linkDevice: @MainActor () -> Void
    let startFresh: @MainActor () -> Void
    let finish: @MainActor () -> Void
  }

  let route: FirstInstallBackupRoute
  let isWorking: Bool
  let actions: Actions

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      VStack(spacing: Space.sm) {
        buttons
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.lg)
    }
    .background(catbirdTheme.surface(.canvas))
  }

  @ViewBuilder
  private var buttons: some View {
    switch route {
    case .checking:
      notNowButton
    case .protect:
      primary(Label(String(localized: "Set Up Passkey"), systemImage: "faceid"), id: "passkey", showsLoading: true) {
        actions.setUpPasskey()
      }
      secondary(Text("Use a Recovery Code Instead"), id: "recoveryCode", style: .tonal) {
        actions.createRecoveryCode()
      }
      notNowButton
    case .existingBackup:
      primary(Label(String(localized: "Restore Backup"), systemImage: "arrow.counterclockwise"), id: "restore") {
        actions.restore()
      }
      secondary(Text("Start Fresh"), id: "startFresh", style: .outline) {
        actions.startFresh()
      }
      notNowButton
    case .pendingDevice:
      primary(
        Label(String(localized: "Link from Another Device"), systemImage: "laptopcomputer.and.iphone"),
        id: "link"
      ) {
        actions.linkDevice()
      }
      secondary(Text("Restore with Passkey or Code"), id: "restore", style: .tonal) {
        actions.restore()
      }
      notNowButton
    case .protected, .unavailable:
      Button(action: actions.finish) {
        Text("Done")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .accessibilityIdentifier("firstInstallSetup.backup.done")
    }
  }

  private func primary(
    _ label: some View,
    id: String,
    showsLoading: Bool = false,
    action: @escaping @MainActor () -> Void
  ) -> some View {
    Button(action: action) {
      label
    }
    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: showsLoading && isWorking))
    .disabled(isWorking)
    .accessibilityIdentifier("firstInstallSetup.backup.\(id)")
  }

  private func secondary(
    _ label: some View,
    id: String,
    style: CatbirdButtonKind,
    action: @escaping @MainActor () -> Void
  ) -> some View {
    Button(action: action) {
      label
    }
    .buttonStyle(.catbird(style, size: .lg, fullWidth: true))
    .disabled(isWorking)
    .accessibilityIdentifier("firstInstallSetup.backup.\(id)")
  }

  private var notNowButton: some View {
    Button(action: actions.finish) {
      Text("Not Now")
    }
    .buttonStyle(.catbird(.quiet, size: .lg, fullWidth: true))
    .disabled(isWorking)
    .accessibilityIdentifier("firstInstallSetup.backup.notNow")
  }
}
