//
//  AppLockOverlay.swift
//  Catbird
//
//  Lock screen every window shows in place of its content while App Lock is engaged.
//

import LocalAuthentication
import SwiftUI

struct AppLockOverlay: View {
  let appLock: AppLockCoordinator
  let biometryType: LABiometryType
  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    ZStack {
      catbirdTheme.surface(.canvas)
        .platformIgnoresSafeArea()

      VStack(spacing: Space.x3l) {
        BirdSpinner(size: AvatarSize.xxl, role: .companion)
          .accessibilityHidden(true)

        VStack(spacing: Space.sm) {
          Text("Catbird Locked", comment: "Title of the App Lock screen.")
            .appFont(AppTextRole.largeTitle.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
          Text("Unlock to continue", comment: "Subtitle of the App Lock screen.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
        .multilineTextAlignment(.center)

        if appLock.isAuthenticating {
          ProgressView()
            .frame(minHeight: ControlHeight.minHitTarget)
        } else {
          Button {
            Task { await appLock.unlock() }
          } label: {
            Label {
              Text("Unlock with \(unlockMethodName)", comment: "Button on lock screen to unlock app — variable is the unlock method such as Face ID, Touch ID or Passcode.")
            } icon: {
              Image(systemName: unlockIcon)
            }
          }
          .buttonStyle(.catbird(.primary, size: .lg))
        }
      }
      .padding(Space.screenMargin)
    }
    .accessibilityElement(children: .contain)
    .task {
      // Prompt as soon as the lock screen appears. Every open window calls this; the
      // coordinator shares one system prompt between them.
      await appLock.unlock()
    }
  }

  private var unlockMethodName: String {
    biometryType == .none ? String(localized: "Passcode") : biometryType.displayName
  }

  private var unlockIcon: String {
    switch biometryType {
    case .faceID: "faceid"
    case .touchID: "touchid"
    case .opticID: "opticid"
    default: "lock.shield"
    }
  }
}
