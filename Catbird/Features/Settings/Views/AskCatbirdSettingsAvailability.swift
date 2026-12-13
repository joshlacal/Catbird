import SwiftUI

struct AskCatbirdSettingsAvailabilityPresentation: Equatable, Sendable {
  let status: CopilotAvailability.Status

  var isAvailable: Bool { status == .available }

  var showsAvailabilityBanner: Bool { !isAvailable }

  var showsOpenSettingsAction: Bool { status == .appleIntelligenceNotEnabled }

  var controlsDisabled: Bool { !isAvailable }

  var bannerTitle: String? {
    switch status {
    case .available:
      return nil
    case .appleIntelligenceNotEnabled:
      return String(
        localized: "Apple Intelligence Is Off",
        comment: "Ask Catbird settings banner title when Apple Intelligence is turned off."
      )
    case .modelNotReady:
      return String(
        localized: "Apple Intelligence Is Getting Ready",
        comment: "Ask Catbird settings banner title while on-device model is downloading."
      )
    case .requiresNewerOS:
      return String(
        localized: "Software Update Required",
        comment: "Ask Catbird settings banner title when OS version is too old."
      )
    case .disabled, .deviceNotEligible:
      return String(
        localized: "Ask Catbird Unavailable",
        comment: "Ask Catbird settings banner title when Ask Catbird is unavailable on this device."
      )
    }
  }

  var bannerMessage: String? {
    CopilotAvailability.unavailableMessage(for: status)
  }

  func modelFooter(cloudStatus: CopilotCloudStatus?) -> String {
    guard isAvailable else {
      return unavailableModelFooter
    }
    if let reason = cloudStatus?.unavailableReason {
      return reason
    }
    guard cloudStatus != nil else {
      return String(
        localized: "Checking Private Cloud Compute availability…",
        comment: "Settings footer while probing Apple Private Cloud Compute."
      )
    }
    return String(
      localized:
        "Private Cloud Compute is the default when available and uses larger Apple models for deeper research; Apple states requests are not stored or accessible to Apple. On Device runs privately on this device and works offline.",
      comment: "Settings footer explaining Ask Catbird model routing and Apple privacy guarantees."
    )
  }

  var quietAssistsFooter: String {
    guard isAvailable else {
      return unavailableQuietAssistsFooter
    }
    return String(
      localized:
        "Optional prompts stay out of the way until you ask. Ask Catbird only reads public Bluesky content and your saved lists or bookmarks when you ask—never private messages, Circles, or moderation lists.",
      comment: "Ask Catbird settings Quiet Assists footer when available."
    )
  }

  private var unavailableModelFooter: String {
    switch status {
    case .appleIntelligenceNotEnabled:
      #if os(macOS)
        return String(
          localized:
            "On Device and Private Cloud Compute require Apple Intelligence to be turned on in System Settings.",
          comment: "Ask Catbird settings model footer when Apple Intelligence is off on macOS."
        )
      #else
        return String(
          localized:
            "On Device and Private Cloud Compute require Apple Intelligence to be turned on in Settings.",
          comment: "Ask Catbird settings model footer when Apple Intelligence is off."
        )
      #endif
    case .modelNotReady:
      return String(
        localized:
          "On Device and Private Cloud Compute will become available once Apple Intelligence finishes getting ready.",
        comment: "Ask Catbird settings model footer while Apple Intelligence model downloads."
      )
    case .requiresNewerOS:
      #if os(macOS)
        return String(
          localized: "On Device and Private Cloud Compute require macOS 26 or later.",
          comment: "Ask Catbird settings model footer on older macOS versions."
        )
      #else
        return String(
          localized: "On Device and Private Cloud Compute require iOS 26 or later.",
          comment: "Ask Catbird settings model footer on older iOS versions."
        )
      #endif
    case .disabled, .deviceNotEligible, .available:
      return String(
        localized: "On Device and Private Cloud Compute aren’t available on this device.",
        comment: "Ask Catbird settings model footer on ineligible devices."
      )
    }
  }

  private var unavailableQuietAssistsFooter: String {
    switch status {
    case .appleIntelligenceNotEnabled:
      return String(
        localized: "Quiet Assists are unavailable until Apple Intelligence is turned on.",
        comment: "Ask Catbird settings Quiet Assists footer when Apple Intelligence is off."
      )
    case .modelNotReady:
      return String(
        localized:
          "Quiet Assists will become available once Apple Intelligence finishes getting ready.",
        comment: "Ask Catbird settings Quiet Assists footer while Apple Intelligence model downloads."
      )
    case .requiresNewerOS:
      #if os(macOS)
        return String(
          localized: "Quiet Assists require macOS 26 or later.",
          comment: "Ask Catbird settings Quiet Assists footer on older macOS versions."
        )
      #else
        return String(
          localized: "Quiet Assists require iOS 26 or later.",
          comment: "Ask Catbird settings Quiet Assists footer on older iOS versions."
        )
      #endif
    case .disabled, .deviceNotEligible, .available:
      return String(
        localized: "Quiet Assists aren’t available on this device.",
        comment: "Ask Catbird settings Quiet Assists footer on ineligible devices."
      )
    }
  }
}

struct AskCatbirdAvailabilityBannerSection: View {
  @Environment(\.catbirdTheme) private var theme

  let presentation: AskCatbirdSettingsAvailabilityPresentation
  let onOpenSettings: () -> Void

  var body: some View {
    if let title = presentation.bannerTitle, let message = presentation.bannerMessage {
      Section {
        HStack(alignment: .top, spacing: Space.md) {
          Image(systemName: CatbirdTone.warning.systemImage)
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(theme.semantic(.warning))
            .accessibilityHidden(true)

          VStack(alignment: .leading, spacing: Space.xs) {
            Text(title)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
            Text(message)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)

        if presentation.showsOpenSettingsAction {
          Button(action: onOpenSettings) {
            HStack(spacing: Space.md) {
              Text(
                "Open Settings",
                comment: "Button to open system Settings to enable Apple Intelligence."
              )
              .foregroundStyle(theme.accentText)
              Spacer(minLength: 0)
              Image(systemName: "arrow.up.forward.square")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(theme.accentText)
                .accessibilityHidden(true)
            }
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("askCatbird.openSettings")
        }
      }
    }
  }
}
