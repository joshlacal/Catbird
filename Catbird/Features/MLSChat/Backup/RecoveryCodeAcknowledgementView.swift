import SwiftUI

// MARK: - Two-Group Spot-Check Model

/// Selects two distinct 4-character groups from a 40-character recovery code and validates
/// user input case-insensitively without ever logging code contents.
struct RecoveryCodeSpotCheck: Equatable, Sendable {
  enum SlotValidation: Equatable, Sendable {
    case incomplete
    case matched
    case mismatch
  }

  let groups: [String]
  /// 0-based index of the first challenged group (`firstIndex < secondIndex`).
  let firstIndex: Int
  /// 0-based index of the second challenged group (`firstIndex < secondIndex`).
  let secondIndex: Int

  /// 1-based group number shown to the user (e.g. 3 for Group 3).
  var firstGroupNumber: Int { firstIndex + 1 }
  /// 1-based group number shown to the user (e.g. 8 for Group 8).
  var secondGroupNumber: Int { secondIndex + 1 }

  var firstExpectedGroup: String { groups[firstIndex] }
  var secondExpectedGroup: String { groups[secondIndex] }

  init?(code: String) {
    var rng = SystemRandomNumberGenerator()
    self.init(code: code, using: &rng)
  }

  init?<G: RandomNumberGenerator>(code: String, using rng: inout G) {
    let parsedGroups = RecoveryCodeFormatting.format10x4Groups(code)
    guard parsedGroups.count >= 2 else { return nil }

    let firstPick = Int.random(in: 0..<parsedGroups.count, using: &rng)
    let remainingPick = Int.random(in: 0..<(parsedGroups.count - 1), using: &rng)
    let secondPick = remainingPick >= firstPick ? remainingPick + 1 : remainingPick

    self.groups = parsedGroups
    self.firstIndex = min(firstPick, secondPick)
    self.secondIndex = max(firstPick, secondPick)
  }

  init?(code: String, firstIndex: Int, secondIndex: Int) {
    let parsedGroups = RecoveryCodeFormatting.format10x4Groups(code)
    guard parsedGroups.count >= 2,
          firstIndex >= 0, firstIndex < parsedGroups.count,
          secondIndex >= 0, secondIndex < parsedGroups.count,
          firstIndex != secondIndex
    else {
      return nil
    }
    self.groups = parsedGroups
    self.firstIndex = min(firstIndex, secondIndex)
    self.secondIndex = max(firstIndex, secondIndex)
  }

  func validateFirst(_ input: String) -> SlotValidation {
    Self.validate(input: input, expected: firstExpectedGroup)
  }

  func validateSecond(_ input: String) -> SlotValidation {
    Self.validate(input: input, expected: secondExpectedGroup)
  }

  func isSatisfied(firstInput: String, secondInput: String) -> Bool {
    validateFirst(firstInput) == .matched && validateSecond(secondInput) == .matched
  }

  func mismatchMessage(firstInput: String, secondInput: String) -> String? {
    let firstMismatch = validateFirst(firstInput) == .mismatch
    let secondMismatch = validateSecond(secondInput) == .mismatch

    switch (firstMismatch, secondMismatch) {
    case (true, true):
      return String(
        localized: "Groups \(firstGroupNumber) and \(secondGroupNumber) don’t match your recovery code. Check your saved copy or view the code again."
      )
    case (true, false):
      return String(
        localized: "Group \(firstGroupNumber) doesn’t match your recovery code. Check your saved copy or view the code again."
      )
    case (false, true):
      return String(
        localized: "Group \(secondGroupNumber) doesn’t match your recovery code. Check your saved copy or view the code again."
      )
    case (false, false):
      return nil
    }
  }

  private static func validate(input: String, expected: String) -> SlotValidation {
    let cleaned = RecoveryCodeFormatting.cleanInput(input)
    guard cleaned.count >= expected.count else {
      return .incomplete
    }
    return cleaned == expected ? .matched : .mismatch
  }
}

// MARK: - Shared Recovery Code Acknowledgement View

@MainActor
struct RecoveryCodeAcknowledgementView: View {
  enum Presentation: Equatable, Sendable {
    case sheet
    case inline
  }

  enum Phase: Equatable, Sendable {
    case display
    case verify
  }

  private enum VerificationField: Hashable {
    case first
    case second
  }

