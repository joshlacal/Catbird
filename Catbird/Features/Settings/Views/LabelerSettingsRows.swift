import Petrel
import SwiftUI

/// Platform-appropriate inline navigation title and persistent search field for Moderation Services.
struct LabelerSettingsSearchModifier: ViewModifier {
  @Binding var searchText: String
  let onSubmit: () -> Void

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .toolbarTitleDisplayMode(.inline)
        .searchable(
          text: $searchText,
          placement: .navigationBarDrawer(displayMode: .always),
          prompt: "Search moderation services or handle"
        )
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled(true)
        .onSubmit(of: .search, onSubmit)
    #else
      content
        .searchable(text: $searchText, prompt: "Search moderation services or handle")
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .autocorrectionDisabled(true)
        .onSubmit(of: .search, onSubmit)
    #endif
  }
}

/// Active service row for Bluesky Moderation or a subscribed third-party labeler.
struct ActiveLabelerRow: View {
  let labeler: AppBskyLabelerDefs.LabelerViewDetailed
  let isDefault: Bool

  private var title: String {
    let displayName = labeler.creator.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let displayName, !displayName.isEmpty { return displayName }
    return labeler.creator.handle.description
  }

  var body: some View {
    HStack(spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.body)
          .lineLimit(1)
        Text(verbatim: "@\(labeler.creator.handle.description)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: Space.sm)
      if isDefault {
        Text("Always active")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize()
      }
    }
    .padding(.vertical, Space.hairline)
  }
}

/// First-party Catbird Anti-Spam row pinned under Active Services with a synchronized toggle.
struct CatbirdAntiSpamRow: View {
  let labeler: AppBskyLabelerDefs.LabelerViewDetailed?
  let isEnabled: Bool
  let isDisabled: Bool
  let onToggle: (Bool) -> Void

  private var subtitle: String {
    let handle = labeler?.creator.handle.description ?? "intel.catbird.blue"
    return String(
      localized: "@\(handle) · Synced with Notification Filters",
      comment: "Subtitle for Catbird Anti-Spam row in Moderation Services showing handle and sync state."
    )
  }

  var body: some View {
    HStack(spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text("Catbird Anti-Spam")
          .appFont(AppTextRole.body)
          .lineLimit(1)
        Text(subtitle)
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: Space.sm)
      Toggle(
        "Catbird Anti-Spam",
        isOn: Binding(get: { isEnabled }, set: { onToggle($0) })
      )
      .labelsHidden()
      .disabled(isDisabled)
      .accessibilityIdentifier("moderation.labelers.catbirdAntiSpam.toggle")
      .accessibilityHint("Synced with Filter Suspected Spam in Notification Settings.")
    }
    .padding(.vertical, Space.hairline)
  }
}

/// Discovery row used for both Suggested Services and live typeahead search results.
struct DiscoverLabelerRow: View {
  let labeler: AppBskyLabelerDefs.LabelerViewDetailed
  let isSubscribed: Bool
  let isSubscribing: Bool
  let isAtLimit: Bool
  let isInteractive: Bool
  let onPreview: () -> Void
  let onSubscribe: () -> Void

  private var title: String {
    let displayName = labeler.creator.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let displayName, !displayName.isEmpty { return displayName }
    return labeler.creator.handle.description
  }

  private var summary: String? {
    let raw = labeler.creator.description?
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw, !raw.isEmpty else { return nil }
    return raw
  }

  var body: some View {
    HStack(spacing: Space.md) {
      Button(action: onPreview) {
        HStack(spacing: Space.md) {
          CatbirdAvatar(
            url: labeler.creator.finalAvatarURL(),
            displayName: labeler.creator.displayName,
            handle: labeler.creator.handle.description,
            size: AvatarSize.md,
            did: labeler.creator.did.didString(),
            labels: labeler.creator.labels
          )
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(title)
              .appFont(AppTextRole.body)
              .foregroundStyle(.primary)
              .lineLimit(1)
            Text(verbatim: "@\(labeler.creator.handle.description)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
            if let summary {
              Text(summary)
                .appFont(AppTextRole.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
          Spacer(minLength: Space.xs)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      trailingAction
    }
    .padding(.vertical, Space.hairline)
  }

  @ViewBuilder
  private var trailingAction: some View {
    if isSubscribed {
      Text("Subscribed")
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
        .fixedSize()
    } else {
      Button("Subscribe", action: onSubscribe)
        .buttonStyle(.catbird(.tonal, size: .sm, isLoading: isSubscribing))
        .disabled(!isInteractive || isSubscribing || isAtLimit)
        .fixedSize()
        .accessibilityLabel(
          String(
            localized: "Subscribe to \(title)",
            comment: "Accessibility label for one-tap Subscribe button on a moderation service row."
          )
        )
    }
  }
}

/// Action row offering exact handle or DID lookup when the user enters a domain or DID.
struct DirectLabelerLookupRow: View {
  let query: String
  let isLookingUp: Bool
  let onLookup: () -> Void

  var body: some View {
    Button(action: onLookup) {
      HStack(spacing: Space.md) {
        Image(systemName: "magnifyingglass.circle")
          .appFont(AppTextRole.title3)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("Look up “\(query)”")
            .appFont(AppTextRole.body)
            .foregroundStyle(.primary)
            .lineLimit(1)
          Text("Resolve handle or DID directly")
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: Space.sm)
        if isLookingUp {
          ProgressView()
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isLookingUp)
    .accessibilityIdentifier("moderation.labelers.directLookup")
  }
}
