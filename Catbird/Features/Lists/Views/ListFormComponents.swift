import NukeUI
import Petrel
import PhotosUI
import SwiftUI

// MARK: - Form Text Field

/// A labelled text input for list and starter pack forms.
///
/// It sits directly in a grouped `Form` row: the row's own card is the only container, so the
/// field draws no border, stroke, or background of its own. The label and live character count
/// sit above the input, and input past `characterLimit` is trimmed as it's typed.
struct ListFormTextField: View {
  let title: Text
  let prompt: Text
  @Binding var text: String
  let characterLimit: Int
  var axis: Axis = .horizontal
  /// Shown below the input when non-nil, in the danger tone.
  var validationMessage: Text?

  @Environment(\.catbirdTheme) private var theme

  private var isNearLimit: Bool {
    text.count >= characterLimit - max(characterLimit / 10, 1)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        title
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
        Spacer(minLength: Space.sm)
        Text(verbatim: "\(text.count.formatted(.number))/\(characterLimit.formatted(.number))")
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(isNearLimit ? theme.semantic(.warning) : theme.text(.tertiary))
          .accessibilityLabel(
            Text(
              "\(text.count) of \(characterLimit) characters",
              comment: "VoiceOver character count for a list or starter pack field — %1$lld is the current count, %2$lld is the limit."
            )
          )
      }

      TextField(text: $text, prompt: prompt, axis: axis) {
        title
      }
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.primary))
      .lineLimit(axis == .vertical ? 3...8 : 1...1)
      .onChange(of: text) { _, newValue in
        if newValue.count > characterLimit {
          text = String(newValue.prefix(characterLimit))
        }
      }

      if let validationMessage {
        validationMessage
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.semantic(.danger))
      }
    }
    .padding(.vertical, Space.xs)
  }
}

// MARK: - Avatar Editor

/// The avatar row for list forms: a preview with buttons to choose, change, or remove the photo.
struct ListAvatarEditor: View {
  /// A photo picked in this session, shown in preference to `remoteURL`.
  let localImage: PlatformImage?
  /// The list's current avatar on the network, when editing.
  let remoteURL: URL?
  let purpose: AppBskyGraphDefs.ListPurpose
  @Binding var selection: PhotosPickerItem?
  /// Removes a photo picked in this session. Nil hides the Remove button.
  var onRemove: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme

  private var hasImage: Bool {
    localImage != nil || remoteURL != nil
  }

  var body: some View {
    HStack(spacing: Space.lg) {
      preview
        .frame(width: AvatarSize.xl, height: AvatarSize.xl)
        .catbirdClip(.md)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.sm) {
        PhotosPicker(selection: $selection, matching: .images) {
          Label {
            if hasImage {
              Text("Change Photo", comment: "Button to replace a list's avatar image.")
            } else {
              Text("Choose Photo", comment: "Button to pick an avatar image for a list.")
            }
          } icon: {
            Image(systemName: "photo")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .sm))

        if localImage != nil, let onRemove {
          Button(role: .destructive, action: onRemove) {
            Text("Remove Photo", comment: "Button to remove the avatar image picked for a list.")
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
          .tint(theme.semantic(.danger))
        }
      }

      Spacer(minLength: 0)
    }
    .padding(.vertical, Space.xs)
  }

  @ViewBuilder
  private var preview: some View {
    if let localImage {
      Image(platformImage: localImage)
        .resizable()
        .scaledToFill()
    } else if let remoteURL {
      LazyImage(url: remoteURL) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          placeholder
        }
      }
    } else {
      placeholder
    }
  }

  private var placeholder: some View {
    ZStack {
      theme.surface(.elevated)
      Image(systemName: purpose.symbolName)
        .catbirdSymbol(.row, weight: .semibold)
        .foregroundStyle(theme.hue(purpose.hue).ink)
    }
  }
}

// MARK: - Visibility Footer

/// Section footer explaining that lists are public records.
struct ListVisibilityFooter: View {
  let purpose: AppBskyGraphDefs.ListPurpose

  var body: some View {
    switch purpose {
    case .appbskygraphdefsmodlist:
      Text(
        "Lists are public. Anyone on Bluesky can see this list, who’s on it, and subscribe to it.",
        comment: "Footer explaining that a moderation list and its members are publicly visible."
      )
    default:
      Text(
        "Lists are public. Anyone on Bluesky can see this list and who’s on it. To share a group of people with newcomers, make a starter pack.",
        comment: "Footer explaining that a people list and its members are publicly visible, and pointing to starter packs."
      )
    }
  }
}

// MARK: - Image Loading

enum ListAvatarImageLoader {
  /// Loads a picked photo, scaled down so its longest side is at most 1000pt.
  static func load(_ item: PhotosPickerItem) async throws -> (image: PlatformImage, data: Data)? {
    guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
    let resized = await ImageProcessor.resizeImageData(data, maxSize: 1000) ?? data
    guard let image = PlatformImage(data: resized) else { return nil }
    return (image, resized)
  }
}
