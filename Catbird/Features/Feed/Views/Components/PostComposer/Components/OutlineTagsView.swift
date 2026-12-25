import SwiftUI

/// The rules for hashtags that travel with a post without showing in its text.
enum ComposerOutlineTag {
  /// What the post record allows: this many tags, each of this length.
  static let maxTags = 8
  static let maxGraphemes = 64
  static let maxBytes = 640

  enum Entry: Equatable {
    case empty
    case tooLong
    case alreadyAdded
    case ready(String)
  }

  /// What adding the typed text to these tags would do.
  static func entry(_ text: String, in tags: [String]) -> Entry {
    let tag = normalized(text)
    guard tag.unicodeScalars.contains(where: { !$0.properties.isDefaultIgnorableCodePoint }) else {
      return .empty
    }
    guard tag.count <= maxGraphemes, tag.utf8.count <= maxBytes else { return .tooLong }
    return tags.contains { $0.lowercased() == tag } ? .alreadyAdded : .ready(tag)
  }

  /// Without the "#", which Japanese keyboards also type at full width, and without spaces.
  private static func normalized(_ text: String) -> String {
    text.filter { !$0.isWhitespace && $0 != "#" && $0 != "＃" }.lowercased()
  }
}

/// The composer's sheet for hashtags that travel with a post without showing in its text.
struct OutlineTagsView: View {
  @Binding var tags: [String]

  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @FocusState private var isFieldFocused: Bool
  @State private var newTag = ""
  @State private var showsDuplicateError = false
  @State private var rowWidth: CGFloat = .infinity

  private var entry: ComposerOutlineTag.Entry { ComposerOutlineTag.entry(newTag, in: tags) }
  private var isFull: Bool { tags.count >= ComposerOutlineTag.maxTags }

  private var reduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var fieldError: String? {
    if entry == .tooLong {
      return String(
        localized: "Maximum \(ComposerOutlineTag.maxGraphemes) characters",
        comment: "Validation message when hashtag exceeds character limit")
    }
    if entry == .alreadyAdded, showsDuplicateError {
      return String(localized: "This hashtag already exists")
    }
    return nil
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.md) {
          entryRow
          explanation
          if !tags.isEmpty {
            chips
          }
        }
        .padding(Space.lg)
      }
      .navigationTitle("Hashtags")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", action: finish)
        }
      }
    }
    .onAppear {
      // The keyboard waits until the sheet has finished rising.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        isFieldFocused = !isFull
      }
    }
    .onChange(of: newTag) {
      showsDuplicateError = false
    }
  }

  // MARK: - Adding

  private var entryRow: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
      : AnyLayout(HStackLayout(alignment: .top, spacing: Space.sm))
    return layout {
      field
        .focused($isFieldFocused)
      Button("Add", action: add)
        .buttonStyle(.catbird(.primary, size: .lg))
        .disabled(isFull || entry == .empty || entry == .tooLong)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      rowWidth = $0
    }
  }

  @ViewBuilder
  private var field: some View {
    let prompt = String(localized: "Add hashtag")
    #if os(iOS)
      CatbirdTextField(
        text: $newTag, prompt: prompt, leadingSystemImage: "number", validationError: fieldError,
        isDisabled: isFull, autocorrectionDisabled: true, autocapitalization: .never,
        submitLabel: .return, onSubmit: add
      )
    #else
      CatbirdTextField(
        text: $newTag, prompt: prompt, leadingSystemImage: "number", validationError: fieldError,
        isDisabled: isFull, autocorrectionDisabled: true, submitLabel: .return, onSubmit: add
      )
    #endif
  }

  private var explanation: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.md) {
      Group {
        if isFull {
          Text(
            "Maximum \(ComposerOutlineTag.maxTags) hashtags allowed",
            comment: "Validation message when maximum number of hashtags is reached")
        } else {
          Text("These won’t be visible on the Bluesky app but will be indexed by feeds.")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if !tags.isEmpty {
        Text(verbatim: "\(tags.count.formatted(.number))/\(ComposerOutlineTag.maxTags.formatted(.number))")
          .monospacedDigit()
          .foregroundStyle(
            tags.count > ComposerOutlineTag.maxTags ? theme.semantic(.danger) : theme.text(.secondary)
          )
          .accessibilityLabel(Text("\(tags.count) of \(ComposerOutlineTag.maxTags)"))
      }
    }
    .appFont(AppTextRole.footnote)
    .foregroundStyle(theme.text(.secondary))
  }

  private func add() {
    addTypedTag()
    // Return closes the keyboard, but the next hashtag usually follows.
    isFieldFocused = !isFull
  }

  /// A hashtag that was typed but not added yet counts too.
  private func finish() {
    addTypedTag()
    dismiss()
  }

  private func addTypedTag() {
    switch entry {
    case .ready(let tag) where !isFull:
      Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) { tags.append(tag) }
      newTag = ""
    case .alreadyAdded:
      showsDuplicateError = true
    case .ready, .empty, .tooLong:
      break
    }
  }

  // MARK: - Added

  private var chips: some View {
    FlowLayout(horizontalSpacing: Space.sm, verticalSpacing: 0) {
      ForEach(tags, id: \.self) { tag in
        CatbirdChip(title: Text(verbatim: "#\(tag)"), systemImage: "xmark.circle.fill") {
          remove(tag)
        }
        .frame(maxWidth: rowWidth)
        .accessibilityLabel(Text("Remove hashtag \(tag)", comment: "Accessibility label to remove a hashtag chip"))
      }
    }
  }

  private func remove(_ tag: String) {
    Motion.withAnimation(MotionIntent.exit, reduceMotion: reduceMotion) {
      tags.removeAll { $0 == tag }
    }
  }
}
