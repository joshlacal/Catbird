//
//  LabelerView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/19/25.
//

import Petrel
import SwiftUI

private enum LabelerDateFormatter {
  nonisolated(unsafe) private static let formatter: RelativeDateTimeFormatter = {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return formatter
  }()
  private static let lock = NSLock()

  static func string(for date: Date) -> String {
    lock.withLock {
      formatter.localizedString(for: date, relativeTo: Date())
    }
  }
}

struct LabelerView: View {
  let labeler: AppBskyLabelerDefs.LabelerView
  let controlledIsLiked: Bool?
  let controlledLikeCount: Int?
  let isLikeBusy: Bool
  let isSubscribed: Bool
  let isSubscriptionBusy: Bool
  let canSubscribe: Bool
  let onLikeTapped: ((Bool) -> Void)?
  let onSubscribeTapped: ((Bool) -> Void)?

  @State private var localIsLiked: Bool
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  init(
    labeler: AppBskyLabelerDefs.LabelerView,
    isLiked: Bool? = nil,
    likeCount: Int? = nil,
    isLikeBusy: Bool = false,
    isSubscribed: Bool = false,
    isSubscriptionBusy: Bool = false,
    canSubscribe: Bool = true,
    onLikeTapped: ((Bool) -> Void)? = nil,
    onSubscribeTapped: ((Bool) -> Void)? = nil
  ) {
    self.labeler = labeler
    self.controlledIsLiked = isLiked
    self.controlledLikeCount = likeCount
    self.isLikeBusy = isLikeBusy
    self.isSubscribed = isSubscribed
    self.isSubscriptionBusy = isSubscriptionBusy
    self.canSubscribe = canSubscribe
    self.onLikeTapped = onLikeTapped
    self.onSubscribeTapped = onSubscribeTapped
    self._localIsLiked = State(initialValue: isLiked ?? (labeler.viewer?.like != nil))
  }

  private var effectiveIsLiked: Bool {
    controlledIsLiked ?? localIsLiked
  }

  private var effectiveLikeCount: Int {
    if let controlledLikeCount { return max(0, controlledLikeCount) }
    let base = labeler.likeCount ?? 0
    let initialLiked = labeler.viewer?.like != nil
    if localIsLiked == initialLiked { return max(0, base) }
    return max(0, base + (localIsLiked ? 1 : -1))
  }

  private var visibleLabels: [ComAtprotoLabelDefs.Label] {
    (labeler.labels ?? []).filter { !$0.val.hasPrefix("!") }
  }

  private var showsActionBar: Bool {
    onLikeTapped != nil || onSubscribeTapped != nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      headerRow

      if !visibleLabels.isEmpty {
        labelsStrip(labels: visibleLabels)
      }

      if showsActionBar {
        CatbirdHairline(extent: .fullWidth)
        actionRow
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: embedCornerRadius)
    .catbirdElevation(.raised)
  }

  private var headerRow: some View {
    HStack(alignment: .center, spacing: Space.md) {
      CatbirdAvatar(
        url: labeler.creator.finalAvatarURL(),
        displayName: labeler.creator.displayName,
        handle: labeler.creator.handle.description,
        size: AvatarSize.md,
        did: labeler.creator.did.didString(),
        labels: labeler.creator.labels
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
          EmbeddedAuthorNameView(
            name: labeler.creator.displayName ?? labeler.creator.handle.description,
            verification: labeler.creator.verification,
            isAutomated: AutomationBadge.isSelfDeclared(
              labels: labeler.creator.labels,
              authorDID: labeler.creator.did
            )
          )
          .appFont(AppTextRole.headline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

          dateView
        }

        Text(verbatim: "@\(labeler.creator.handle)")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }

      Spacer(minLength: 0)
    }
  }

  private var dateView: some View {
    Text(formattedDate)
      .appFont(AppTextRole.caption.monospacedDigits())
      .foregroundStyle(theme.text(.secondary))
      .lineLimit(1)
      .layoutPriority(1)
  }

  private var formattedDate: String {
    LabelerDateFormatter.string(for: labeler.indexedAt.date)
  }

  private func labelsStrip(labels: [ComAtprotoLabelDefs.Label]) -> some View {
    LabelChipFlowLayout {
      ForEach(labels, id: \.self) { label in
        LabelChip(
          title: label.val,
          systemImage: labelSystemImage(for: label.val),
          tone: labelTone(for: label.val)
        )
      }
    }
  }

  private var actionRow: some View {
    HStack(spacing: Space.md) {
      if onLikeTapped != nil {
        likeButton
      }

      Spacer(minLength: 0)

      if onSubscribeTapped != nil {
        subscribeControl
      }
    }
  }

  private var likeButton: some View {
    Button {
      let nextLiked = !effectiveIsLiked
      if controlledIsLiked == nil {
        localIsLiked = nextLiked
      }
      CatbirdFeedback.play(nextLiked ? .like : .unlike)
      onLikeTapped?(nextLiked)
    } label: {
      HStack(spacing: Space.xs) {
        Image(systemName: effectiveIsLiked ? "heart.fill" : "heart")
          .catbirdSymbolReplace()
        if effectiveLikeCount > 0 {
          Text(effectiveLikeCount, format: .number)
            .appFont(AppTextRole.footnote.weight(.medium).monospacedDigits())
        }
      }
      .foregroundStyle(effectiveIsLiked ? theme.semantic(.danger) : theme.text(.secondary))
      .catbirdMinHitTarget(alignment: .leading)
    }
    .buttonStyle(.plain)
    .disabled(isLikeBusy)
    .accessibilityLabel(
      effectiveIsLiked
        ? Text("Unlike moderation service", comment: "Accessibility label for liked labeler card button.")
        : Text("Like moderation service", comment: "Accessibility label for unliked labeler card button.")
    )
    .accessibilityValue(
      effectiveLikeCount > 0
        ? Text("\(effectiveLikeCount) likes", comment: "Accessibility value announcing like count on a labeler card.")
        : Text("")
    )
  }

  @ViewBuilder
  private var subscribeControl: some View {
    if !canSubscribe {
      CatbirdBadge("Always active", systemImage: "checkmark.shield.fill", tone: .accent)
    } else {
      Button {
        let nextSubscribed = !isSubscribed
        if nextSubscribed {
          CatbirdFeedback.play(.follow)
        }
        onSubscribeTapped?(nextSubscribed)
      } label: {
        Label(
          isSubscribed
            ? String(localized: "Subscribed", comment: "Button title when subscribed to a moderation labeler.")
            : String(localized: "Subscribe", comment: "Button title to subscribe to a moderation labeler."),
          systemImage: isSubscribed ? "checkmark" : "plus"
        )
        .catbirdSymbolReplace()
      }
      .buttonStyle(.catbird(isSubscribed ? .tonal : .primary, size: .sm, isLoading: isSubscriptionBusy))
      .disabled(isSubscriptionBusy)
    }
  }

  private func labelTone(for value: String) -> CatbirdTone {
    switch value.lowercased() {
    case "spam": return .danger
    case "misleading": return .warning
    case "sexual", "nudity", "legal": return .accent
    default: return .success
    }
  }

  private func labelSystemImage(for value: String) -> String {
    switch value.lowercased() {
    case "spam": return "exclamationmark.octagon.fill"
    case "misleading": return "exclamationmark.triangle.fill"
    default: return "tag"
    }
  }
}
