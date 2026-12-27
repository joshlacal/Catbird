//
//  AppLockSettingsControls.swift
//  Catbird
//
//  Inline App Lock controls rendered inside the Account & Security section:
//  Require App Unlock toggle, Auto-Lock timeout picker, and Lock Now button.
//

import SwiftUI

struct AppLockSettingsControls: View {
  let appLock: AppLockCoordinator
  let isUpdating: Bool
  let onToggle: (Bool) -> Void
  let onTimeoutSaveFailed: () -> Void

  var body: some View {
    Toggle(
      "Require App Unlock",
      isOn: Binding(
        get: { appLock.isEnabled },
        set: { requested in onToggle(requested) }
      )
    )
    .disabled(isUpdating)
    .settingsControl(.init(rawValue: "account.appLock"))

    if isUpdating {
      ProgressView("Updating app unlock…")
    }

    if appLock.isEnabled, appLock.allowsShorterRelock {
      Picker(
        "Auto-Lock",
        selection: Binding(
          get: { appLock.timeout },
          set: { selected in
            Task { @MainActor in
              // A cancelled or failed prompt leaves the old value; only a failed save is an error.
              if await !appLock.setTimeout(selected), appLock.lastFailure == nil {
                onTimeoutSaveFailed()
              }
            }
          }
        )
      ) {
        ForEach(AppLockTimeout.allCases) { option in
          Text(option.displayName).tag(option)
        }
      }
      .pickerStyle(.menu)
      .disabled(isUpdating)
      .accessibilityIdentifier("settings.appLock.timeout")
      .settingsControl(.init(rawValue: "account.appLockTimeout"))

      Button {
        appLock.lockNow()
      } label: {
        Label("Lock Now", systemImage: "lock")
      }
      .disabled(isUpdating)
      .accessibilityIdentifier("settings.appLock.lockNow")
      .settingsControl(.init(rawValue: "account.lockNow"))
    }
  }
}
