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

  private enum GroupSummaryBucket: CaseIterable {
    case joined
    case left
    case keyRotation
    case groupEdited
    case inviteLink
    case stateChanged
  }

  /// Concise event-type preview for a collapsed system-update group (e.g. "3 updates · 2 joined, 1 left").
  static func groupSummary(for events: [UnifiedSystemEvent]) -> String {
    let base = String(
      localized: "\(events.count) chat updates",
      comment: "Count prefix for grouped chat system updates (%lld = update count)"
    )
    guard !events.isEmpty else { return base }

    var counts: [GroupSummaryBucket: Int] = [:]
    for event in events {
      if let bucket = summaryBucket(for: event.kind) {
        counts[bucket, default: 0] += 1
      }
    }

    let preview = GroupSummaryBucket.allCases
      .compactMap { bucket -> String? in
        guard let count = counts[bucket], count > 0 else { return nil }
        return summarySegment(for: bucket, count: count)
      }
      .prefix(2)
      .joined(separator: ", ")

    guard !preview.isEmpty else { return base }
    return "\(base) · \(preview)"
  }

  private static func summaryBucket(for kind: UnifiedSystemEvent.Kind) -> GroupSummaryBucket? {
    switch kind {
    case .memberJoined, .memberAdded:
      return .joined
    case .memberLeave, .memberRemoved:
      return .left
    case .groupEdited:
      return .groupEdited
    case .joinLinkCreated, .joinLinkEdited, .joinLinkEnabled, .joinLinkDisabled:
      return .inviteLink
    case .convoLocked, .convoUnlocked, .convoEnded:
      return .stateChanged
    case .generic(let text):
      let lowered = text.lowercased()
      let isKeyEvent = lowered.contains("key") || lowered.contains("encrypt") || lowered.contains("epoch")
      return isKeyEvent ? .keyRotation : nil
    }
  }

  private static func summarySegment(for bucket: GroupSummaryBucket, count: Int) -> String {
    switch bucket {
    case .joined:
      return String(
        localized: "\(count) joined",
        comment: "Summary segment for member join/add events (%lld = count)"
      )
    case .left:
      return String(
        localized: "\(count) left",
        comment: "Summary segment for member leave/remove events (%lld = count)"
      )
    case .keyRotation:
      return String(
        localized: "\(count) key updates",
        comment: "Summary segment for encryption key update events (%lld = count)"
      )
    case .groupEdited:
      return String(localized: "group edited", comment: "Summary segment for group edit events")
    case .inviteLink:
      return String(localized: "invite link updated", comment: "Summary segment for invite link change events")
    case .stateChanged:
      return String(localized: "chat status changed", comment: "Summary segment for chat lock/unlock/end events")
    }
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
