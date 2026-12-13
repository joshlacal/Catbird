import SwiftUI

// MARK: - Two-Group Spot-Check Challenge

/// Immutable two-group spot-check challenge derived from a 10x4 recovery code.
/// Keeps the same two challenge indices for the lifetime of a pending receipt so
/// returning to view the code does not move the verification targets.
struct RecoveryCodeSpotCheck: Equatable, Sendable {
  let groups: [String]
  let firstIndex: Int
  let secondIndex: Int

  var firstGroupNumber: Int { firstIndex + 1 }
  var secondGroupNumber: Int { secondIndex + 1 }

  var firstExpectedChunk: String {
    guard groups.indices.contains(firstIndex) else { return "" }
    return groups[firstIndex]
  }

  var secondExpectedChunk: String {
    guard groups.indices.contains(secondIndex) else { return "" }
    return groups[secondIndex]
  }

  init?(code: String, firstIndex: Int, secondIndex: Int) {
    let parsedGroups = RecoveryCodeFormatting.format10x4Groups(code)
    guard parsedGroups.count >= 2,
      parsedGroups.indices.contains(firstIndex),
      parsedGroups.indices.contains(secondIndex),
      firstIndex != secondIndex
    else {
      return nil
    }
    self.groups = parsedGroups
    self.firstIndex = min(firstIndex, secondIndex)
    self.secondIndex = max(firstIndex, secondIndex)
  }

  private init(groups: [String], firstIndex: Int, secondIndex: Int) {
    self.groups = groups
    self.firstIndex = firstIndex
    self.secondIndex = secondIndex
  }

  static func makeRandom(for code: String) -> RecoveryCodeSpotCheck {
    var generator = SystemRandomNumberGenerator()
    return makeRandom(for: code, using: &generator)
  }

  static func makeRandom<G: RandomNumberGenerator>(
    for code: String,
    using generator: inout G
  ) -> RecoveryCodeSpotCheck {
    let parsedGroups = RecoveryCodeFormatting.format10x4Groups(code)
    guard parsedGroups.count >= 2 else {
      return RecoveryCodeSpotCheck(groups: parsedGroups, firstIndex: 0, secondIndex: 0)
    }

    let first = Int.random(in: 0..<parsedGroups.count, using: &generator)
    var second = Int.random(in: 0..<(parsedGroups.count - 1), using: &generator)
    if second >= first {
      second += 1
    }
    return RecoveryCodeSpotCheck(
      groups: parsedGroups,
      firstIndex: min(first, second),
      secondIndex: max(first, second)
    )
  }

  func isFirstMatch(_ input: String) -> Bool {
    guard !firstExpectedChunk.isEmpty, firstIndex != secondIndex else { return false }
    return RecoveryCodeFormatting.cleanInput(input) == firstExpectedChunk
  }

  func isSecondMatch(_ input: String) -> Bool {
    guard !secondExpectedChunk.isEmpty, firstIndex != secondIndex else { return false }
    return RecoveryCodeFormatting.cleanInput(input) == secondExpectedChunk
  }

  func isComplete(firstInput: String, secondInput: String) -> Bool {
    isFirstMatch(firstInput) && isSecondMatch(secondInput)
  }

  func isFirstMismatch(_ input: String) -> Bool {
    guard !firstExpectedChunk.isEmpty else { return false }
    let cleaned = RecoveryCodeFormatting.cleanInput(input)
    return cleaned.count >= firstExpectedChunk.count && cleaned != firstExpectedChunk
  }

  func isSecondMismatch(_ input: String) -> Bool {
    guard !secondExpectedChunk.isEmpty else { return false }
    let cleaned = RecoveryCodeFormatting.cleanInput(input)
    return cleaned.count >= secondExpectedChunk.count && cleaned != secondExpectedChunk
  }

  func mismatchMessage(firstInput: String, secondInput: String) -> String? {
    let firstWrong = isFirstMismatch(firstInput)
    let secondWrong = isSecondMismatch(secondInput)

    if firstWrong && secondWrong {
      return String(
        localized:
          "Group \(firstGroupNumber) and Group \(secondGroupNumber) don’t match your recovery code. Check your saved copy or tap View Code Again."
      )
    }
    if firstWrong {
      return String(
        localized:
          "Group \(firstGroupNumber) doesn’t match your recovery code. Check your saved copy or tap View Code Again."
      )
    }
    if secondWrong {
      return String(
        localized:
          "Group \(secondGroupNumber) doesn’t match your recovery code. Check your saved copy or tap View Code Again."
      )
    }
    return nil
  }
}

// MARK: - Shared Recovery Code Acknowledgement View

