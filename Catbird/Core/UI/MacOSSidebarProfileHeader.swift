#if os(macOS)
import AppKit
import NukeUI
import Petrel
import SwiftUI

/// Pinned masthead at the top of the macOS sidebar showing the signed-in user's
/// banner, avatar (half-overlapping the banner), display name, and handle.
/// Acts as a single button that selects the `.profile` sidebar item.
struct MacOSSidebarProfileHeader: View {
  @Environment(\.catbirdTheme) private var theme

  let profile: AppBskyActorDefs.ProfileViewDetailed?
  let fallbackDisplayName: String?
  let fallbackHandle: String?
  let fallbackAvatarURL: URL?
  let fallbackDID: String?
  let isSelected: Bool
  let onTap: () -> Void
  let onSwitchAccount: () -> Void
  let onOpenSettings: () -> Void

  @State private var isHovering = false

  private let bannerHeight: CGFloat = Space.x6l
  private let avatarDiameter: CGFloat = AvatarSize.lg

  var body: some View {
    Button(action: onTap) {
      VStack(spacing: 0) {
        bannerView
          .frame(height: bannerHeight)
          .frame(maxWidth: .infinity)
          .clipped()

        VStack(alignment: .leading, spacing: Space.hairline) {
          // Reserve space for the avatar's lower half (24pt) plus breathing room.
          Color.clear.frame(height: Space.x3l)

          Text(displayName)
            .appFont(AppTextRole.headline.weight(.bold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .truncationMode(.tail)

          if let formattedHandle {
            Text(verbatim: formattedHandle)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.md)
        .padding(.bottom, Space.md)
      }
      .catbirdGlass(.regular, in: Radius.lg.shape, interactive: true)
      .overlay(alignment: .topLeading) { avatarView }
      .catbirdClip(.lg)
      .overlay {
        Radius.lg.shape
          .strokeBorder(borderColor, lineWidth: isSelected ? 2 : 1)
      }
      .catbirdAnimation(MotionIntent.instant, value: isHovering)
      .catbirdAnimation(MotionIntent.instant, value: isSelected)
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      isHovering = hovering
    }
    .help(Text("View Profile (⌘5)", comment: "Tooltip for the macOS sidebar profile card."))
    .contextMenu {
      Button {
        onTap()
      } label: {
        Label("View Profile", systemImage: "person.crop.circle")
      }

      if let rawHandle = resolvedHandle, !rawHandle.isEmpty {
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("@\(rawHandle)", forType: .string)
        } label: {
          Label("Copy Handle", systemImage: "doc.on.doc")
        }
      }

      Divider()

      Button {
        onSwitchAccount()
      } label: {
        Label("Switch Account…", systemImage: "person.2")
      }

      Button {
        onOpenSettings()
      } label: {
        Label("Settings…", systemImage: "gearshape")
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text("My profile", comment: "Accessibility label for the macOS sidebar profile card."))
    .accessibilityHint(Text("Shows your profile", comment: "Accessibility hint for the macOS sidebar profile card."))
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
  }

  // MARK: - Styling

  private var borderColor: Color {
    if isSelected {
      return theme.accentChrome
    }
    if isHovering {
      return theme.border(.prominent)
    }
    return theme.border(.subtle)
  }

  // MARK: - Banner

  @ViewBuilder
  private var bannerView: some View {
    if let bannerURL = profile?.banner?.url {
      LazyImage(url: bannerURL) { state in
        if let image = state.image {
          image
            .resizable()
            .aspectRatio(contentMode: .fill)
        } else {
          fallbackGradient
        }
      }
    } else {
      fallbackGradient
    }
  }

  private var fallbackGradient: some View {
    BrandGradientFill()
  }

  // MARK: - Avatar

  private var avatarView: some View {
    CatbirdAvatar(
      url: profile?.finalAvatarURL() ?? fallbackAvatarURL,
      displayName: resolvedDisplayName,
      handle: resolvedHandle,
      size: avatarDiameter,
      shape: .circle,
      did: profile?.did.didString() ?? fallbackDID,
      labels: profile?.labels
    )
    .overlay {
      Circle().strokeBorder(theme.surface(.card), lineWidth: 2)
    }
    .padding(.leading, Space.md)
    .padding(.top, bannerHeight - avatarDiameter / 2)
  }

  // MARK: - Text Helpers

  private var resolvedDisplayName: String? {
    if let name = profile?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      return name
    }
    if let fallback = fallbackDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
      return fallback
    }
    return nil
  }

  private var resolvedHandle: String? {
    if let handle = profile?.handle.description, !handle.isEmpty {
      return handle
    }
    if let fallback = fallbackHandle?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
      return fallback
    }
    return nil
  }

  private var displayName: String {
    if let resolvedDisplayName { return resolvedDisplayName }
    if let resolvedHandle { return "@\(resolvedHandle)" }
    return String(localized: "My Profile", comment: "Fallback title in macOS sidebar profile header while loading.")
  }

  private var formattedHandle: String? {
    guard let resolvedHandle else { return nil }
    // Avoid duplicating the handle on both lines when there is no separate display name.
    guard resolvedDisplayName != nil else { return nil }
    return "@\(resolvedHandle)"
  }
}
#endif