  let code: String
  var accountHandle: String = ""
  var accountDid: String = ""
  var presentation: Presentation = .sheet
  var headerTitle: String = String(localized: "Save this 40-character recovery code")
  var headerMessage: String = String(
    localized: "You won't be able to view this code again after closing. Keep it in a password manager or printed copy."
  )
  var codeAccessibilityIdentifier: String = "labyrinth-generated-recovery-code"
  var acknowledgeButtonTitle: String = String(localized: "I Saved This Recovery Code")
  var acknowledgeAccessibilityIdentifier: String = "labyrinth-acknowledge-generated-recovery-code"
  var requiresDeviceSafetyConfirmation: Bool = false
  var deviceSafetyToggleLabel: String = String(
    localized: "I removed or secured every device I no longer control"
  )
  var deviceSafetyExplanation: String? = nil
  var deviceSafetyAccessibilityIdentifier: String = "labyrinth-confirm-revoked-device-secured"
  @Binding var confirmedDeviceSafety: Bool
  var isWorking: Bool = false
  var errorMessage: String? = nil
  var onCopied: (() -> Void)? = nil
  let onAcknowledge: @MainActor () async -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var phase: Phase = .display
  @State private var spotCheck: RecoveryCodeSpotCheck?
  @State private var firstInput = ""
  @State private var secondInput = ""
  @State private var copiedFeedback = false
  @FocusState private var focusedField: VerificationField?

  init(
    code: String,
    accountHandle: String = "",
    accountDid: String = "",
    presentation: Presentation = .sheet,
    headerTitle: String = String(localized: "Save this 40-character recovery code"),
    headerMessage: String = String(
      localized: "You won't be able to view this code again after closing. Keep it in a password manager or printed copy."
    ),
    codeAccessibilityIdentifier: String = "labyrinth-generated-recovery-code",
    acknowledgeButtonTitle: String = String(localized: "I Saved This Recovery Code"),
    acknowledgeAccessibilityIdentifier: String = "labyrinth-acknowledge-generated-recovery-code",
    requiresDeviceSafetyConfirmation: Bool = false,
    deviceSafetyToggleLabel: String = String(
      localized: "I removed or secured every device I no longer control"
    ),
    deviceSafetyExplanation: String? = nil,
    deviceSafetyAccessibilityIdentifier: String = "labyrinth-confirm-revoked-device-secured",
    confirmedDeviceSafety: Binding<Bool> = .constant(true),
    isWorking: Bool = false,
    errorMessage: String? = nil,
    onCopied: (() -> Void)? = nil,
    onAcknowledge: @escaping @MainActor () async -> Void
  ) {
    self.code = code
    self.accountHandle = accountHandle
    self.accountDid = accountDid
    self.presentation = presentation
    self.headerTitle = headerTitle
    self.headerMessage = headerMessage
    self.codeAccessibilityIdentifier = codeAccessibilityIdentifier
    self.acknowledgeButtonTitle = acknowledgeButtonTitle
    self.acknowledgeAccessibilityIdentifier = acknowledgeAccessibilityIdentifier
    self.requiresDeviceSafetyConfirmation = requiresDeviceSafetyConfirmation
    self.deviceSafetyToggleLabel = deviceSafetyToggleLabel
    self.deviceSafetyExplanation = deviceSafetyExplanation
    self.deviceSafetyAccessibilityIdentifier = deviceSafetyAccessibilityIdentifier
    self._confirmedDeviceSafety = confirmedDeviceSafety
    self.isWorking = isWorking
    self.errorMessage = errorMessage
    self.onCopied = onCopied
    self.onAcknowledge = onAcknowledge
    self._spotCheck = State(initialValue: RecoveryCodeSpotCheck(code: code))
  }

  private var stackSpacing: CGFloat {
    presentation == .sheet ? Space.lg : Space.md
  }

  private var primaryButtonSize: CatbirdButtonSize {
    presentation == .sheet ? .lg : .md
  }

  private var secondaryButtonSize: CatbirdButtonSize {
    presentation == .sheet ? .md : .sm
  }

  private var isSpotCheckSatisfied: Bool {
    guard let spotCheck else { return true }
    return spotCheck.isSatisfied(firstInput: firstInput, secondInput: secondInput)
  }