/// Shared view for all one-shot recovery code surfaces (`ProtectBackupSheet`,
/// `EncryptedChatBackupsHubView`, `RecoveryMethodsView`, and `DeviceRevocationReceiptSheet`).
/// Displays the 10x4 grid with copy/export actions, then hides the code and requires
/// confirming two random 4-character groups before enabling final acknowledgement. When the
/// system confirms it saved the code to Apple Passwords, the spot check is skipped.
@MainActor
struct RecoveryCodeAcknowledgementView: View {
  enum PresentationStyle: Equatable, Sendable {
    case sheet
    case inline
  }

  private enum Step: Equatable {
    case displayCode
    case verifyCode
  }

  let code: String
  let receiptIdentity: String
  var accountHandle: String = ""
  var accountDid: String = ""
  var presentationStyle: PresentationStyle = .sheet
  var warningTitle: String = String(localized: "Save this 40-character recovery code")
  var warningMessage: String = String(
    localized: "You won't be able to view this code again after closing. Keep it in a password manager or printed copy."
  )
  var errorMessage: String?
  var requiresDeviceSafetyConfirmation: Bool = false
  var deviceSafetyToggleTitle: String = String(
    localized: "I removed or secured every device I no longer control"
  )
  var deviceSafetyToggleFooter: String?
  var deviceSafetyToggleAccessibilityIdentifier: String = "labyrinth-confirm-revoked-device-secured"
  @Binding var isDeviceSafetyConfirmed: Bool
  var isWorking: Bool = false
  var acknowledgeButtonTitle: String = String(localized: "I Saved This Recovery Code")
  var codeGridAccessibilityIdentifier: String = "labyrinth-generated-recovery-code"
  var acknowledgeAccessibilityIdentifier: String = "labyrinth-acknowledge-generated-recovery-code"
  var onCopy: (() -> Void)?
  var onSaveToPasswordsError: ((String) -> Void)?
  let onAcknowledge: @MainActor () async -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var step: Step = .displayCode
  @State private var spotCheck: RecoveryCodeSpotCheck
  @State private var firstGroupInput = ""
  @State private var secondGroupInput = ""
  @State private var copiedFeedback = false
  @State private var savedToPasswords = false

  init(
    code: String,
    receiptIdentity: String,
    accountHandle: String = "",
    accountDid: String = "",
    presentationStyle: PresentationStyle = .sheet,
    warningTitle: String = String(localized: "Save this 40-character recovery code"),
    warningMessage: String = String(
      localized:
        "You won't be able to view this code again after closing. Keep it in a password manager or printed copy."
    ),
    errorMessage: String? = nil,
    requiresDeviceSafetyConfirmation: Bool = false,
    deviceSafetyToggleTitle: String = String(
      localized: "I removed or secured every device I no longer control"
    ),
    deviceSafetyToggleFooter: String? = nil,
    deviceSafetyToggleAccessibilityIdentifier: String = "labyrinth-confirm-revoked-device-secured",
    isDeviceSafetyConfirmed: Binding<Bool>,
    isWorking: Bool = false,
    acknowledgeButtonTitle: String = String(localized: "I Saved This Recovery Code"),
    codeGridAccessibilityIdentifier: String = "labyrinth-generated-recovery-code",
    acknowledgeAccessibilityIdentifier: String = "labyrinth-acknowledge-generated-recovery-code",
    onCopy: (() -> Void)? = nil,
    onSaveToPasswordsError: ((String) -> Void)? = nil,
    onAcknowledge: @escaping @MainActor () async -> Void
  ) {
    self.code = code
    self.receiptIdentity = receiptIdentity
    self.accountHandle = accountHandle
    self.accountDid = accountDid
    self.presentationStyle = presentationStyle
    self.warningTitle = warningTitle
    self.warningMessage = warningMessage
    self.errorMessage = errorMessage
    self.requiresDeviceSafetyConfirmation = requiresDeviceSafetyConfirmation
    self.deviceSafetyToggleTitle = deviceSafetyToggleTitle
    self.deviceSafetyToggleFooter = deviceSafetyToggleFooter
    self.deviceSafetyToggleAccessibilityIdentifier = deviceSafetyToggleAccessibilityIdentifier
    self._isDeviceSafetyConfirmed = isDeviceSafetyConfirmed
    self.isWorking = isWorking
    self.acknowledgeButtonTitle = acknowledgeButtonTitle
    self.codeGridAccessibilityIdentifier = codeGridAccessibilityIdentifier
    self.acknowledgeAccessibilityIdentifier = acknowledgeAccessibilityIdentifier
    self.onCopy = onCopy
    self.onSaveToPasswordsError = onSaveToPasswordsError
    self.onAcknowledge = onAcknowledge
    _spotCheck = State(initialValue: RecoveryCodeSpotCheck.makeRandom(for: code))
  }

