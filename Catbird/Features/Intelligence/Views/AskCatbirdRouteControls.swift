import SwiftUI

/// Toolbar menu that chooses which model answers: On Device or Private Cloud Compute.
struct AskCatbirdRoutePicker: View {
  @Binding var route: CopilotModelRoute
  let cloudStatus: CopilotCloudStatus?
  let isDisabled: Bool

  var body: some View {
    Menu {
      Picker("Model", selection: $route) {
        Label("Private Cloud Compute", systemImage: "lock.icloud")
          .tag(CopilotModelRoute.privateCloudCompute)
          .selectionDisabled(cloudStatus?.isSelectable != true)
        Label("On Device", systemImage: "iphone")
          .tag(CopilotModelRoute.onDevice)
      }
      .pickerStyle(.inline)

      Section {
        Text(footnote)
      }
    } label: {
      Label(route.displayName, systemImage: route.systemImage)
        .labelStyle(.iconOnly)
    }
    .disabled(isDisabled)
    .accessibilityLabel("Model")
    .accessibilityValue(route.displayName)
    .accessibilityHint("Chooses whether Ask Catbird answers on this device or with Private Cloud Compute")
    .accessibilityIdentifier("ask-catbird-route-picker")
  }

  private var footnote: String {
    if let reason = cloudStatus?.unavailableReason { return reason }
    guard cloudStatus != nil else {
      return String(localized: "Checking Private Cloud Compute…", comment: "Ask Catbird route picker: status loading.")
    }
    return String(
      localized: "Private Cloud Compute is the default when available and uses larger Apple models for deeper research; Apple states requests are not stored or accessible to Apple. On Device runs privately on this device and works offline.",
      comment: "Ask Catbird route picker explanation."
    )
  }
}

/// Shown above the composer when Private Cloud Compute usage is near or at its limit.
struct AskCatbirdQuotaNotice: View {
  @Environment(\.catbirdTheme) private var theme
  let quota: CopilotCloudStatus.Quota
  let canRequestMore: Bool
  let onSwitchToDevice: () -> Void
  let onRequestMore: () -> Void

  var body: some View {
    AskCatbirdNoticeCard(
      tone: isLimitReached ? .warning : .info,
      systemImage: isLimitReached ? "exclamationmark.icloud" : "icloud",
      message: Text(verbatim: message),
      trailing: { EmptyView() },
      actions: {
        if isLimitReached || canRequestMore {
          HStack(spacing: Space.sm) {
            if isLimitReached {
              Button("Use On Device", action: onSwitchToDevice)
                .buttonStyle(.catbird(.tonal, size: .sm))
            }
            if canRequestMore {
              Button("Request More", action: onRequestMore)
                .buttonStyle(.catbird(.quiet, size: .sm))
            }
          }
          .tint(isLimitReached ? theme.semantic(.warning) : theme.accentChrome)
        }
      }
    )
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.xs)
    .catbirdMeasure(.prose)
    .accessibilityIdentifier("ask-catbird-quota-notice")
  }

  private var isLimitReached: Bool {
    if case .limitReached = quota { return true }
    return false
  }

  private var message: String {
    switch quota {
    case .available:
      return ""
    case .approachingLimit:
      return String(localized: "You're close to your Private Cloud Compute limit.",
                    comment: "Ask Catbird: Private Cloud Compute quota nearly used.")
    case .limitReached(let resetDate?):
      return String(localized: "Private Cloud Compute limit reached until \(resetDate.formatted(date: .abbreviated, time: .shortened)).",
                    comment: "Ask Catbird: Private Cloud Compute quota used, with reset time.")
    case .limitReached(nil):
      return String(localized: "Private Cloud Compute limit reached for now.",
                    comment: "Ask Catbird: Private Cloud Compute quota used.")
    }
  }
}

/// Small caption under each answer naming the model that wrote it.
struct AskCatbirdRouteBadge: View {
  let route: CopilotModelRoute

  var body: some View {
    Label(route.displayName, systemImage: route.systemImage)
      .appFont(AppTextRole.caption2)
      .foregroundStyle(.secondary)
      .accessibilityLabel("Answered with \(route.displayName)")
  }
}

extension CopilotModelRoute {
  var displayName: String {
    switch self {
    case .onDevice:
      String(localized: "On Device", comment: "Ask Catbird model route name.")
    case .privateCloudCompute:
      String(localized: "Private Cloud Compute", comment: "Ask Catbird model route name.")
    }
  }

  var systemImage: String {
    switch self {
    case .onDevice: "iphone"
    case .privateCloudCompute: "lock.icloud"
    }
  }
}

#Preview("Route controls") {
  VStack(alignment: .leading, spacing: Space.lg) {
    AskCatbirdQuotaNotice(quota: .approachingLimit, canRequestMore: false, onSwitchToDevice: {}, onRequestMore: {})
    AskCatbirdQuotaNotice(
      quota: .limitReached(resetDate: Date().addingTimeInterval(3 * 3600)),
      canRequestMore: true, onSwitchToDevice: {}, onRequestMore: {}
    )
    AskCatbirdRouteBadge(route: .onDevice)
    AskCatbirdRouteBadge(route: .privateCloudCompute)
  }
  .padding()
}
