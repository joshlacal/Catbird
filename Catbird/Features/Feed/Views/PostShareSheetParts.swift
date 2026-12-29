import SwiftUI

// MARK: - Avatar

/// A chat's picture in the share sheet, marked when the chat is encrypted and when it is picked.
struct PostShareAvatar: View {
  let target: PostShareTarget
  let size: CGFloat
  var isSelected = false
  var status: PostShareModel.DeliveryStatus = .idle

  @Environment(\.catbirdTheme) private var theme

  private var isSent: Bool { status == .sent }

  var body: some View {
    picture
      .frame(width: size, height: size)
      .clipShape(.circle)
      .overlay {
        if isSelected {
          Circle()
            .strokeBorder(theme.accentChrome, lineWidth: Space.xs)
            .padding(-Space.xs)
        }
      }
      .overlay(alignment: .bottomLeading) {
        if (isSelected || isSent) && target.isEncrypted {
          PostShareBadge(systemImage: "lock.fill", style: .neutral, edge: .leading)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if isSelected {
          PostShareBadge(systemImage: "checkmark", style: .selected)
        } else if isSent {
          PostShareBadge(systemImage: "checkmark", style: .sent)
        } else if target.isEncrypted {
          PostShareBadge(systemImage: "lock.fill", style: .neutral)
        }
      }
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private var picture: some View {
    switch target.avatar {
    case .person(let url, let displayName, let handle, let did, let labels):
      CatbirdAvatar(url: url, displayName: displayName, handle: handle, size: size, did: did, labels: labels)
    case .group(let participants, let imageData):
      MLSGroupAvatarView(participants: participants, size: size, groupAvatarData: imageData)
        .background(theme.border(.subtle), in: .circle)
    }
  }
}

/// The small mark on the corner of a chat's picture.
private struct PostShareBadge: View {
  enum Style {
    case neutral
    case selected
    case sent
  }

  enum Edge {
    case leading
    case trailing
  }

  let systemImage: String
  var style: Style = .neutral
  var edge: Edge = .trailing

  @Environment(\.catbirdTheme) private var theme

  private var foreground: Color {
    switch style {
    case .neutral: theme.text(.primary)
    case .selected, .sent: theme.onAccent
    }
  }

  private var fill: Color {
    switch style {
    case .neutral: theme.surface(.elevated)
    case .selected: theme.accentChrome
    case .sent: CatbirdTone.success.color(in: theme)
    }
  }

  private var border: Color {
    switch style {
    case .neutral: theme.border(.subtle)
    case .selected, .sent: theme.surface(.canvas)
    }
  }

  var body: some View {
    Image(systemName: systemImage)
      // The picture it sits on keeps its size, and the row says "Encrypted chat" in words that do grow.
      .appFont(fixedSize: IconSize.inline, weight: .bold)
      .foregroundStyle(foreground)
      .frame(width: AvatarSize.xs, height: AvatarSize.xs)
      .background(fill, in: .circle)
      .overlay {
        Circle().strokeBorder(border, lineWidth: Space.hairline)
      }
      .offset(x: edge == .leading ? -Space.xs : Space.xs, y: Space.xs)
  }
}

// MARK: - Tiles

/// One chat in the grid.
struct PostShareTile: View {
  let target: PostShareTarget
  let isSelected: Bool
  var status: PostShareModel.DeliveryStatus = .idle
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      PostShareTileLayout(title: target.title) {
        PostShareAvatar(target: target, size: AvatarSize.xl, isSelected: isSelected, status: status)
      }
    }
    .buttonStyle(.plain)
    .disabled(status == .sent)
    .accessibilityLabel(target.accessibilityLabel)
    .accessibilityValue(
      status == .sent
        ? String(localized: "Sent", comment: "VoiceOver: chat already received the shared post")
        : ""
    )
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("postShareTarget")
  }
}