  private var containerSpacing: CGFloat {
    presentationStyle == .sheet ? Space.lg : Space.md
  }

  private var actionButtonSize: CatbirdButtonSize {
    presentationStyle == .sheet ? .md : .sm
  }

  private var primaryButtonSize: CatbirdButtonSize {
    presentationStyle == .sheet ? .lg : .md
  }

  private var isSpotCheckComplete: Bool {
    spotCheck.isComplete(firstInput: firstGroupInput, secondInput: secondGroupInput)
  }

  private var requiresSpotCheck: Bool {
    RecoveryCodeConfirmationPolicy.requiresSpotCheck(savedToPasswords: savedToPasswords)
  }

  private var canAcknowledge: Bool {
    RecoveryCodeConfirmationPolicy.canAcknowledge(
      isWorking: isWorking,
      savedToPasswords: savedToPasswords,
      isSpotCheckComplete: isSpotCheckComplete,
      requiresDeviceSafetyConfirmation: requiresDeviceSafetyConfirmation,
      isDeviceSafetyConfirmed: isDeviceSafetyConfirmed
    )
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
    VStack(alignment: .leading, spacing: containerSpacing) {
      switch step {
      case .displayCode:
        displayCodeContent
      case .verifyCode:
        verifyCodeContent
      }

      if requiresDeviceSafetyConfirmation {
        deviceSafetyConfirmationContent
      }

      Button {
        guard canAcknowledge else { return }
        Task { @MainActor in
          await onAcknowledge()
        }
      } label: {
        Label(acknowledgeButtonTitle, systemImage: "checkmark.shield.fill")
      }
      .buttonStyle(
        .catbird(.primary, size: primaryButtonSize, fullWidth: true, isLoading: isWorking)
      )
      .disabled(!canAcknowledge)
      .accessibilityIdentifier(acknowledgeAccessibilityIdentifier)
    }
    .onChange(of: receiptIdentity) { _, _ in
      spotCheck = RecoveryCodeSpotCheck.makeRandom(for: code)
      step = .displayCode
      firstGroupInput = ""
      secondGroupInput = ""
      copiedFeedback = false
      savedToPasswords = false
    }
  }

  // MARK: - Step 1: Display Code

  @ViewBuilder
  private var displayCodeContent: some View {
    if presentationStyle == .sheet {
      CatbirdNotice(
        tone: .warning,
        title: Text(warningTitle),
        message: Text(warningMessage)
      )
    } else {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(warningTitle)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)

        Text(warningMessage)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }

    if let errorMessage {
      CatbirdNotice(tone: .danger, message: Text(errorMessage))
    }

    RecoveryCodeGridView(
      code: code,
      accessibilityIdentifier: codeGridAccessibilityIdentifier
    )

    SaveRecoveryCodeToPasswordsButton(
      recoveryCode: code,
      handle: accountHandle,
      accountDid: accountDid,
      size: actionButtonSize,
      onSaved: { markSavedToPasswords() },
      onError: { onSaveToPasswordsError?($0) }
    )

    if savedToPasswords {
      CatbirdNotice(
        tone: .success,
        title: Text(String(localized: "Saved to Passwords")),
        message: Text(
          String(
            localized:
              "Apple Passwords confirmed it saved this recovery code, so there’s nothing to type back. You can finish now."
          )
        )
      )
      .accessibilityIdentifier("labyrinth-recovery-code-saved-to-passwords")
    }

    if dynamicTypeSize.isAccessibilitySize {
      VStack(spacing: Space.sm) {
        copyAndExportActions(fixedHorizontal: false)
      }
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) {
          copyAndExportActions(fixedHorizontal: true)
        }

