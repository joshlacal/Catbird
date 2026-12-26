import Petrel
import SwiftUI

/// Someone to add, remove or follow, and the control that does it. Looks like the person rows in
/// Search, and the picture follows the reader's moderation settings the same way.
struct PersonPickerRow<Person: ProfileDisplayable & ModerationAccountSubject, Control: View>: View {
  let person: Person
  var about: String?
  var onOpen: (() -> Void)?
  /// A button with a title, such as Follow, goes below the person at accessibility text sizes. A
  /// round one always fits beside them.
  var hasTitledControl = false
  @ViewBuilder let control: Control

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let layout =
      hasTitledControl && dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.md))
      : AnyLayout(HStackLayout(spacing: Space.md))
    layout {
      if let onOpen {
        Button(action: onOpen) { identity }
          .buttonStyle(.plain)
      } else {
        identity
      }
      control
    }
    .padding(.vertical, Space.xs)
  }

  private var identity: some View {
    HStack(alignment: .top, spacing: Space.md) {
      AsyncProfileImage(
        url: person.finalAvatarURL(),
        displayName: person.displayName,
        handle: person.handle.description,
        size: AvatarSize.lg,
        did: person.did.didString(),
        labels: person.moderationLabels
      )
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: person.pickerName)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(nameLines)
        if person.pickerName != handle {
          Text(verbatim: handle)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(nameLines)
        }
        if let about = InlineSuggestedFollowsCard.normalizedBio(about) {
          Text(verbatim: about)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
        }
      }
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, minHeight: AvatarSize.lg, alignment: .leading)
    }
    .contentShape(Rectangle())
  }

  private var handle: String { "@\(person.handle)" }

  private var nameLines: Int? { dynamicTypeSize.isAccessibilitySize ? nil : 1 }
}

extension ProfileDisplayable {
  /// Their name, or the handle of someone who has not set one.
  var pickerName: String {
    let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return name.isEmpty ? "@\(handle)" : name
  }
}