/// Stands in for encrypted chats until they are open. Opening them is always the person's own tap.
struct PostShareEncryptedTile: View {
  let state: PostShareDirectory.EncryptedState
  /// Matches the rows it sits above at large text sizes.
  var isRow = false
  /// Shows search-specific unlock guidance when placed inside search results.
  var inSearch = false
  let action: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: action) {
      if isRow {
        PostShareRowLayout(
          title: title,
          detail: detail,
          showsDisclosure: inSearch && state != .loading
        ) {
          picture(size: AvatarSize.lg)
        }
      } else {
        PostShareTileLayout(title: title) { picture(size: AvatarSize.xl) }
      }
    }
    .buttonStyle(.plain)
    .disabled(state == .loading)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityIdentifier("postShareShowEncrypted")
  }

  private func picture(size: CGFloat) -> some View {
    ZStack {
      Circle().fill(theme.border(.subtle))
      if state == .loading {
        ProgressView()
      } else {
        Image(systemName: state == .failed ? "arrow.clockwise" : "lock.fill")
          .appFont(fixedSize: size / 2, weight: .semibold)
          .foregroundStyle(theme.accentText)
      }
    }
    .frame(width: size, height: size)
  }

  private var title: String {
    state == .failed
      ? String(localized: "Try again", comment: "Share sheet: tile shown when encrypted chats couldn’t be loaded")
      : String(localized: "Encrypted chats", comment: "Share sheet: tile that loads encrypted chats when tapped")
  }

  private var detail: String? {
    guard inSearch else { return nil }
    switch state {
    case .closed:
      return String(
        localized: "Unlock to search encrypted chats",
        comment: "Share sheet: subtitle on the encrypted-chat unlock row in search results")
    case .loading:
      return String(
        localized: "Loading encrypted chats…",
        comment: "Share sheet: subtitle while encrypted chats are loading in search results")
    case .failed:
      return String(
        localized: "Couldn’t load encrypted chats. Try again.",
        comment: "Share sheet: subtitle when loading encrypted chats failed in search results")
    case .off, .ready:
      return nil
    }
  }

  private var accessibilityLabel: String {
    switch state {
    case .loading:
      return String(localized: "Loading encrypted chats", comment: "VoiceOver: encrypted chats are loading")
    case .failed:
      return String(
        localized: "Encrypted chats couldn’t be loaded. Try again.",
        comment: "VoiceOver: share sheet tile that retries loading encrypted chats")
    case .off, .closed, .ready:
      if inSearch {
        return String(
          localized: "Encrypted chats, unlock to search encrypted chats",
          comment: "VoiceOver: share sheet search row that unlocks encrypted chats")
      } else {
        return String(
          localized: "Show encrypted chats",
          comment: "VoiceOver: share sheet tile that loads encrypted chats")
      }
    }
  }
}

/// Holds a chat's place while the list loads.
struct PostSharePlaceholderTile: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.sm) {
      Circle()
        .fill(theme.border(.subtle))
        .frame(width: AvatarSize.xl, height: AvatarSize.xl)
      Capsule()
        .fill(theme.border(.subtle))
        .frame(width: AvatarSize.lg, height: Space.md)
    }
    .frame(maxWidth: .infinity)
    .accessibilityHidden(true)
  }
}

private struct PostShareTileLayout<Picture: View>: View {
  let title: String
  @ViewBuilder let picture: Picture

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.sm) {
      picture
      Text(verbatim: title)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.center)
        .lineLimit(2, reservesSpace: true)
    }
    .frame(maxWidth: .infinity)
    .contentShape(.rect)
  }
}

// MARK: - Row

/// One chat or person as a full-width row, for search results and large text sizes.
struct PostShareRow: View {
  let target: PostShareTarget
  let isSelected: Bool
  var status: PostShareModel.DeliveryStatus = .idle
  let action: () -> Void

  private var rowDetail: String? {
    if status == .sent {
      return String(localized: "Sent", comment: "Share sheet: status subtitle for an already-delivered chat")
    }
    return target.unavailableReason ?? target.subtitle
  }

  var body: some View {
    Button(action: action) {
      PostShareRowLayout(
        title: target.title,
        detail: rowDetail,
        isAvailable: target.isAvailable && status != .sent
      ) {
        PostShareAvatar(target: target, size: AvatarSize.lg, isSelected: isSelected, status: status)
      }
    }
    .buttonStyle(.plain)
    .disabled(!target.isAvailable || status == .sent)
    .accessibilityLabel(target.accessibilityLabel)
    .accessibilityValue(rowDetail ?? "")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("postShareTarget")
  }
}

private struct PostShareRowLayout<Picture: View>: View {
  let title: String
  var detail: String?
  var isAvailable = true
  var showsDisclosure = false
  @ViewBuilder let picture: Picture

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.md) {
      picture
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: title)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(isAvailable ? .primary : .secondary))
          .lineLimit(2)
        if let detail {
          Text(verbatim: detail)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(2)
        }
      }
      Spacer(minLength: 0)
      if showsDisclosure {
        Image(systemName: "chevron.right")
          .catbirdSymbol(.compact)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
    }
    .padding(.vertical, Space.sm)
    .contentShape(.rect)
  }
}

// MARK: - Bottom bar

/// What the quiet row under the chats offers.
enum PostShareQuickAction: CaseIterable, Identifiable {
  case copyLink, image, more
  var id: Self { self }
}

/// Copy Link, Image and More, kept in one line under the chats.
struct PostShareQuickActions: View {
  let actions: [PostShareQuickAction]
  let choose: (PostShareQuickAction) -> Void

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Space.xs)) : AnyLayout(HStackLayout(spacing: Space.xs))
    layout {
      ForEach(actions) { action in
        button(for: action)
          .buttonStyle(.catbird(.quiet, size: .sm))
          .frame(maxWidth: .infinity)
      }
    }
  }

  @ViewBuilder
  private func button(for action: PostShareQuickAction) -> some View {
    switch action {
    case .copyLink:
      Button("Copy Link", systemImage: "link") { choose(action) }
        .accessibilityIdentifier("copyPostLink")
    case .image:
      Button("Image", systemImage: "photo") { choose(action) }
        .accessibilityLabel("Share as Image")
        .accessibilityIdentifier("sharePostImage")
    case .more:
      Button("More", systemImage: "square.and.arrow.up") { choose(action) }
        .accessibilityLabel("More ways to share")
        .accessibilityIdentifier("morePostSharing")
    }
  }
}