        VStack(spacing: Space.sm) {
          copyAndExportActions(fixedHorizontal: false)
        }
      }
    }

    if requiresSpotCheck {
      Button {
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          step = .verifyCode
        }
      } label: {
        Label(String(localized: "Continue to Verify"), systemImage: "checkmark.circle")
      }
      .buttonStyle(.catbird(.tonal, size: primaryButtonSize, fullWidth: true))
      .disabled(isWorking)
      .accessibilityIdentifier("labyrinth-continue-to-verify-recovery-code")
    }
  }

  private func markSavedToPasswords() {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      savedToPasswords = true
      step = .displayCode
    }
  }

  @ViewBuilder
  private func copyAndExportActions(fixedHorizontal: Bool) -> some View {
    Button {
      BackupClipboard.copy(RecoveryCodeFormatting.format10x4(code))
      copiedFeedback = true
      onCopy?()
    } label: {
      copyActionLabel(fixedHorizontal: fixedHorizontal)
    }
    .buttonStyle(.catbird(.tonal, size: actionButtonSize, fullWidth: true))

    ShareLink(
      item: shareFile,
      preview: SharePreview(
        String(localized: "Catbird Recovery Code"),
        image: Image(systemName: "key.fill")
      )
    ) {
      exportActionLabel(fixedHorizontal: fixedHorizontal)
    }
    .buttonStyle(.catbird(.outline, size: actionButtonSize, fullWidth: true))
  }

  @ViewBuilder
  private func copyActionLabel(fixedHorizontal: Bool) -> some View {
    let label = Label(
      copiedFeedback ? String(localized: "Copied") : String(localized: "Copy Code"),
      systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
    )
    if fixedHorizontal {
      label.fixedSize(horizontal: true, vertical: false)
    } else {
      label
    }
  }

  @ViewBuilder
  private func exportActionLabel(fixedHorizontal: Bool) -> some View {
    let label = Label(String(localized: "Save / Print .txt"), systemImage: "square.and.arrow.up")
    if fixedHorizontal {
      label.fixedSize(horizontal: true, vertical: false)
    } else {
      label
    }
  }

  // MARK: - Step 2: Spot-Check Verification (Code Hidden)

  @ViewBuilder
  private var verifyCodeContent: some View {
    CatbirdNotice(
      tone: .info,
      title: Text(String(localized: "Confirm you saved your recovery code")),
      message: Text(
        String(
          localized:
            "Enter Group \(spotCheck.firstGroupNumber) and Group \(spotCheck.secondGroupNumber) from your saved copy to confirm it’s recorded safely."
        )
      )
    )

    if let errorMessage {
      CatbirdNotice(tone: .danger, message: Text(errorMessage))
    }

    VStack(alignment: .leading, spacing: Space.md) {
      spotCheckField(
        groupNumber: spotCheck.firstGroupNumber,
        text: $firstGroupInput,
        isMatched: spotCheck.isFirstMatch(firstGroupInput),
        submitLabel: .next,
        accessibilityIdentifier: "labyrinth-verify-recovery-code-first"
      )

      spotCheckField(
        groupNumber: spotCheck.secondGroupNumber,
        text: $secondGroupInput,
        isMatched: spotCheck.isSecondMatch(secondGroupInput),
        submitLabel: .done,
        accessibilityIdentifier: "labyrinth-verify-recovery-code-second"
      )
    }

    if let mismatch = spotCheck.mismatchMessage(
      firstInput: firstGroupInput,
      secondInput: secondGroupInput
    ) {
      CatbirdNotice(tone: .danger, message: Text(mismatch))
        .accessibilityIdentifier("labyrinth-verify-recovery-code-mismatch")
    }

    Button {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        step = .displayCode
      }
    } label: {
      Label(String(localized: "View Code Again"), systemImage: "eye")
    }
    .buttonStyle(.catbird(.outline, size: actionButtonSize, fullWidth: true))
    .disabled(isWorking)
    .accessibilityIdentifier("labyrinth-view-recovery-code-again")
  }

  private func spotCheckField(
    groupNumber: Int,
    text: Binding<String>,
    isMatched: Bool,
    submitLabel: SubmitLabel,
    accessibilityIdentifier: String
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.xs) {
        Text(String(localized: "Group \(groupNumber)"))
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        Spacer(minLength: Space.xs)

        if isMatched {
          CatbirdBadge("Matched", tone: .success)
        }
      }

      BackupCodeTextField(
        text: text,
        prompt: String(localized: "Group \(groupNumber) (4 characters)"),
        label: String(localized: "Group \(groupNumber) of your recovery code"),
        leadingSystemImage: "key.fill",
        uppercase: true,
        isDisabled: isWorking,
        submitLabel: submitLabel
      )
      .accessibilityIdentifier(accessibilityIdentifier)
    }
  }

  // MARK: - Optional Device Safety Confirmation

  @ViewBuilder
  private var deviceSafetyConfirmationContent: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      if presentationStyle == .sheet {
        Toggle(deviceSafetyToggleTitle, isOn: $isDeviceSafetyConfirmed)
          .appFont(AppTextRole.footnote)
          .padding(Space.md)
          .catbirdCard(.embed, radius: .md)
          .accessibilityIdentifier(deviceSafetyToggleAccessibilityIdentifier)
      } else {
        Toggle(deviceSafetyToggleTitle, isOn: $isDeviceSafetyConfirmed)
          .appFont(AppTextRole.footnote)
          .accessibilityIdentifier(deviceSafetyToggleAccessibilityIdentifier)
      }

      if let deviceSafetyToggleFooter {
        Text(deviceSafetyToggleFooter)
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
