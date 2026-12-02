import CatbirdMLSCore
import SwiftUI

// MARK: - Screen 5: Recovery Methods Management View

@MainActor
struct RecoveryMethodsView: View {
  @Bindable var viewModel: BackupHubViewModel
  var onOpenProtect: () -> Void

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var isLoadingMethods = false
  @State private var showRevokedMethods = false
  @State private var methodPendingRemoval: LabyrinthRecoveryMethodInfo?
  @State private var failedRemovalMethod: LabyrinthRecoveryMethodInfo?
  @State private var removalErrorMessage: String?
  @State private var pendingRekeyedCodeReceipt: AppState.PendingMLSRecoveryCodeReceipt?
  @State private var showingPasskeyRekeySheet = false

  private var isRemovingLastMethod: Bool {
    viewModel.activeRecoveryMethods.count <= 1
  }

  var body: some View {
    Form {
      warningsSection
      activeMethodsSection
      addMethodSection

      if !viewModel.revokedRecoveryMethods.isEmpty {
        revokedMethodsSection
      }
    }
    .navigationTitle(String(localized: "Recovery Methods"))
    .modifier(BackupInlineTitleModifier())
    .task {
      await loadMethods()
    }
    .refreshable {
      await loadMethods()
    }
    .confirmationDialog(
      isRemovingLastMethod
        ? String(localized: "Remove your last recovery method?")
        : String(localized: "Remove this recovery method?"),
      isPresented: Binding(
        get: { methodPendingRemoval != nil },
        set: { if !$0 { methodPendingRemoval = nil } }
      ),
      titleVisibility: .visible
    ) {
      if let method = methodPendingRemoval {
        Button(String(localized: "Remove \(methodDisplayName(method))"), role: .destructive) {
          methodPendingRemoval = nil
          Task { @MainActor in
            await performRemoval(method)
          }
        }
      }
      Button(String(localized: "Cancel"), role: .cancel) {
        methodPendingRemoval = nil
      }
    } message: {
      if isRemovingLastMethod {
        Text(BackupCopy.lastMethodRemovalWarning)
      } else {
        Text("This method will no longer unlock your encrypted chat backup on new devices.")
      }
    }
    .sheet(item: $pendingRekeyedCodeReceipt) { receipt in
      ProtectBackupSheet(
        viewModel: viewModel,
        onOpenRestore: {},
        initialStep: .recoveryCodeDisplay(receipt)
      )
    }
    .sheet(isPresented: $showingPasskeyRekeySheet) {
      PasskeyRekeyConfirmationSheet(
        viewModel: viewModel,
        onAddReplacementPasskey: {
          showingPasskeyRekeySheet = false
          onOpenProtect()
        }
      )
    }
  }

  // MARK: - Stale & Rotation Exclusion Notices

