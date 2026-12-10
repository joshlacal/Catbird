import SwiftUI

/// Compact overflow options menu consolidating the model route picker (Private Cloud Compute /
/// On Device) and conversation-level actions so the Ask Catbird toolbar stays uncluttered.
struct AskCatbirdOptionsMenu: View {
  @Binding var route: CopilotModelRoute
  let cloudStatus: CopilotCloudStatus?
  let isResponding: Bool
  let canStartNewChat: Bool
  let canClearContext: Bool
  let onNewChat: () -> Void
  let onClearContext: () -> Void

  var body: some View {
    Menu {
      Section("Model") {
        Picker("Model", selection: $route) {
          Label("Private Cloud Compute", systemImage: "lock.icloud")
            .tag(CopilotModelRoute.privateCloudCompute)
            .selectionDisabled(cloudStatus?.isSelectable != true)
          Label("On Device", systemImage: "iphone")
            .tag(CopilotModelRoute.onDevice)
        }
        .pickerStyle(.inline)
        .disabled(isResponding)
      }

      Section {
        Text(footnote)
      }

      if canStartNewChat || canClearContext {
        Section {
          if canStartNewChat {
            Button(action: onNewChat) {
              Label("New Chat", systemImage: "square.and.pencil")
            }
          }
          if canClearContext {
            Button(action: onClearContext) {
              Label("Clear Context", systemImage: "xmark.circle")
            }
          }
        }
      }
    } label: {
      Label("Ask Catbird Options", systemImage: "ellipsis")
        .labelStyle(.iconOnly)
    }
    .accessibilityLabel("Ask Catbird Options")
    .accessibilityValue(route.displayName)
    .accessibilityHint("Choose model route or manage this conversation")
    .accessibilityIdentifier("ask-catbird-route-picker")
  }

  private var footnote: String {
    AskCatbirdRoutePicker.footnoteText(for: cloudStatus)
  }
}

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
        Text(Self.footnoteText(for: cloudStatus))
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

  static func footnoteText(for cloudStatus: CopilotCloudStatus?) -> String {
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

/// Floating Liquid Glass notice shown above the composer when Private Cloud Compute usage is near or at its limit.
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
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.hairline)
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

/// Quiet compact route badge in the assistant turn footer.
struct AskCatbirdRouteBadge: View {
  @Environment(\.catbirdTheme) private var theme
  let route: CopilotModelRoute
  var fallbackReason: CopilotRouteFallbackReason? = nil

  private var visibleLabel: String {
    if route == .onDevice, fallbackReason == .pccSafetyFilter {
      return String(
        localized: "On-Device · PCC filter",
        comment: "Compact route badge when Ask Catbird automatically retried on device after a Private Cloud Compute safety filter block."
      )
    }
    return route.compactDisplayName
  }

  private var spokenLabel: String {
    if route == .onDevice, fallbackReason == .pccSafetyFilter {
      return String(
        localized: "Answered on device after Private Cloud Compute safety filter",
        comment: "Accessibility label for on-device turn that retried after a Private Cloud Compute safety filter."
      )
    }
    return String(
      localized: "Answered with \(route.displayName)",
      comment: "Accessibility label for Ask Catbird route badge."
    )
  }

  var body: some View {
    Label(visibleLabel, systemImage: route.systemImage)
      .appFont(AppTextRole.caption2)
      .foregroundStyle(theme.text(.tertiary))
      .lineLimit(1)
      .accessibilityLabel(spokenLabel)
      .accessibilityIdentifier("ask-catbird-route-badge")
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

  var compactDisplayName: String {
    switch self {
    case .onDevice:
      String(localized: "On Device", comment: "Compact Ask Catbird model route label.")
    case .privateCloudCompute:
      String(localized: "PCC", comment: "Compact Ask Catbird label for Private Cloud Compute.")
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
    AskCatbirdRouteBadge(route: .onDevice, fallbackReason: .pccSafetyFilter)
    AskCatbirdRouteBadge(route: .privateCloudCompute)
  }
  .padding()
}
