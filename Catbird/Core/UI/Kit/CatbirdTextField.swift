//
//  CatbirdTextField.swift
//  Catbird
//
//  Single-line text input and search field aligned with Catbird design tokens.
//  Features smooth continuous rounding (Radius.lg default, configurable up to Radius.xl /
//  Radius.capsule for concentric hero contexts), ControlHeight.lg presence with generous
//  Space.lg x Space.md padding, CatbirdTheme elevated surfaces/borders, animated focus ring,
//  inline semantic danger validation message, and >=44pt clear button hit target.
//

import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Corner silhouette for `CatbirdTextField`.
/// Defaults to `.rounded(.lg)` (16pt continuous squircle) and supports `.rounded(.xl)`
/// or `.capsule` to stay concentric with rounded glass cards and capsule CTAs.
enum CatbirdTextFieldShape: Equatable, Sendable {
  case rounded(Radius)
  case capsule
}

struct CatbirdTextField: View {
  @Binding var text: String
  var prompt: String
  /// VoiceOver label; defaults to `prompt`.
  var label: String?
  var leadingSystemImage: String?
  var validationError: String?
  var isDisabled: Bool
  var isSecure: Bool
  var autocorrectionDisabled: Bool
  var shape: CatbirdTextFieldShape
  var elevation: Elevation
  #if os(iOS)
  var keyboardType: UIKeyboardType
  var textContentType: UITextContentType?
  var autocapitalization: TextInputAutocapitalization?
  #endif
  var submitLabel: SubmitLabel
  var onSubmit: (() -> Void)?

  @FocusState private var isFocused: Bool
  @Environment(\.catbirdTheme) private var theme

  private var hasError: Bool { validationError != nil }

  #if os(iOS)
  init(
    text: Binding<String>,
    prompt: String,
    label: String? = nil,
    leadingSystemImage: String? = nil,
    validationError: String? = nil,
    isDisabled: Bool = false,
    isSecure: Bool = false,
    autocorrectionDisabled: Bool = false,
    shape: CatbirdTextFieldShape = .rounded(.lg),
    elevation: Elevation = .flat,
    keyboardType: UIKeyboardType = .default,
    textContentType: UITextContentType? = nil,
    autocapitalization: TextInputAutocapitalization? = nil,
    submitLabel: SubmitLabel = .done,
    onSubmit: (() -> Void)? = nil
  ) {
    self._text = text
    self.prompt = prompt
    self.label = label
    self.leadingSystemImage = leadingSystemImage
    self.validationError = validationError
    self.isDisabled = isDisabled
    self.isSecure = isSecure
    self.autocorrectionDisabled = autocorrectionDisabled
    self.shape = shape
    self.elevation = elevation
    self.keyboardType = keyboardType
    self.textContentType = textContentType
    self.autocapitalization = autocapitalization
    self.submitLabel = submitLabel
    self.onSubmit = onSubmit
  }
  #else
  init(
    text: Binding<String>,
    prompt: String,
    label: String? = nil,
    leadingSystemImage: String? = nil,
    validationError: String? = nil,
    isDisabled: Bool = false,
    isSecure: Bool = false,
    autocorrectionDisabled: Bool = false,
    shape: CatbirdTextFieldShape = .rounded(.lg),
    elevation: Elevation = .flat,
    submitLabel: SubmitLabel = .done,
    onSubmit: (() -> Void)? = nil
  ) {
    self._text = text
    self.prompt = prompt
    self.label = label
    self.leadingSystemImage = leadingSystemImage
    self.validationError = validationError
    self.isDisabled = isDisabled
    self.isSecure = isSecure
    self.autocorrectionDisabled = autocorrectionDisabled
    self.shape = shape
    self.elevation = elevation
    self.submitLabel = submitLabel
    self.onSubmit = onSubmit
  }
  #endif

