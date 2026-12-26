//
//  LinkCreationDialog.swift
//  Catbird
//
//  The composer's sheet for putting a link on words in a post.
//

import SwiftUI

/// What someone has typed as the address of a link.
enum ComposerLinkAddress: Equatable {
  case empty
  case invalid
  case valid(URL)

  init(_ text: String) {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      self = .empty
      return
    }
    guard let url = RichTextFacetUtils.validateAndStandardizeURL(text), Self.isWebAddress(url) else {
      self = .invalid
      return
    }
    self = .valid(url)
  }

  var url: URL? {
    guard case .valid(let url) = self else { return nil }
    return url
  }

  /// "example" is still being typed, and "someone@example.com" is an email address.
  private static func isWebAddress(_ url: URL) -> Bool {
    guard url.user() == nil, let host = url.host() else { return false }
    let names = host.split(separator: ".", omittingEmptySubsequences: false)
    return names.count > 1 && !names.contains("")
  }
}

/// Asks where a link leads and, when no words are selected in the post, what it should say.
struct LinkCreationDialog: View {
  let selectedText: String
  let onComplete: (URL, String?) -> Void
  let onCancel: () -> Void

  private enum Field {
    case address, displayText
  }

  @Environment(\.catbirdTheme) private var theme
  @FocusState private var focusedField: Field?
  @State private var addressText = ""
  @State private var displayText = ""
  @State private var showsAddressError = false

  private var address: ComposerLinkAddress { ComposerLinkAddress(addressText) }

  private var addressError: String? {
    guard showsAddressError, address == .invalid else { return nil }
    return String(
      localized: "Enter a full web address, like https://example.com.",
      comment: "Validation error when custom PDS URL is malformed."
    )
  }

  /// What the link says in the post: the chosen words, or the site's name.
  private var linkedWords: String {
    if !selectedText.isEmpty { return selectedText }
    if !displayText.isEmpty { return displayText }
    return address.url?.host() ?? addressText
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          if selectedText.isEmpty {
            addressField
            displayTextField
            if address.url != nil {
              preview(title: Text("Preview"))
            }
          } else {
            preview(title: Text("Selected Text"))
            addressField
          }
        }
        .padding(Space.lg)
      }
      .navigationTitle("Create Link")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark", action: onCancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Add Link", action: addLink)
            .disabled(address.url == nil)
        }
      }
    }
    .catbirdSheetChrome()
    .onAppear {
      // The keyboard waits until the sheet has finished rising.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        focusedField = .address
      }
    }
    .onChange(of: addressText) {
      showsAddressError = false
    }
    .onChange(of: focusedField) { previous, _ in
      if previous == .address { showsAddressError = true }
    }
  }

  // MARK: - Fields

  private var addressField: some View {
    labeled(Text("Link URL")) {
      addressInput
        .focused($focusedField, equals: .address)
    }
  }

  @ViewBuilder
  private var addressInput: some View {
    let prompt = "https://example.com"
    let label = String(localized: "Link URL")
    #if os(iOS)
      CatbirdTextField(
        text: $addressText, prompt: prompt, label: label, leadingSystemImage: "link",
        validationError: addressError, autocorrectionDisabled: true, keyboardType: .URL,
        textContentType: .URL, autocapitalization: .never, onSubmit: addLink
      )
    #else
      CatbirdTextField(
        text: $addressText, prompt: prompt, label: label, leadingSystemImage: "link",
        validationError: addressError, autocorrectionDisabled: true, onSubmit: addLink
      )
    #endif
  }

  private var displayTextField: some View {
    labeled(Text("Display Text")) {
      CatbirdTextField(
        text: $displayText,
        prompt: String(
          localized: "Optional custom text", comment: "Placeholder for optional custom link display text"),
        label: String(localized: "Display Text"),
        onSubmit: addLink
      )
      .focused($focusedField, equals: .displayText)
    }
  }

  // MARK: - Preview

  /// The words as they will read in the post, with the address once there is one.
  private func preview(title: Text) -> some View {
    labeled(title) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(verbatim: linkedWords)
          .appFont(AppTextRole.body)
          .foregroundStyle(address.url == nil ? theme.text(.primary) : theme.accentText)
          .lineLimit(4)
        if let url = address.url {
          Text(verbatim: url.absoluteString)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(2)
            .truncationMode(.middle)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Space.lg)
      .catbirdCard(.embed)
      .accessibilityElement(children: .combine)
    }
  }

  private func labeled(_ title: Text, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      title
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
      content()
    }
  }

  private func addLink() {
    guard let url = address.url else {
      showsAddressError = true
      focusedField = .address
      return
    }
    onComplete(url, linkedWords)
  }
}