  private var mismatchFeedback: String? {
    spotCheck?.mismatchMessage(firstInput: firstInput, secondInput: secondInput)
  }

  private var canAcknowledge: Bool {
    isSpotCheckSatisfied
      && !isWorking
      && (!requiresDeviceSafetyConfirmation || confirmedDeviceSafety)
  }

  private var shareFile: BackupRecoveryCodeFile {
    let fileText = RecoveryCodeFormatting.recoveryFileText(
      code: code,
      handle: accountHandle,
      accountDid: accountDid
    )
    return BackupRecoveryCodeFile(
      filename: "catbird-recovery-code.txt",
      text: fileText
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: stackSpacing) {
      switch phase {
      case .display:
        displayStepContent
      case .verify:
        verifyStepContent
      }
    }
    .onChange(of: code) { _, newCode in
      phase = .display
      spotCheck = RecoveryCodeSpotCheck(code: newCode)
      firstInput = ""
      secondInput = ""
      copiedFeedback = false
      focusedField = nil
    }
  }

  // MARK: - Step 1: Display Code

  private var displayStepContent: some View {
    VStack(alignment: .leading, spacing: stackSpacing) {
      displayHeader

      if let errorMessage {
        CatbirdNotice(tone: .danger, message: Text(errorMessage))
      }

      RecoveryCodeGridView(
        code: code,
        accessibilityIdentifier: codeAccessibilityIdentifier
      )

      exportActionsRow

      Button {
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          phase = .verify
        }
      } label: {
        Label(String(localized: "Continue to Verify"), systemImage: "checkmark.shield")
      }
      .buttonStyle(.catbird(.primary, size: primaryButtonSize, fullWidth: true))
      .frame(minHeight: ControlHeight.minHitTarget)
      .disabled(isWorking)
      .accessibilityIdentifier("labyrinth-recovery-code-continue-to-verify")
    }
  }

  @ViewBuilder
  private var displayHeader: some View {
    switch presentation {
    case .sheet:
      CatbirdNotice(
        tone: .warning,
        title: Text(headerTitle),
        message: Text(headerMessage)
      )
    case .inline:
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(headerTitle)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)

        Text(headerMessage)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  @ViewBuilder
  private var exportActionsRow: some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(spacing: Space.sm) {
        copyButton(fixedLabel: false)
        saveTextFileButton(fixedLabel: false)
      }
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) {
          copyButton(fixedLabel: true)
          saveTextFileButton(fixedLabel: true)
        }

        VStack(spacing: Space.sm) {
          copyButton(fixedLabel: false)
          saveTextFileButton(fixedLabel: false)
        }
      }
    }
  }

  private func copyButton(fixedLabel: Bool) -> some View {
    Button {
      BackupClipboard.copy(RecoveryCodeFormatting.format10x4(code))
      copiedFeedback = true
      onCopied?()
    } label: {
      Label(
        copiedFeedback ? String(localized: "Copied") : String(localized: "Copy Code"),
        systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
      )
      .fixedSize(horizontal: fixedLabel, vertical: false)
    }
    .buttonStyle(.catbird(.tonal, size: secondaryButtonSize, fullWidth: true))
    .frame(minHeight: ControlHeight.minHitTarget)
  }

  private func saveTextFileButton(fixedLabel: Bool) -> some View {
    ShareLink(
      item: shareFile,
      preview: SharePreview(
        String(localized: "Catbird Recovery Code"),
        image: Image(systemName: "key.fill")
      )
    ) {
      Label(String(localized: "Save / Print .txt"), systemImage: "square.and.arrow.up")
        .fixedSize(horizontal: fixedLabel, vertical: false)
    }
    .buttonStyle(.catbird(.outline, size: secondaryButtonSize, fullWidth: true))
    .frame(minHeight: ControlHeight.minHitTarget)
  }

  // MARK: - Step 2: Two-Group Spot-Check Verification

  private var verifyStepContent: some View {
    VStack(alignment: .leading, spacing: stackSpacing) {
      verifyHeader

      if let errorMessage {
        CatbirdNotice(tone: .danger, message: Text(errorMessage))
      }

      if let spotCheck {
        VStack(alignment: .leading, spacing: Space.md) {
          spotCheckField(
            groupNumber: spotCheck.firstGroupNumber,
            text: $firstInput,
            validation: spotCheck.validateFirst(firstInput),
            field: .first,
            submitLabel: .next,
            accessibilityIdentifier: "labyrinth-recovery-code-spot-check-first"
          ) {
            focusedField = .second
          }

          spotCheckField(
            groupNumber: spotCheck.secondGroupNumber,
            text: $secondInput,
            validation: spotCheck.validateSecond(secondInput),
            field: .second,
            submitLabel: .done,
            accessibilityIdentifier: "labyrinth-recovery-code-spot-check-second"
          ) {
            focusedField = nil
          }
        }

        if let mismatchFeedback {
          CatbirdNotice(tone: .danger, message: Text(mismatchFeedback))
            .accessibilityIdentifier("labyrinth-recovery-code-spot-check-error")
        }
      }

      Button {
        focusedField = nil
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          phase = .display
        }
      } label: {
        Label(String(localized: "View Code Again"), systemImage: "eye")
      }
      .buttonStyle(.catbird(.outline, size: secondaryButtonSize, fullWidth: true))
      .frame(minHeight: ControlHeight.minHitTarget)
      .disabled(isWorking)
      .accessibilityIdentifier("labyrinth-recovery-code-view-again")

      if requiresDeviceSafetyConfirmation {
        deviceSafetyConfirmationSection
      }

      Button {
        focusedField = nil
        Task { @MainActor in
          await onAcknowledge()
        }
      } label: {
        Label(acknowledgeButtonTitle, systemImage: "checkmark.shield.fill")
      }
      .buttonStyle(.catbird(.primary, size: primaryButtonSize, fullWidth: true, isLoading: isWorking))
      .frame(minHeight: ControlHeight.minHitTarget)
      .disabled(!canAcknowledge)
      .accessibilityIdentifier(acknowledgeAccessibilityIdentifier)
    }
  }

  @ViewBuilder
  private var verifyHeader: some View {
    let promptText: String = {
      guard let spotCheck else {
        return String(localized: "Confirm you saved your recovery code before continuing.")
      }
      return String(
        localized: "Enter Group \(spotCheck.firstGroupNumber) and Group \(spotCheck.secondGroupNumber) from your saved copy to confirm you recorded it."
      )
    }()

    VStack(alignment: .leading, spacing: Space.xs) {
      Text(String(localized: "Verify your recovery code"))
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.primary))
        .fixedSize(horizontal: false, vertical: true)

      Text(promptText)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func spotCheckField(
    groupNumber: Int,
    text: Binding<String>,
    validation: RecoveryCodeSpotCheck.SlotValidation,
    field: VerificationField,
    submitLabel: SubmitLabel,
    accessibilityIdentifier: String,
    onSubmit: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.xs) {
        Text(String(localized: "Group \(groupNumber)"))
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        if validation == .matched {
          Image(systemName: "checkmark.circle.fill")
            .catbirdSymbol(.inline, weight: .semibold)
            .foregroundStyle(catbirdTheme.semantic(.success))
            .accessibilityLabel(Text(String(localized: "Group \(groupNumber) matched")))
        }
      }

      BackupCodeTextField(
        text: text,
        prompt: String(localized: "Group \(groupNumber) (4 characters)"),
        label: String(localized: "Group \(groupNumber)"),
        leadingSystemImage: "key.fill",
        uppercase: true,
        isDisabled: isWorking,
        submitLabel: submitLabel,
        onSubmit: onSubmit
      )
      .focused($focusedField, equals: field)
      .accessibilityIdentifier(accessibilityIdentifier)
    }
  }

  @ViewBuilder
  private var deviceSafetyConfirmationSection: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      if presentation == .sheet {
        Toggle(deviceSafetyToggleLabel, isOn: $confirmedDeviceSafety)
          .appFont(AppTextRole.footnote)
          .padding(Space.md)
          .catbirdCard(.embed, radius: .md)
          .accessibilityIdentifier(deviceSafetyAccessibilityIdentifier)
      } else {
        Toggle(deviceSafetyToggleLabel, isOn: $confirmedDeviceSafety)
          .appFont(AppTextRole.footnote)
          .accessibilityIdentifier(deviceSafetyAccessibilityIdentifier)
      }

      if let deviceSafetyExplanation {
        Text(deviceSafetyExplanation)
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