  private var leadingIconColor: Color {
    if hasError {
      return theme.semantic(.danger)
    }
    if isFocused {
      return theme.accentChrome
    }
    return theme.text(.secondary)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.md) {
        if let leadingSystemImage {
          Image(systemName: leadingSystemImage)
            .catbirdSymbol(.row, weight: .medium)
            .foregroundStyle(leadingIconColor)
            .frame(minWidth: AvatarSize.xs)
            .accessibilityHidden(true)
        }

        inputField
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .focused($isFocused)
          .autocorrectionDisabled(autocorrectionDisabled)
          .modifier(platformInputModifier)
          .submitLabel(submitLabel)
          .onSubmit {
            self.onSubmit?()
          }

        if !text.isEmpty && !isDisabled {
          Button {
            Self.triggerClearHaptic()
            self.text = ""
            self.isFocused = true
          } label: {
            Image(systemName: "xmark.circle.fill")
              .catbirdSymbol(.compact)
              .foregroundStyle(theme.text(.secondary))
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .padding(.trailing, -Space.sm)
          .padding(.vertical, -Space.md)
          .accessibilityLabel("Clear Text")
        }
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
      .frame(minHeight: ControlHeight.lg)
      .modifier(CatbirdTextFieldChromeModifier(shape: shape, isFocused: isFocused, hasError: hasError))
      .catbirdElevation(elevation)
      .opacity(isDisabled ? 0.45 : 1)
      .disabled(isDisabled)
      .catbirdAnimation(MotionIntent.instant, value: isFocused)
      .catbirdAnimation(MotionIntent.instant, value: hasError)

      if let validationError {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
          Image(systemName: "exclamationmark.circle.fill")
            .catbirdSymbol(.inline)
            .accessibilityHidden(true)
          Text(validationError)
            .appFont(AppTextRole.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(theme.semantic(.danger))
        .padding(.horizontal, Space.sm)
        .accessibilityElement(children: .combine)
      }
    }
  }

  @ViewBuilder private var inputField: some View {
    let fieldLabel = label ?? prompt
    let promptText = Text(prompt).foregroundStyle(theme.text(.secondary))
    if isSecure {
      SecureField(fieldLabel, text: $text, prompt: promptText)
    } else {
      TextField(fieldLabel, text: $text, prompt: promptText)
    }
  }

  private var platformInputModifier: PlatformTextFieldInputModifier {
    #if os(iOS)
    return PlatformTextFieldInputModifier(
      keyboardType: keyboardType,
      textContentType: textContentType,
      autocapitalization: autocapitalization
    )
    #else
    return PlatformTextFieldInputModifier()
    #endif
  }

  private static func triggerClearHaptic() {
    #if os(iOS)
    PlatformHaptics.light()
    #endif
  }
}

private struct CatbirdTextFieldChromeModifier: ViewModifier {
  let shape: CatbirdTextFieldShape
  let isFocused: Bool
  let hasError: Bool

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  private var increased: Bool { theme.isHighContrast || contrast == .increased }

  private var borderColor: Color {
    if hasError {
      return theme.semantic(.danger)
    }
    if isFocused {
      return theme.accentChrome
    }
    return theme.border(.prominent)
  }

  private var borderWidth: CGFloat {
    (hasError || isFocused || increased) ? 1.5 : 1
  }

  private var focusHaloColor: Color {
    (hasError ? theme.semantic(.danger) : theme.accentChrome).opacity(0.28)
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    switch shape {
    case .rounded(let radius):
      applyChrome(to: content, using: radius.shape)
    case .capsule:
      applyChrome(to: content, using: Radius.capsule)
    }
  }

  private func applyChrome<S: InsettableShape>(to content: Content, using insettableShape: S) -> some View {
    content
      .background(insettableShape.fill(theme.surface(.elevated)))
      .overlay {
        insettableShape.strokeBorder(borderColor, lineWidth: borderWidth)
      }
      .overlay {
        if isFocused {
          insettableShape
            .stroke(focusHaloColor, lineWidth: 2)
            .padding(-Space.hairline)
        }
      }
  }
}

extension View {
  /// `CatbirdTextField`'s fill, border and focus ring, for an input it cannot hold, such as a
  /// `TextEditor`.
  func catbirdTextFieldChrome(isFocused: Bool, hasError: Bool = false) -> some View {
    modifier(
      CatbirdTextFieldChromeModifier(shape: .rounded(.lg), isFocused: isFocused, hasError: hasError)
    )
    .catbirdAnimation(MotionIntent.instant, value: isFocused)
    .catbirdAnimation(MotionIntent.instant, value: hasError)
  }
}

private struct PlatformTextFieldInputModifier: ViewModifier {
  #if os(iOS)
  let keyboardType: UIKeyboardType
  let textContentType: UITextContentType?
  let autocapitalization: TextInputAutocapitalization?
  #endif

  func body(content: Content) -> some View {
    #if os(iOS)
    content
      .keyboardType(keyboardType)
      .textContentType(textContentType)
      .textInputAutocapitalization(autocapitalization)
    #else
    content
      .textFieldStyle(.plain)
    #endif
  }
}

/// Non-native search field primitive for inline search contexts (composers, pickers, sheets).
/// For root navigation lists, prefer native SwiftUI `.searchable(...)`.
struct CatbirdSearchField: View {
  @Binding var text: String
  var prompt: String = "Search"
  var isDisabled: Bool = false
  var onSubmit: (() -> Void)?
  var onCancel: (() -> Void)?

  var body: some View {
    HStack(spacing: Space.sm) {
      CatbirdTextField(
        text: $text,
        prompt: prompt,
        leadingSystemImage: "magnifyingglass",
        isDisabled: isDisabled,
        autocorrectionDisabled: true,
        submitLabel: .search,
        onSubmit: onSubmit
      )
      if let onCancel, !text.isEmpty {
        Button("Cancel", action: onCancel)
          .buttonStyle(.catbird(.quiet, size: .sm))
      }
    }
  }
}

#Preview("Text fields") {
  VStack(spacing: Space.md) {
    CatbirdTextField(
      text: .constant(""),
      prompt: "Handle or email",
      leadingSystemImage: "at"
    )
    CatbirdTextField(
      text: .constant("alice.bsky.social"),
      prompt: "Handle",
      leadingSystemImage: "at",
      validationError: "Couldn't resolve that handle."
    )
    CatbirdSearchField(text: .constant("catbird"), prompt: "Search feeds", onCancel: {})
  }
  .padding(Space.screenMargin)
}
