import SwiftUI

/// Compact segmented progress bar displayed at the top of onboarding steps.
struct OnboardingStepProgressBar: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  let activeStep: Int
  let totalSteps: Int

  var body: some View {
    HStack(spacing: Space.sm) {
      ForEach(0..<totalSteps, id: \.self) { index in
        Capsule(style: .continuous)
          .fill(index == activeStep ? catbirdTheme.accentChrome : catbirdTheme.border(.subtle))
          .frame(maxWidth: .infinity)
          .frame(height: Space.xs)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(
        "Step \(activeStep + 1) of \(totalSteps)",
        comment: "Accessibility label for onboarding step progress indicator."
      )
    )
  }
}

/// Small accent-colored camera badge anchored to the bottom-trailing corner of the onboarding avatar picker.
struct ProfileIdentityCameraBadge: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  let diameter: CGFloat
  let isLoading: Bool

  var body: some View {
    ZStack {
      Circle()
        .fill(catbirdTheme.accentChrome)

      if isLoading {
        ProgressView()
          .controlSize(.mini)
          .tint(catbirdTheme.onAccent)
      } else {
        Image(systemName: "camera.fill")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(catbirdTheme.onAccent)
      }
    }
    .frame(width: diameter, height: diameter)
    .overlay {
      Circle()
        .strokeBorder(catbirdTheme.surface(.canvas), lineWidth: Space.hairline)
    }
    .accessibilityHidden(true)
  }
}

/// Translucent frosted glass form card housing the Display Name and Bio fields with tabular counters.
struct ProfileIdentityFormCard: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  @Binding var displayName: String
  @Binding var bio: String
  let isDisabled: Bool
  @FocusState.Binding var focusedField: OnboardingProfileIdentityField?

  var body: some View {
    VStack(spacing: 0) {
      displayNameSection
      CatbirdHairline(extent: .fullWidth)
      bioSection
    }
    .catbirdGlass(.regular, in: Radius.md.shape)
    .overlay {
      Radius.md.shape
        .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
    }
  }

  private var displayNameSection: some View {
    let limit = OnboardingProfileRecordWriter.displayNameMaxLength
    return VStack(alignment: .leading, spacing: Space.sm) {
      fieldHeader(
        title: "Display Name",
        count: displayName.count,
        limit: limit,
        counterID: "onboarding.profileIdentity.displayNameCounter"
      )

      TextField("Your name", text: $displayName)
        .appFont(AppTextRole.body)
        .foregroundStyle(catbirdTheme.text(.primary))
        .textFieldStyle(.plain)
        .submitLabel(.next)
        .focused($focusedField, equals: .displayName)
        .disabled(isDisabled)
        .onSubmit {
          focusedField = .bio
        }
        .onChange(of: displayName) { _, newValue in
          if newValue.count > limit {
            displayName = String(newValue.prefix(limit))
          }
        }
        .accessibilityLabel("Display Name")
        .accessibilityIdentifier("onboarding.profileIdentity.displayNameField")
    }
    .padding(Space.lg)
  }

  private var bioSection: some View {
    let limit = OnboardingProfileRecordWriter.bioMaxLength
    return VStack(alignment: .leading, spacing: Space.sm) {
      fieldHeader(
        title: "Bio",
        count: bio.count,
        limit: limit,
        counterID: "onboarding.profileIdentity.bioCounter"
      )

      TextField("Tell people a little about yourself", text: $bio, axis: .vertical)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.primary))
        .textFieldStyle(.plain)
        .lineLimit(3...6)
        .focused($focusedField, equals: .bio)
        .disabled(isDisabled)
        .onChange(of: bio) { _, newValue in
          if newValue.count > limit {
            bio = String(newValue.prefix(limit))
          }
        }
        .accessibilityLabel("Bio")
        .accessibilityIdentifier("onboarding.profileIdentity.bioField")
    }
    .padding(Space.lg)
  }

  private func fieldHeader(
    title: LocalizedStringKey,
    count: Int,
    limit: Int,
    counterID: String
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Text(title)
        .appFont(AppTextRole.footnote.weight(.medium))
        .foregroundStyle(catbirdTheme.text(.secondary))
      Spacer(minLength: Space.sm)
      Text(
        "\(count) / \(limit)",
        comment: "Character counter showing current length and maximum limit."
      )
      .appFont(AppTextRole.caption2.weight(.medium))
      .monospacedDigit()
      .foregroundStyle(
        count > limit ? catbirdTheme.semantic(.danger) : catbirdTheme.text(.secondary)
      )
      .accessibilityIdentifier(counterID)
    }
  }
}

/// Focus target for the Profile Identity form fields.
enum OnboardingProfileIdentityField: Hashable {
  case displayName
  case bio
}