/// An optional message and Send, shown once one or more chats are picked.
struct PostShareComposer: View {
  @Bindable var model: PostShareModel
  let targets: [PostShareTarget]

  @Environment(\.catbirdTheme) private var theme

  private var allEncrypted: Bool {
    !targets.isEmpty && targets.allSatisfy(\.isEncrypted)
  }

  private var hasMixedPrivacy: Bool {
    targets.contains(where: \.isEncrypted) && targets.contains { !$0.isEncrypted }
  }

  private var prompt: String {
    if targets.count == 1, let target = targets.first {
      return String(
        localized: "Message \(target.title)",
        comment: "Share sheet: optional message sent with a post (%@ = person or group name)")
    }
    return String(
      localized: "Message \(targets.count) chats",
      comment: "Share sheet: optional message sent with a post to multiple chats (%lld = number of chats)")
  }

  private var sendAccessibilityLabel: Text {
    if targets.count == 1, let target = targets.first {
      return Text(
        "Send to \(target.accessibilityLabel)",
        comment: "VoiceOver label for Send in the share sheet (%@ = person or group name)")
    }
    return Text(
      "Send to \(targets.count) chats",
      comment: "VoiceOver label for Send in the share sheet (%lld = number of chats)")
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      if let message = model.inlineErrorMessage {
        Label {
          Text(verbatim: message)
            .foregroundStyle(theme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: CatbirdTone.danger.systemImage)
            .foregroundStyle(CatbirdTone.danger.color(in: theme))
        }
        .appFont(AppTextRole.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.sm)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("postShareError")
      }
      if hasMixedPrivacy {
        Label {
          Text(
            "Includes encrypted and Bluesky chats",
            comment: "Share sheet: privacy note when both encrypted and standard Bluesky chats are selected")
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "lock.open")
            .foregroundStyle(theme.text(.secondary))
        }
        .appFont(AppTextRole.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.sm)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("postShareMixedPrivacy")
      }
      if targets.count > 1 {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.xs) {
            ForEach(targets) { target in
              PostShareSelectedChip(target: target, isDisabled: model.isSending) {
                model.toggle(target)
              }
            }
          }
        }
        .accessibilityIdentifier("postShareSelectedStrip")
      }
      HStack(alignment: .top, spacing: Space.sm) {
        CatbirdTextField(
          text: $model.note,
          prompt: prompt,
          leadingSystemImage: allEncrypted ? "lock.fill" : nil,
          validationError: lengthError,
          isDisabled: model.isSending,
          shape: .capsule,
          submitLabel: .send,
          onSubmit: { model.send() }
        )
        .accessibilityIdentifier("postShareNote")
        CatbirdIconButton(
          systemImage: "arrow.up",
          label: sendAccessibilityLabel,
          size: .lg,
          style: .primary,
          isLoading: model.isSending
        ) {
          model.send()
        }
        .disabled(!model.canSend)
        .overlay(alignment: .topTrailing) {
          if targets.count > 1, !model.isSending {
            Text(verbatim: "\(targets.count)")
              .appFont(AppTextRole.caption2.weight(.bold))
              .foregroundStyle(theme.onAccent)
              .padding(.horizontal, Space.xs)
              .frame(minWidth: Space.xl, minHeight: Space.xl)
              .background(theme.accentChrome, in: .capsule)
              .overlay {
                Capsule().strokeBorder(theme.surface(.canvas), lineWidth: Space.hairline)
              }
              .offset(x: Space.xs, y: -Space.xs)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
          }
        }
        .accessibilityIdentifier("postShareSend")
      }
    }
  }

  private var lengthError: String? {
    guard model.excessCharacters > 0 else { return nil }
    return String(
      localized: "Too long by \(model.excessCharacters)",
      comment: "Share sheet: the message is over the length limit (%lld = characters over)")
  }
}

private struct PostShareSelectedChip: View {
  let target: PostShareTarget
  let isDisabled: Bool
  let remove: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: remove) {
      HStack(spacing: Space.xs) {
        if target.isEncrypted {
          Image(systemName: "lock.fill")
            .catbirdSymbol(.inline, weight: .semibold)
            .accessibilityHidden(true)
        }
        Text(verbatim: target.title)
          .lineLimit(1)
        Image(systemName: "xmark")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .disabled(isDisabled)
    .accessibilityLabel(
      Text(
        "Remove \(target.accessibilityLabel)",
        comment: "VoiceOver label for removing a selected chat in the share sheet (%@ = chat name)"))
    .accessibilityIdentifier("postShareSelectedChip")
  }
}
