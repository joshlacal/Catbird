import SwiftUI

/// Adds someone or something a picker found, or takes it back out: a plus until it is in, then a
/// check.
struct PickerToggleButton: View {
  let name: String
  let isIncluded: Bool
  var isLoading = false
  var size: CatbirdButtonSize = .sm
  let action: () -> Void

  var body: some View {
    CatbirdIconButton(
      systemImage: isIncluded ? "checkmark" : "plus",
      label: isIncluded ? PickerButtonLabel.remove(name) : PickerButtonLabel.add(name),
      kind: isIncluded ? .primary : .tonal,
      size: size,
      isLoading: isLoading,
      action: action
    )
  }
}

/// Takes someone or something out of what a picker has gathered so far. Nothing is saved yet, so
/// the button is not red.
struct PickerRemoveButton: View {
  let name: String
  let action: () -> Void

  var body: some View {
    CatbirdIconButton(
      systemImage: "xmark",
      label: PickerButtonLabel.remove(name),
      kind: .muted,
      size: .sm,
      action: action
    )
  }
}

private enum PickerButtonLabel {
  static func add(_ name: String) -> Text {
    Text(
      "Add \(name)",
      comment: """
        Accessibility label on the button that adds a person or feed to a list or starter pack. Placeholder is their \
        name.
        """
    )
  }

  static func remove(_ name: String) -> Text {
    Text(
      "Remove \(name)",
      comment: """
        Accessibility label on the button that takes a person or feed out of a list, starter pack or Circle. \
        Placeholder is their name.
        """
    )
  }
}