  @ViewBuilder
  private var warningsSection: some View {
    let isStale = viewModel.status?.recoveryMethodStale == true || viewModel.hasStaleActiveMethod
    let exclusions = viewModel.status?.rotationExclusions ?? []
    let activeError = removalErrorMessage ?? viewModel.errorMessage

    if activeError != nil || isStale || !exclusions.isEmpty {
      Section {
        if let activeError {
          if let failedMethod = failedRemovalMethod {
            CatbirdNotice(
              tone: .danger,
              title: Text(String(localized: "Couldn’t Remove \(methodDisplayName(failedMethod))")),
              message: Text(
                String(
                  localized: "\(activeError) This recovery method was not removed and still works."
                )
              ),
              actionTitle: Text(String(localized: "Try Again"))
            ) {
              Task { @MainActor in
                await performRemoval(failedMethod)
              }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("labyrinth-recovery-method-removal-error")
          } else {
            CatbirdNotice(
              tone: .danger,
              message: Text(activeError)
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("labyrinth-recovery-method-error")
          }
        }

        if isStale {
          CatbirdNotice(
            tone: .warning,
            title: Text(String(localized: "Recovery Method Older Than 180 Days")),
            message: Text(
              String(
                localized: "One of your recovery methods is older than 180 days. It still works, but recreate it before your next recovery update."
              )
            )
          )
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
          .accessibilityIdentifier("labyrinth-stale-recovery-warning")
        }

        ForEach(Array(exclusions.enumerated()), id: \.offset) { offset, exclusion in
          let methodName = friendlyExclusionMethodName(exclusion.recoveryMethod)
          let readableReason = exclusion.reason
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
          CatbirdNotice(
            tone: .danger,
            title: Text(String(localized: "\(methodName) recovery was removed during an update")),
            message: Text(String(localized: "Reason: \(readableReason). Add a replacement method below."))
          )
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
          .accessibilityIdentifier("labyrinth-rotation-exclusion-\(offset)")
        }
      }
    }
  }

  // MARK: - Active Methods

  private var activeMethodsSection: some View {
    Section(String(localized: "Active Methods")) {
      if isLoadingMethods && viewModel.recoveryMethods.isEmpty {
        HStack(spacing: Space.sm) {
          ProgressView()
          Text("Loading recovery methods…")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
      } else if viewModel.status?.archiveEstablished != true {
        Text("Add a passkey or recovery code to start protecting your encrypted chat backup.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      } else if viewModel.activeRecoveryMethods.isEmpty {
        Text("No active recovery methods configured yet.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      } else {
        ForEach(viewModel.activeRecoveryMethods, id: \.vdeviceId) { method in
          activeMethodRow(method)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              Button(role: .destructive) {
                methodPendingRemoval = method
              } label: {
                Label(String(localized: "Remove"), systemImage: "trash")
              }
            }
        }
      }
    }
  }

  @ViewBuilder
  private func activeMethodRow(_ method: LabyrinthRecoveryMethodInfo) -> some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          Image(systemName: methodSymbol(method))
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)

          Text(methodDisplayName(method))
            .appFont(AppTextRole.body.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)
        }

        methodStatusBadge(method)
          .fixedSize(horizontal: true, vertical: false)

        Text(methodDateSummary(method))
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        Button(String(localized: "Remove"), role: .destructive) {
          methodPendingRemoval = method
        }
        .buttonStyle(.catbird(.destructive, size: .sm, fullWidth: true))
        .disabled(viewModel.isWorking)
      }
      .padding(.vertical, Space.xs)
    } else {
      HStack(alignment: .top, spacing: Space.md) {
        Image(systemName: methodSymbol(method))
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(catbirdTheme.accentText)
          .frame(width: IconSize.lg)
          .padding(.top, Space.hairline)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(methodDisplayName(method))
            .appFont(AppTextRole.body.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)

          methodStatusBadge(method)
            .fixedSize(horizontal: true, vertical: false)

          Text(methodDateSummary(method))
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: Space.sm)

        Button(String(localized: "Remove"), role: .destructive) {
          methodPendingRemoval = method
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
        .fixedSize(horizontal: true, vertical: false)
        .disabled(viewModel.isWorking)
      }
      .padding(.vertical, Space.xs)
    }
  }

  @ViewBuilder
  private func methodStatusBadge(_ method: LabyrinthRecoveryMethodInfo) -> some View {
    if method.staleNow {
      CatbirdBadge("Update Recommended", tone: .warning)
    } else {
      CatbirdBadge("Active", tone: .success)
    }
  }

  private var addMethodSection: some View {
    Section {
      Button {
        onOpenProtect()
      } label: {
        Label(String(localized: "Add Passkey or Recovery Code"), systemImage: "plus.circle.fill")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
      .disabled(
        viewModel.isWorking
          || viewModel.isStatusUnavailable
          || viewModel.hasUnacknowledgedRecoveryAttention
          || viewModel.isDeviceIdentityMismatch
      )
      .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
      .listRowBackground(Color.clear)
    }
  }

  // MARK: - Collapsed Previously Removed Methods

  private var revokedMethodsSection: some View {
    Section {
      DisclosureGroup(
        String(localized: "Previously Removed Methods (\(viewModel.revokedRecoveryMethods.count))"),
        isExpanded: $showRevokedMethods
      ) {
        ForEach(viewModel.revokedRecoveryMethods, id: \.vdeviceId) { method in
          revokedMethodRow(method)
        }
      }
      .appFont(AppTextRole.subheadline.weight(.semibold))
      .foregroundStyle(catbirdTheme.text(.secondary))
    }
  }

  @ViewBuilder
  private func revokedMethodRow(_ method: LabyrinthRecoveryMethodInfo) -> some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.sm) {
          Image(systemName: methodSymbol(method))
            .catbirdSymbol(.row)
            .foregroundStyle(catbirdTheme.text(.tertiary))
            .accessibilityHidden(true)

          Text(methodDisplayName(method))
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }

        CatbirdBadge("Removed", tone: .neutral)
          .fixedSize(horizontal: true, vertical: false)

        Text(methodDateSummary(method))
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, Space.xs)
    } else {
      HStack(alignment: .top, spacing: Space.md) {
        Image(systemName: methodSymbol(method))
          .catbirdSymbol(.row)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .frame(width: IconSize.lg)
          .padding(.top, Space.hairline)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(methodDisplayName(method))
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)

          CatbirdBadge("Removed", tone: .neutral)
            .fixedSize(horizontal: true, vertical: false)

          Text(methodDateSummary(method))
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.tertiary))
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: Space.sm)
      }
      .padding(.vertical, Space.xs)
    }
  }

  // MARK: - Actions & Formatting Helpers

  private func loadMethods() async {
    guard let coordinator = viewModel.coordinator,
          viewModel.status?.archiveEstablished == true
    else {
      return
    }
    isLoadingMethods = true
    defer { isLoadingMethods = false }

    if let methods = try? await coordinator.listRecoveryMethods() {
      viewModel.recoveryMethods = methods
      viewModel.serverHasPasskey = LabyrinthPasskeyPolicy.hasUsablePasskey(
        methods.map { ($0.mechanism, $0.revoked) }
      )
    }
  }

  private func performRemoval(_ method: LabyrinthRecoveryMethodInfo) async {
    guard !viewModel.isWorking else { return }
    removalErrorMessage = nil
    failedRemovalMethod = nil
    guard let result = await viewModel.removeRecoveryMethod(
      vdeviceId: method.vdeviceId,
      appState: appState
    ) else {
      failedRemovalMethod = method
      removalErrorMessage = viewModel.errorMessage
        ?? String(localized: "Check your connection and try again.")
      return
    }

    switch result {
    case .removed:
      break
    case .rekeyedRecoveryCode(let receipt):
      pendingRekeyedCodeReceipt = receipt
    case .rekeyedPasskeys:
      showingPasskeyRekeySheet = true
    }
  }

  private func methodDisplayName(_ method: LabyrinthRecoveryMethodInfo) -> String {
    switch method.mechanism.lowercased() {
    case "passkey":
      return String(localized: "Passkey")
    case "recovery_code", "recoverycode", "keychain":
      return String(localized: "Recovery Code")
    default:
      return String(localized: "Recovery Key")
    }
  }

  private func friendlyExclusionMethodName(_ raw: String?) -> String {
    switch raw?.lowercased() {
    case "passkey":
      return String(localized: "Passkey")
    case "recovery_code", "recoverycode", "keychain":
      return String(localized: "Recovery Code")
    default:
      return String(localized: "Device")
    }
  }

  private func methodSymbol(_ method: LabyrinthRecoveryMethodInfo) -> String {
    switch method.mechanism.lowercased() {
    case "passkey":
      return "person.badge.key.fill"
    default:
      return "key.fill"
    }
  }

  private func methodDateSummary(_ method: LabyrinthRecoveryMethodInfo) -> String {
    let created = Date(timeIntervalSince1970: TimeInterval(method.createdAtMs) / 1000.0)
    let addedText = String(localized: "Added \(created.formatted(date: .abbreviated, time: .omitted))")
    if method.staleNow && !method.revoked {
      return "\(addedText) · \(String(localized: "Over 180 days old"))"
    }
    if let lastUsedMs = method.lastUsedAtMs {
      let lastUsed = Date(timeIntervalSince1970: TimeInterval(lastUsedMs) / 1000.0)
      let relative = lastUsed.formatted(.relative(presentation: .named))
      return "\(addedText) · \(String(localized: "Last used \(relative)"))"
    }
    return addedText
  }
}

