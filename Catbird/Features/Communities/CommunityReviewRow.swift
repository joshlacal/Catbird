import SwiftUI

struct CommunityReviewRow: View {
  enum Item {
    case person(HydratedRecommendedProfile)
    case feed(HydratedFeedOption)

    var target: CommunityReviewTarget {
      switch self {
      case .person(let person): .follow(person.did)
      case .feed(let feed): .pin(feed.uri)
      }
    }

    var title: String {
      switch self {
      case .person(let person): person.displayName.isEmpty ? person.handle : person.displayName
      case .feed(let feed): feed.displayName
      }
    }

    var handle: String {
      switch self {
      case .person(let person): person.handle
      case .feed(let feed): feed.creatorHandle
      }
    }

    var subtitle: String {
      switch self {
      case .person(let person): person.bio
      case .feed(let feed): feed.description
      }
    }

    var isPerson: Bool {
      if case .person = self { return true }
      return false
    }
  }

  let item: Item
  let session: CommunityReviewSession
  var onOpenProfile: (() -> Void)?
  var checkingProfile = false
  let onRetry: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var textSize

  private var status: CommunityReviewStatus { session.current.status(of: item.target) }
  private var selected: Bool { session.selection.contains(item.target) }

  var body: some View {
    Group {
      switch status {
      case _ where !session.current.canDisplay(item.target):
        VStack(alignment: .leading, spacing: Space.xs) {
          Label("Suggestion changed. Reopen the community for current details.", systemImage: "eye.slash")
            .foregroundStyle(theme.text(.secondary))
          if status == .confirmed || status == .alreadySatisfied || status == .pendingSync {
            statusView
          }
        }
      case .unavailable:
        Label(item.isPerson ? "Account unavailable" : "Feed unavailable", systemImage: "eye.slash")
          .foregroundStyle(theme.text(.secondary))
      case .checking where session.isBusy:
        Label(item.isPerson ? "Checking follow status" : "Checking pin status", systemImage: "clock")
          .foregroundStyle(theme.text(.secondary))
      case .checking:
        Label(
          item.isPerson ? "Couldn’t verify follow status" : "Couldn’t verify pin status",
          systemImage: "questionmark.circle"
        )
        .foregroundStyle(theme.text(.secondary))
      case .pending where session.review == nil && item.isPerson:
        HStack(spacing: Space.sm) {
          profileIdentity
          PickerToggleButton(name: "\(item.title) @\(item.handle)", isIncluded: selected, size: .lg) {
            session.toggle(item.target)
          }
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityValue(selected ? Text("Selected") : Text("Not selected"))
          .accessibilityHint(
            selected ? Text("Remove from this review") : Text("Choose for review before following")
          )
          .accessibilityIdentifier("community.review.person")
        }
        .accessibilityElement(children: .contain)
      case .pending where session.review == nil:
        selectionButton
      default:
        outcome
      }
    }
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
    .padding(.vertical, Space.sm)
  }

