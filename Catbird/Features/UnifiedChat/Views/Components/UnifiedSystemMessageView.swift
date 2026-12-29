import SwiftUI

/// Component for rendering system events and grouped system updates in unified chat streams
struct UnifiedSystemMessageView: View {
  let message: BlueskyMessageAdapter
  @Binding var navigationPath: CatbirdNavigationPath
  var onToggleGroup: (() -> Void)? = nil
  var onInviteLinkAction: (() -> Void)? = nil

  var body: some View {
    if message.isSystemGroup {
      systemGroupView
    } else if let event = message.systemEvent {
      singleEventView(event)
    } else {
      EmptyView()
    }
  }

  // MARK: - Single Event

  private func singleEventView(_ event: UnifiedSystemEvent) -> some View {
    HStack(spacing: Space.sm) {
      Image(systemName: event.iconName)
        .appFont(AppTextRole.caption2)
        .foregroundStyle(.secondary)

      eventText(event)
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.xs)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(event.messageText)
  }

  @ViewBuilder
  private func eventText(_ event: UnifiedSystemEvent) -> some View {
    switch event.actionTarget {
    case .profile(let did):
      if let name = event.referencedNames[did], let range = event.messageText.range(of: name) {
        let prefix = String(event.messageText[..<range.lowerBound])
        let suffix = String(event.messageText[range.upperBound...])
        HStack(spacing: 0) {
          if !prefix.isEmpty { Text(prefix) }
          Button {
            navigationPath.append(NavigationDestination.profile(did))
          } label: {
            Text(name)
              .appFont(AppTextRole.caption.weight(.medium))
              .foregroundStyle(.primary)
              .catbirdMinHitTarget()
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            Text(
              "View \(name)'s profile",
              comment: "VoiceOver label for inline actor profile link in a chat system message (%@ = actor name)"
            )
          )
          if !suffix.isEmpty { Text(suffix) }
        }
      } else {
        renderWithAnyReferencedName(event)
      }
    case .inviteLink:
      if let onInviteLinkAction {
        Button {
          onInviteLinkAction()
        } label: {
          Text(event.messageText)
            .appFont(AppTextRole.caption.weight(.medium))
            .foregroundStyle(.primary)
            .catbirdMinHitTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(event.messageText)
      } else {
        Text(event.messageText)
      }
    case .none:
      renderWithAnyReferencedName(event)
    }
  }

  @ViewBuilder
  private func renderWithAnyReferencedName(_ event: UnifiedSystemEvent) -> some View {
    if let firstDID = event.referencedDIDs.first, let name = event.referencedNames[firstDID], let range = event.messageText.range(of: name) {
      let prefix = String(event.messageText[..<range.lowerBound])
      let suffix = String(event.messageText[range.upperBound...])
      HStack(spacing: 0) {
        if !prefix.isEmpty { Text(prefix) }
        Button {
          navigationPath.append(NavigationDestination.profile(firstDID))
        } label: {
          Text(name)
            .appFont(AppTextRole.caption.weight(.medium))
            .foregroundStyle(.primary)
            .catbirdMinHitTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          Text(
            "View \(name)'s profile",
            comment: "VoiceOver label for inline actor profile link in a chat system message (%@ = actor name)"
          )
        )
        if !suffix.isEmpty { Text(suffix) }
      }
    } else {
      Text(event.messageText)
    }
  }

  // MARK: - Grouped View

  private var systemGroupView: some View {
    let events = message.systemGroupEvents ?? []
    let summary = Self.groupSummary(for: events)
    return Button {
      onToggleGroup?()
    } label: {
      HStack(spacing: Space.xs) {
        Image(systemName: "bubble.left.and.bubble.right")
          .appFont(AppTextRole.caption2)
          .accessibilityHidden(true)

        Text(summary)
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .lineLimit(1)

        Image(systemName: message.isExpanded ? "chevron.up" : "chevron.down")
          .appFont(AppTextRole.caption2)
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.xs)
    .accessibilityLabel(
      message.isExpanded
        ? Text(
          "\(summary), expanded",
          comment: "Accessibility label for an expanded group of system chat updates (%@ = summary)"
        )
        : Text(
          "\(summary), collapsed",
          comment: "Accessibility label for a collapsed group of system chat updates (%@ = summary)"
        )
    )
    .accessibilityHint(
      message.isExpanded
        ? Text("Double tap to collapse", comment: "Accessibility hint to collapse grouped chat updates")
        : Text("Double tap to expand", comment: "Accessibility hint to expand grouped chat updates")
    )
  }

  /// Concise event-type preview for a collapsed system-update group (e.g. "3 updates · 2 joined, 1 left").
  static func groupSummary(for events: [UnifiedSystemEvent]) -> String {
    let total = events.count
    let base = String(
      localized: "\(total) chat updates",
      comment: "Count prefix for grouped chat system updates (%lld = update count)"
    )
    guard !events.isEmpty else { return base }

    var joinedCount = 0
    var leftCount = 0
    var groupEditCount = 0
    var inviteLinkCount = 0
    var stateChangeCount = 0
    var keyRotationCount = 0

    for event in events {
      switch event.kind {
      case .memberJoined, .memberAdded:
        joinedCount += 1
      case .memberLeave, .memberRemoved:
        leftCount += 1
      case .groupEdited:
        groupEditCount += 1
      case .joinLinkCreated, .joinLinkEdited, .joinLinkEnabled, .joinLinkDisabled:
        inviteLinkCount += 1
      case .convoLocked, .convoUnlocked, .convoEnded:
        stateChangeCount += 1
      case .generic(let text):
        let lowered = text.lowercased()
        if lowered.contains("key") || lowered.contains("encrypt") || lowered.contains("epoch") {
          keyRotationCount += 1
        }
      }
    }

    var parts: [String] = []
    if joinedCount > 0 {
      parts.append(
        String(
          localized: "\(joinedCount) joined",
          comment: "Summary segment for member join/add events (%lld = count)"
        )
      )
    }
    if leftCount > 0 {
      parts.append(
        String(
          localized: "\(leftCount) left",
          comment: "Summary segment for member leave/remove events (%lld = count)"
        )
      )
    }
    if keyRotationCount > 0 {
      parts.append(
        String(
          localized: "\(keyRotationCount) key updates",
          comment: "Summary segment for encryption key update events (%lld = count)"
        )
      )
    }
    if groupEditCount > 0 {
      parts.append(
        String(
          localized: "group edited",
          comment: "Summary segment for group edit events"
        )
      )
    }
    if inviteLinkCount > 0 {
      parts.append(
        String(
          localized: "invite link updated",
          comment: "Summary segment for invite link change events"
        )
      )
    }
    if stateChangeCount > 0 {
      parts.append(
        String(
          localized: "chat status changed",
          comment: "Summary segment for chat lock/unlock/end events"
        )
      )
    }

    let preview = parts.prefix(2).joined(separator: ", ")
    guard !preview.isEmpty else { return base }
    return "\(base) · \(preview)"
  }
}

// MARK: - UnifiedSystemEvent Action Target

extension UnifiedSystemEvent {
  enum ActionTarget: Hashable, Sendable {
    case profile(did: String)
    case inviteLink
  }

  var actionTarget: ActionTarget? {
    switch kind {
    case .memberAdded(let memberDID, _):
      return .profile(did: memberDID)
    case .memberRemoved(let memberDID, _):
      return .profile(did: memberDID)
    case .memberJoined(let memberDID, _):
      return .profile(did: memberDID)
    case .memberLeave(let memberDID):
      return .profile(did: memberDID)
    case .convoLocked(let byDID):
      return byDID.map { .profile(did: $0) }
    case .convoUnlocked(let byDID):
      return byDID.map { .profile(did: $0) }
    case .convoEnded(let byDID):
      return byDID.map { .profile(did: $0) }
    case .joinLinkCreated, .joinLinkEdited, .joinLinkEnabled, .joinLinkDisabled:
      return .inviteLink
    case .groupEdited, .generic:
      return nil
    }
  }
}