// MARK: - Option 2A Passkey Update Confirmation Sheet

@MainActor
private struct PasskeyRekeyConfirmationSheet: View {
  @Bindable var viewModel: BackupHubViewModel
  var onAddReplacementPasskey: () -> Void

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.dismiss) private var dismiss

  @State private var didConfirm = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          if didConfirm {
            VStack(spacing: Space.md) {
              Image(systemName: "checkmark.circle.fill")
                .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
                .foregroundStyle(catbirdTheme.semantic(.success))
                .accessibilityHidden(true)

              Text("Passkey Update Confirmed")
                .appFont(AppTextRole.title2.weight(.semibold))
                .foregroundStyle(catbirdTheme.text(.primary))

              Text("Your encrypted backup is ready again. Add a replacement passkey now so you can restore on a new device.")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(catbirdTheme.text(.secondary))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Space.lg)

            Button {
              onAddReplacementPasskey()
            } label: {
              Label(String(localized: "Add Replacement Passkey"), systemImage: "person.badge.key.fill")
            }
            .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

            Button {
              dismiss()
            } label: {
              Text("Done")
            }
            .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
          } else {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
              Text("Confirm Passkey Update")
                .appFont(AppTextRole.title3.weight(.semibold))
                .foregroundStyle(catbirdTheme.text(.primary))
              Spacer(minLength: Space.xs)
              CatbirdBadge("Not Ready", tone: .warning)
            }

            CatbirdNotice(
              tone: .warning,
              message: Text(BackupCopy.passkeyRekeyAttentionSubtitle)
            )

            if let error = viewModel.errorMessage {
              CatbirdNotice(tone: .danger, message: Text(error))
            }

            Toggle(
              String(localized: "I removed or secured every device I no longer control"),
              isOn: $viewModel.confirmedPasskeyRekeyDeviceSecured
            )
            .appFont(AppTextRole.footnote)
            .padding(Space.md)
            .catbirdCard(.embed, radius: .md)
            .accessibilityIdentifier("labyrinth-confirm-revoked-device-secured")

            Button {
              Task { @MainActor in
                let ok = await viewModel.acknowledgePasskeyRekey(appState: appState)
                if ok {
                  didConfirm = true
                }
              }
            } label: {
              Label(String(localized: "Confirm & Continue"), systemImage: "checkmark.shield.fill")
            }
            .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: viewModel.isWorking))
            .disabled(viewModel.isWorking || !viewModel.confirmedPasskeyRekeyDeviceSecured)
            .accessibilityIdentifier("labyrinth-acknowledge-passkey-rekey")
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(String(localized: "Passkey Update"))
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Close")) {
            dismiss()
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
  }
}