  private var selectionButton: some View {
    Button {
      session.toggle(item.target)
    } label: {
      HStack(alignment: .center, spacing: Space.md) {
        identity
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .appFont(AppTextRole.title2)
          .foregroundStyle(selected ? theme.accentText : theme.text(.secondary))
          .accessibilityHidden(true)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityValue(selected ? Text("Selected") : Text("Not selected"))
    .accessibilityHint("Choose for review before pinning")
    .accessibilityIdentifier("community.review.feed")
  }

  private var outcome: some View {
    let layout =
      textSize.isAccessibilitySize || status == .alreadySatisfied || status == .pendingSync
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
      : AnyLayout(HStackLayout(alignment: .center, spacing: Space.md))
    return layout {
      profileIdentity
      statusView
        .padding(.leading, needsStatusInset ? AvatarSize.md + Space.md : 0)
        .appFont(AppTextRole.footnote.weight(.medium))
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .contain)
  }

  private var needsStatusInset: Bool {
    !textSize.isAccessibilitySize && (status == .alreadySatisfied || status == .pendingSync)
  }

  @ViewBuilder
  private var profileIdentity: some View {
    if item.isPerson, let onOpenProfile {
      Button(action: onOpenProfile) {
        HStack(spacing: Space.xs) {
          identity
          if checkingProfile {
            ProgressView("Checking profile…")
              .labelsHidden()
          } else {
            Image(systemName: "chevron.forward")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .accessibilityHidden(true)
          }
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .multilineTextAlignment(.leading)
      .accessibilityHint("Opens profile without changing your selection")
      .accessibilityIdentifier("community.review.profile")
    } else {
      identity
    }
  }

  @ViewBuilder
  private var statusView: some View {
    switch status {
    case .pending:
      Label(item.isPerson ? "Follow" : "Pin", systemImage: item.isPerson ? "person.badge.plus" : "pin")
    case .alreadySatisfied:
      Label(item.isPerson ? "Already following" : "Already pinned", systemImage: "checkmark")
    case .pendingSync:
      Label("Pinned on this device. Waiting to sync.", systemImage: "arrow.triangle.2.circlepath")
        .accessibilityIdentifier("community.review.pendingSync")
    case .confirmed:
      Label(item.isPerson ? "Followed" : "Pinned", systemImage: "checkmark.circle.fill")
        .foregroundStyle(theme.accentText)
    case .failed:
      Button("Retry", action: onRetry)
        .buttonStyle(.catbird(.tonal, size: .md))
        .frame(minHeight: ControlHeight.minHitTarget)
        .accessibilityLabel(Text("Retry \(item.title)"))
        .accessibilityIdentifier(item.isPerson ? "community.review.retryPerson" : "community.review.retryFeed")
    case .unavailable, .checking:
      EmptyView()
    }
  }

  private var identity: some View {
    HStack(alignment: .top, spacing: Space.md) {
      if !textSize.isAccessibilitySize {
        avatar.accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(verbatim: item.title)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        if !item.handle.isEmpty {
          Text(verbatim: item.handle.hasPrefix("@") ? item.handle : "@\(item.handle)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        if session.review == nil, !item.subtitle.isEmpty {
          Text(verbatim: item.subtitle)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(textSize.isAccessibilitySize ? nil : 2)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private var avatar: some View {
    switch item {
    case .person(let person):
      CatbirdAvatar(
        url: person.avatarURL, displayName: person.displayName,
        handle: person.handle, size: AvatarSize.md, did: person.did)
    case .feed(let feed):
      CatbirdAvatar(
        url: feed.avatarURL, displayName: feed.displayName,
        size: AvatarSize.md, shape: .squircle(.sm))
    }
  }
}

struct CommunityReviewSummary: View {
  let model: CommunityReviewModel
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Text(verbatim: Self.announcement(for: model))
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("community.review.summary")
  }

  static func announcement(for model: CommunityReviewModel) -> String {
    let follows = model.people.filter { model.followStatus($0.did) == .confirmed }.count
    let pins = model.feeds.filter { model.pinStatus($0.uri) == .confirmed }.count
    let outcomes = model.people.map { model.followStatus($0.did) } + model.feeds.map { model.pinStatus($0.uri) }
    let waiting = outcomes.filter { $0 == .pendingSync }.count
    let remaining = outcomes.filter { $0 == .checking || $0 == .failed || $0 == .unavailable || $0 == .pending }.count
    var parts: [String] = []
    if follows > 0 {
      parts.append(
        follows == 1 ? String(localized: "1 follow confirmed") : String(localized: "\(follows) follows confirmed"))
    }
    if pins > 0 {
      parts.append(pins == 1 ? String(localized: "1 pin confirmed") : String(localized: "\(pins) pins confirmed"))
    }
    if waiting > 0 {
      parts.append(
        waiting == 1 ? String(localized: "1 pin waiting to sync") : String(localized: "\(waiting) pins waiting to sync")
      )
    }
    if model.isApplying {
      parts.append(String(localized: "Checking changes…"))
    } else if remaining > 0 {
      parts.append(
        remaining == 1
          ? String(localized: "1 item needs attention") : String(localized: "\(remaining) items need attention")
      )
    }
    return parts.isEmpty ? String(localized: "No changes needed") : parts.joined(separator: " · ")
  }
}
