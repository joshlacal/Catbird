import AVFoundation
import CatbirdMLSCore
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import OSLog
import SwiftUI
#if os(iOS) && canImport(VisionKit)
import VisionKit
#endif

// MARK: - QR Code Generator (White Quiet Zone Baked Into CGImage — Zero SwiftUI Color.white)

enum PairingQRImageGenerator {
  /// Generates a crisp QR code `CGImage` with a 4-module white quiet zone baked into pixels.
  static func makeCGImage(for payload: String, scale: Int = 8, quietZoneModules: Int = 4) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(payload.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }

    let extent = output.extent.integral
    let moduleWidth = Int(extent.width)
    let moduleHeight = Int(extent.height)
    guard moduleWidth > 0, moduleHeight > 0 else { return nil }

    let ciContext = CIContext()
    guard let rawCGImage = ciContext.createCGImage(output, from: extent) else { return nil }

    let totalWidth = (moduleWidth + quietZoneModules * 2) * scale
    let totalHeight = (moduleHeight + quietZoneModules * 2) * scale
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let cgContext = CGContext(
            data: nil,
            width: totalWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else {
      return nil
    }

    // Bake opaque white quiet zone directly into the pixel buffer (readable across Dim/True Black).
    cgContext.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
    cgContext.fill(CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))

    cgContext.interpolationQuality = .none
    let insetRect = CGRect(
      x: quietZoneModules * scale,
      y: quietZoneModules * scale,
      width: moduleWidth * scale,
      height: moduleHeight * scale
    )
    cgContext.draw(rawCGImage, in: insetRect)
    return cgContext.makeImage()
  }
}

struct PairingQRCodeView: View {
  let payload: PairingQRPayload

  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var qrImage: CGImage?

  var body: some View {
    Group {
      if let qrImage {
        Image(decorative: qrImage, scale: 1.0)
          .interpolation(.none)
          .resizable()
          .scaledToFit()
          .frame(maxWidth: 224, maxHeight: 224)
          .catbirdClip(.md)
          .overlay {
            Radius.md.shape
              .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
          }
      } else {
        ProgressView()
          .frame(width: 224, height: 224)
      }
    }
    .task(id: payload) {
      qrImage = PairingQRImageGenerator.makeCGImage(for: payload.encode())
    }
    .accessibilityLabel(String(localized: "Device pairing QR code"))
  }
}

// MARK: - Platform QR Scanner Support (Zero Inline #if Inside Modifier Chains)

enum BackupQRScannerSupport {
  @MainActor
  static var isCameraScanningAvailable: Bool {
    #if os(iOS) && canImport(VisionKit)
    return AVCaptureDevice.default(for: .video) != nil && DataScannerViewController.isSupported
    #else
    return false
    #endif
  }
}

struct BackupQRScannerSheetModifier: ViewModifier {
  @Binding var isPresented: Bool
  var onScannedQR: (ScannedPairingQR) -> Void

  func body(content: Content) -> some View {
    content.sheet(isPresented: $isPresented) {
      PairingQRScannerSheet(onScannedQR: onScannedQR)
    }
  }
}

@MainActor
struct PairingQRScannerSheet: View {
  var onScannedQR: (ScannedPairingQR) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  private enum CameraAccessState {
    case checking
    case authorized
    case denied
  }

  @State private var scanSession = 0
  @State private var invalidNotice: String?
  @State private var cameraAccessState: CameraAccessState

  init(onScannedPayload: @escaping (PairingQRPayload) -> Void) {
    self.init(onScannedQR: { scanned in
      if case .ownerMailboxOtc(let payload) = scanned {
        onScannedPayload(payload)
      }
    })
  }

  init(onScannedQR: @escaping (ScannedPairingQR) -> Void) {
    self.onScannedQR = onScannedQR
    #if os(iOS)
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      _cameraAccessState = State(initialValue: .authorized)
    case .notDetermined:
      _cameraAccessState = State(initialValue: .checking)
    default:
      _cameraAccessState = State(initialValue: .denied)
    }
    #else
    _cameraAccessState = State(initialValue: .denied)
    #endif
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: Space.lg) {
        if let invalidNotice {
          CatbirdNotice(
            tone: .warning,
            message: Text(invalidNotice),
            actionTitle: Text(String(localized: "Scan Again"))
          ) {
            self.invalidNotice = nil
            self.scanSession += 1
          }
          .padding(.horizontal, Space.screenMargin)
        }

        scannerContent
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .catbirdClip(.lg)
          .padding(.horizontal, Space.screenMargin)

        Text("Point your camera at the QR code shown on your new device. You'll still confirm before approving.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.xl)
          .padding(.bottom, Space.lg)
      }
      .navigationTitle(String(localized: "Scan Pairing QR Code"))
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Cancel"), role: .cancel) {
            dismiss()
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .task {
      await requestCameraAccessIfNeeded()
    }
  }

  @ViewBuilder
  private var scannerContent: some View {
    #if os(iOS) && canImport(VisionKit)
    if DataScannerViewController.isSupported {
      switch cameraAccessState {
      case .authorized:
        DataScannerRepresentable(session: scanSession) { raw in
          handleScannedRaw(raw)
        }
      case .checking:
        VStack(spacing: Space.md) {
          ProgressView()
          Text("Requesting camera access…")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .catbirdCard(.embed, radius: .lg)
      case .denied:
        scannerUnavailablePlaceholder
      }
    } else {
      scannerUnavailablePlaceholder
    }
    #else
    scannerUnavailablePlaceholder
    #endif
  }

  private var scannerUnavailablePlaceholder: some View {
    VStack(spacing: Space.md) {
      Image(systemName: "camera.fill")
        .catbirdSymbol(.hero, weight: .regular)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .accessibilityHidden(true)
      Text("Camera scanning isn't available on this device.")
        .appFont(AppTextRole.headline)
        .foregroundStyle(catbirdTheme.text(.primary))
        .multilineTextAlignment(.center)
      Text("Select the waiting device from the list and enter its 6-digit code instead.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
    }
    .padding(Space.xl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .catbirdCard(.embed, radius: .lg)
  }

  private func requestCameraAccessIfNeeded() async {
    #if os(iOS)
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    switch status {
    case .authorized:
      cameraAccessState = .authorized
    case .notDetermined:
      let granted = await AVCaptureDevice.requestAccess(for: .video)
      cameraAccessState = granted ? .authorized : .denied
      if granted {
        scanSession += 1
      }
    default:
      cameraAccessState = .denied
    }
    #else
    cameraAccessState = .denied
    #endif
  }

  private func handleScannedRaw(_ raw: String) {
    // Strictly parse catbird-pair://v1 OR P2 rendezvous JSON without logging raw secrets.
    guard let scanned = ScannedPairingQR.parse(raw) else {
      invalidNotice = String(localized: "That isn't a Catbird device pairing QR code.")
      return
    }
    onScannedQR(scanned)
    dismiss()
  }
}

// MARK: - Screen 4: Link Another Device Wizard Sheet

@MainActor
struct LinkDeviceWizardSheet: View {
  @Bindable var viewModel: BackupHubViewModel
  var initialRouteOverride: BackupLinkDefaultRoute? = nil
  var previewPairing: OtcInitiatedPairing? = nil

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var selectedRoute: BackupLinkDefaultRoute
  @State private var completionMessage: String?

  init(
    viewModel: BackupHubViewModel,
    initialRouteOverride: BackupLinkDefaultRoute? = nil,
    previewPairing: OtcInitiatedPairing? = nil
  ) {
    self.viewModel = viewModel
    self.initialRouteOverride = initialRouteOverride
    self.previewPairing = previewPairing
    let route = initialRouteOverride ?? viewModel.linkDefaultRoute
    _selectedRoute = State(initialValue: route)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          if let completionMessage {
            pairingCompletedView(message: completionMessage)
          } else {
            routePicker

            switch selectedRoute {
            case .newDevice:
              LinkNewDeviceStepView(
                viewModel: viewModel,
                previewPairing: previewPairing,
                onCompleted: { message in
                  completionMessage = message
                }
              )
            case .authorizedDevice:
              LinkAuthorizedDeviceStepView(
                viewModel: viewModel,
                onApproved: { message in
                  completionMessage = message
                }
              )
            }
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(String(localized: "Link Another Device"))
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(completionMessage == nil ? String(localized: "Cancel") : String(localized: "Done")) {
            dismiss()
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
  }

  private var routePicker: some View {
    Picker(
      String(localized: "Device Role"),
      selection: $selectedRoute
    ) {
      Text("Approve a New Device")
        .tag(BackupLinkDefaultRoute.authorizedDevice)
      Text("Link This Device")
        .tag(BackupLinkDefaultRoute.newDevice)
    }
    .pickerStyle(.segmented)
  }

  private func pairingCompletedView(message: String) -> some View {
    VStack(spacing: Space.xl) {
      VStack(spacing: Space.md) {
        Image(systemName: "checkmark.circle.fill")
          .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
          .foregroundStyle(catbirdTheme.semantic(.success))
          .accessibilityHidden(true)

        Text("Device Linked")
          .appFont(AppTextRole.title2.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        Text(message)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, Space.lg)

      Button {
        dismiss()
      } label: {
        Text("Done")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }
}

// MARK: - New Device Path (Reusable inside LinkDeviceWizardSheet & RestoreBackupSheet)

@MainActor
struct LinkNewDeviceStepView: View {
  @Bindable var viewModel: BackupHubViewModel
  var previewPairing: OtcInitiatedPairing? = nil
  var onCompleted: (String) -> Void

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.scenePhase) private var scenePhase

  @State private var activePairing: OtcInitiatedPairing?
  @State private var pairingGeneration: UInt64 = 0
  @State private var isStarting = false
  @State private var isChecking = false
  @State private var isExpired = false
  @State private var didComplete = false
  @State private var localError: String?
  @State private var showManualFallback = false
  @State private var now = Date()

  private let logger = Logger(subsystem: "blue.catbird", category: "LinkNewDevice")

  private var qrPayload: PairingQRPayload? {
    guard let activePairing else { return nil }
    return PairingQRPayload(
      sessionIdHex: activePairing.sessionIdHex,
      code: activePairing.sixDigitCode
    )
  }

  private var remainingSeconds: Int {
    guard let activePairing else { return 0 }
    let expiresDate = Date(timeIntervalSince1970: TimeInterval(activePairing.expiresAtMs) / 1000.0)
    return max(0, Int(expiresDate.timeIntervalSince(now).rounded(.down)))
  }

  private var formattedCountdown: String {
    let minutes = remainingSeconds / 60
    let seconds = remainingSeconds % 60
    return String(format: "%d:%02d", minutes, seconds)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      Text("Show this on your new device, then scan or approve from an existing Catbird device.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      if let localError {
        if activePairing == nil {
          CatbirdNotice(
            tone: .danger,
            title: Text(String(localized: "Couldn’t Start Pairing")),
            message: Text(localError),
            actionTitle: Text(String(localized: "Try Again"))
          ) {
            guard !isStarting else { return }
            Task { @MainActor in await startFreshPairing() }
          }
          .accessibilityIdentifier("labyrinth-otc-start-error")
        } else {
          CatbirdNotice(tone: .danger, message: Text(localError))
        }
      }

      if isExpired {
        CatbirdNotice(
          tone: .warning,
          title: Text(String(localized: "Pairing Code Expired")),
          message: Text(String(localized: "Generate a fresh code to continue linking this device.")),
          actionTitle: Text(String(localized: "Get New Code"))
        ) {
          Task { @MainActor in await startFreshPairing() }
        }
      }

      if isStarting && activePairing == nil {
        VStack(spacing: Space.md) {
          ProgressView()
          Text("Preparing pairing code…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
        .frame(maxWidth: .infinity)
        .padding(Space.xxl)
        .catbirdCard(.embed, radius: .lg)
      } else if let activePairing {
        VStack(spacing: Space.lg) {
          if let qrPayload {
            PairingQRCodeView(payload: qrPayload)
          }

          VStack(spacing: Space.xs) {
            Text(verbatim: RecoveryCodeFormatting.format6Digit(activePairing.sixDigitCode))
              .appFont(AppTextRole.display.monospaced().weight(.bold))
              .foregroundStyle(catbirdTheme.text(.primary))
              .accessibilityIdentifier("labyrinth-otc-formatted-code")

            if !isExpired {
              HStack(spacing: Space.xs) {
                ProgressView()
                  .controlSize(.small)
                Text(String(localized: "Expires in \(formattedCountdown) · Waiting for approval…"))
                  .appFont(AppTextRole.footnote.monospacedDigits())
                  .foregroundStyle(catbirdTheme.text(.secondary))
              }
            }
          }

          ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.sm) {
              Button {
                Task { @MainActor in await pollOnce(manual: true) }
              } label: {
                Label(String(localized: "Check Now"), systemImage: "arrow.clockwise")
                  .fixedSize(horizontal: true, vertical: false)
              }
              .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: isChecking))
              .disabled(isChecking || isStarting || isExpired)

              Button {
                Task { @MainActor in await startFreshPairing() }
              } label: {
                Label(String(localized: "Get New Code"), systemImage: "qrcode")
                  .fixedSize(horizontal: true, vertical: false)
              }
              .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
              .disabled(isStarting)
            }

            VStack(spacing: Space.sm) {
              Button {
                Task { @MainActor in await pollOnce(manual: true) }
              } label: {
                Label(String(localized: "Check Now"), systemImage: "arrow.clockwise")
              }
              .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: isChecking))
              .disabled(isChecking || isStarting || isExpired)

              Button {
                Task { @MainActor in await startFreshPairing() }
              } label: {
                Label(String(localized: "Get New Code"), systemImage: "qrcode")
              }
              .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
              .disabled(isStarting)
            }
          }
        }
        .frame(maxWidth: .infinity)
        .padding(Space.lg)
        .catbirdCard(.embed, radius: .lg)

        DisclosureGroup(
          String(localized: "Need to enter manually?"),
          isExpanded: $showManualFallback
        ) {
          VStack(alignment: .leading, spacing: Space.sm) {
            Text("If your other device runs an older version of Catbird, copy this Session ID:")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: activePairing.sessionIdHex)
              .appFont(AppTextRole.caption2.monospaced())
              .foregroundStyle(catbirdTheme.text(.primary))
              .textSelection(.enabled)
              .accessibilityIdentifier("labyrinth-otc-session-id")

            Button {
              BackupClipboard.copy(activePairing.sessionIdHex)
            } label: {
              Label(String(localized: "Copy Session ID"), systemImage: "doc.on.doc")
            }
            .buttonStyle(.catbird(.outline, size: .sm))
          }
          .padding(.top, Space.sm)
        }
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.secondary))
      }
    }
    .task {
      if let previewPairing {
        activePairing = previewPairing
        return
      }
      await startFreshPairing()
    }
    .task(id: activePairing?.sessionIdHex) {
      guard previewPairing == nil, activePairing != nil else { return }
      await runPollingLoop()
    }
    .task(id: activePairing?.sessionIdHex) {
      guard let expectedSessionId = activePairing?.sessionIdHex else { return }
      let expectedGeneration = pairingGeneration
      while !Task.isCancelled && !didComplete && !isExpired {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled,
              pairingGeneration == expectedGeneration,
              activePairing?.sessionIdHex == expectedSessionId
        else {
          break
        }
        now = Date()
        if remainingSeconds == 0 && previewPairing == nil {
          isExpired = true
          break
        }
      }
    }
    .onDisappear {
      pairingGeneration &+= 1
      guard previewPairing == nil, !didComplete, let coordinator = viewModel.coordinator else { return }
      Task { @MainActor in
        try? await coordinator.cancelOtcPairing()
      }
    }
  }

  private func startFreshPairing() async {
    guard let coordinator = viewModel.coordinator else { return }
    pairingGeneration &+= 1
    let generation = pairingGeneration
    isStarting = true
    isChecking = false
    isExpired = false
    localError = nil
    defer {
      if pairingGeneration == generation {
        isStarting = false
      }
    }

    do {
      try? await coordinator.cancelOtcPairing()
      guard !Task.isCancelled, pairingGeneration == generation else { return }
      let pairing = try await coordinator.startOtcPairingWithGeneratedCode()
      guard !Task.isCancelled, pairingGeneration == generation else { return }
      activePairing = pairing
      now = Date()
    } catch {
      guard !Task.isCancelled, pairingGeneration == generation else { return }
      logger.error("Failed to start device pairing session: \(error.localizedDescription, privacy: .public)")
      localError = UserFacingError.message(
        for: error,
        action: String(localized: "start device pairing", comment: "Action phrase when starting device pairing fails")
      )
    }
  }

  private func runPollingLoop() async {
    guard let expectedSessionId = activePairing?.sessionIdHex else { return }
    let expectedGeneration = pairingGeneration
    while !Task.isCancelled && !didComplete && !isExpired {
      try? await Task.sleep(for: .milliseconds(2500))
      guard !Task.isCancelled,
            !didComplete,
            !isExpired,
            pairingGeneration == expectedGeneration,
            activePairing?.sessionIdHex == expectedSessionId
      else {
        break
      }
      // Pause polling while the app is backgrounded.
      guard scenePhase == .active else { continue }
      await pollOnce(manual: false)
    }
  }

  private func pollOnce(manual: Bool) async {
    guard let coordinator = viewModel.coordinator,
          let currentPairing = activePairing,
          !isStarting,
          !isChecking,
          !didComplete
    else {
      return
    }
    let polledSessionId = currentPairing.sessionIdHex
    let polledGeneration = pairingGeneration
    if manual { isChecking = true }
    defer {
      if manual && pairingGeneration == polledGeneration {
        isChecking = false
      }
    }

    do {
      let outcome = try await coordinator.pollOtcPairing(sixDigitCode: currentPairing.sixDigitCode)
      guard !Task.isCancelled,
            pairingGeneration == polledGeneration,
            activePairing?.sessionIdHex == polledSessionId,
            !didComplete
      else {
        return
      }
      switch outcome {
      case .waitingForApproval:
        if manual {
          localError = nil
        }
      case .expired:
        isExpired = true
      case .completed:
        didComplete = true
        await viewModel.refreshStatus(appState: appState)
        let message = String(
          localized: "This device is now linked and your encrypted chat backup has been unlocked."
        )
        viewModel.statusBanner = message
        onCompleted(message)
      }
    } catch {
      guard !Task.isCancelled,
            pairingGeneration == polledGeneration,
            activePairing?.sessionIdHex == polledSessionId
      else {
        return
      }
      // Non-destructive poll: preserve initiator state across transient failures.
      if manual {
        logger.error("Manual device pairing poll failed: \(error.localizedDescription, privacy: .public)")
        localError = UserFacingError.message(
          for: error,
          action: String(localized: "check pairing status", comment: "Action phrase when checking device pairing status fails")
        )
      }
    }
  }
}

// MARK: - Authorized Device Path

// MARK: - Approver Session Selection

/// Which waiting device the approver has selected. Kept apart from the view so it can be tested.
enum PendingLinkSessionSelection {
  static func needsExplicitChoice(waitingSessionIds: [String], selectedSessionId: String) -> Bool {
    waitingSessionIds.count > 1
      && selectedSessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// The selection after the waiting list reloads. A single waiting device is auto-selected only
  /// when no explicit selection exists. A list selection that is no longer waiting is cleared rather
  /// than silently swapped to another device. A session ID that was never in the previous waiting
  /// list (scanned from a QR code or typed by hand) is always preserved.
  static func selection(
    afterLoading waitingSessionIds: [String],
    previouslyWaiting: [String],
    current: String
  ) -> String {
    let trimmedCurrent = current.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedCurrent.isEmpty {
      return waitingSessionIds.count == 1 ? (waitingSessionIds.first ?? "") : ""
    }
    if previouslyWaiting.contains(trimmedCurrent), !waitingSessionIds.contains(trimmedCurrent) {
      return ""
    }
    return current
  }
}

@MainActor
private struct LinkAuthorizedDeviceStepView: View {
  @Bindable var viewModel: BackupHubViewModel
  var onApproved: (String) -> Void

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme

  @State private var selectedSessionId: String = ""
  @State private var codeInput: String = ""
  @State private var isLoadingSessions = false
  @State private var isApproving = false
  @State private var showingScanner = false
  @State private var scannedPayloadBanner: String?
  @State private var showManualSessionInput = false
  @State private var pastedPayloadInput: String = ""
  @State private var activeP2Rendezvous: PendingP2RendezvousScan?
  @State private var localError: String?

  private struct PendingP2RendezvousScan: Identifiable {
    let id = UUID()
    let payload: QrRendezvousQrPayload
    let rawJSON: String
  }

  private var cleanedSixDigits: String {
    RecoveryCodeFormatting.asciiDigitsOnly(codeInput, maxLength: 6)
  }

  /// With several devices waiting, the approver picks one. Catbird never picks for them.
  private var needsExplicitSessionChoice: Bool {
    PendingLinkSessionSelection.needsExplicitChoice(
      waitingSessionIds: viewModel.pendingOtcSessions.map(\.sessionIdHex),
      selectedSessionId: selectedSessionId
    )
  }

  private var canApprove: Bool {
    !isApproving
      && !selectedSessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && cleanedSixDigits.count == 6
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      Text("Approve a new Catbird device by scanning its QR code or entering its 6-digit code.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      if let localError {
        CatbirdNotice(tone: .danger, message: Text(localError))
      }

      if let scannedPayloadBanner {
        CatbirdNotice(tone: .info, message: Text(scannedPayloadBanner))
      }

      if BackupQRScannerSupport.isCameraScanningAvailable {
        Button {
          showingScanner = true
        } label: {
          Label(String(localized: "Scan QR Code"), systemImage: "qrcode.viewfinder")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      } else {
        Button {
          handlePastedQRFromClipboard()
        } label: {
          Label(String(localized: "Paste Pairing QR Payload"), systemImage: "doc.on.clipboard")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .accessibilityIdentifier("partridge-paste-qr-payload-button")
      }

      // Waiting Devices Auto-Discovery
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader(
          "Waiting Devices",
          actionTitle: "Refresh"
        ) {
          Task { @MainActor in await loadPendingSessions() }
        }

        if isLoadingSessions && viewModel.pendingOtcSessions.isEmpty {
          HStack(spacing: Space.sm) {
            ProgressView()
            Text("Looking for waiting devices…")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
          .padding(Space.md)
          .frame(maxWidth: .infinity, alignment: .leading)
          .catbirdCard(.embed, radius: .md)
        } else if viewModel.pendingOtcSessions.isEmpty {
          CatbirdNotice(
            tone: .neutral,
            message: Text(
              String(
                localized: "No devices are waiting right now. Open Link Another Device on your new device, then tap Refresh."
              )
            )
          )
        } else {
          if needsExplicitSessionChoice {
            CatbirdNotice(
              tone: .warning,
              message: Text(
                String(
                  localized: "More than one device is waiting. Choose the one you are approving. Its name and the time it started should match your new device."
                )
              )
            )
            .accessibilityIdentifier("labyrinth-respond-otc-choose-device")
          }
          VStack(spacing: Space.sm) {
            ForEach(viewModel.pendingOtcSessions, id: \.sessionIdHex) { session in
              waitingSessionRow(session)
            }
          }
        }
      }

      // 6-Digit Code Entry + 1-Tap Approve
      VStack(alignment: .leading, spacing: Space.sm) {
        Text("6-Digit Code from New Device")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))

        BackupCodeTextField(
          text: Binding(
            get: { codeInput },
            set: { codeInput = RecoveryCodeFormatting.format6Digit($0) }
          ),
          prompt: String(localized: "123 456"),
          label: String(localized: "6-digit pairing code"),
          leadingSystemImage: "number",
          isNumeric: true,
          isDisabled: isApproving,
          submitLabel: .done,
          onSubmit: {
            if canApprove {
              Task { @MainActor in await approveSelectedSession() }
            }
          }
        )
        .accessibilityIdentifier("labyrinth-respond-otc-code-input")

        Button {
          Task { @MainActor in await approveSelectedSession() }
        } label: {
          Label(String(localized: "Approve Device"), systemImage: "checkmark.shield.fill")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isApproving))
        .disabled(!canApprove)
        .accessibilityIdentifier("labyrinth-respond-otc-button")
      }

      // Tucked Manual Session ID Fallback for older clients
      DisclosureGroup(
        String(localized: "Enter Session ID manually"),
        isExpanded: $showManualSessionInput
      ) {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text("Only needed if the new device runs an older version of Catbird without automatic discovery.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)

          BackupCodeTextField(
            text: $selectedSessionId,
            prompt: String(localized: "32-character Session ID"),
            label: String(localized: "Session ID"),
            isDisabled: isApproving
          )
          .accessibilityIdentifier("labyrinth-respond-otc-session-input")

          Text("Or paste a QR pairing payload from a new device without using a camera:")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Space.xs)

          BackupCodeTextField(
            text: $pastedPayloadInput,
            prompt: String(localized: "Paste catbird-pair:// or QR JSON payload"),
            label: String(localized: "QR Pairing Payload"),
            isDisabled: isApproving
          )
          .accessibilityIdentifier("partridge-manual-qr-payload-input")

          Button {
            applyScannedRawInput(pastedPayloadInput)
          } label: {
            Label(String(localized: "Use Pasted Payload"), systemImage: "arrow.right.circle")
          }
          .buttonStyle(.catbird(.outline, size: .sm))
          .disabled(isApproving || pastedPayloadInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.top, Space.sm)
      }
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .modifier(
      BackupQRScannerSheetModifier(isPresented: $showingScanner) { scanned in
        handleScannedQR(scanned)
      }
    )
    .sheet(item: $activeP2Rendezvous) { scan in
      P2RendezvousApproveSheet(
        payload: scan.payload,
        rawJSON: scan.rawJSON,
        accountDID: appState?.userDID ?? viewModel.coordinator?.accountDid ?? "",
        delegationProvider: appState?.client,
        onCompleted: { message in
          viewModel.statusBanner = message
          onApproved(message)
        }
      )
    }
    .task {
      await prepareAndLoadSessions()
    }
  }

  private func handlePastedQRFromClipboard() {
    guard let raw = BackupClipboard.readString(), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      localError = String(localized: "Your clipboard doesn’t contain a pairing QR payload.")
      return
    }
    applyScannedRawInput(raw)
  }

  private func applyScannedRawInput(_ raw: String) {
    guard let scanned = ScannedPairingQR.parse(raw) else {
      localError = String(localized: "That isn’t a valid Catbird pairing QR payload.")
      return
    }
    pastedPayloadInput = ""
    handleScannedQR(scanned)
  }

  private func handleScannedQR(_ scanned: ScannedPairingQR) {
    localError = nil
    switch scanned {
    case .ownerMailboxOtc(let payload):
      // Populate fields & require explicit 1-tap Approve confirmation — never auto-approve!
      selectedSessionId = payload.sessionIdHex
      codeInput = RecoveryCodeFormatting.format6Digit(payload.code)
      scannedPayloadBanner = String(
        localized: "QR code scanned. Confirm the 6-digit code matches your new device, then tap Approve Device."
      )
    case .p2Rendezvous(let payload, let rawJSON):
      activeP2Rendezvous = PendingP2RendezvousScan(payload: payload, rawJSON: rawJSON)
    }
  }

  private func waitingSessionRow(_ session: PendingOtcSessionInfo) -> some View {
    let isSelected = selectedSessionId == session.sessionIdHex
    let name = viewModel.friendlyDeviceName(forPendingSession: session)
    let createdDate = Date(timeIntervalSince1970: TimeInterval(session.createdAtMs) / 1000.0)
    let relativeAge = createdDate.formatted(.relative(presentation: .named))

    return Button {
      if selectedSessionId != session.sessionIdHex {
        selectedSessionId = session.sessionIdHex
        scannedPayloadBanner = nil
      }
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(isSelected ? catbirdTheme.accentText : catbirdTheme.text(.tertiary))
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(verbatim: "\(name) · \(relativeAge)")
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))
          Text("Waiting for approval")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }

        Spacer(minLength: Space.sm)
      }
      .padding(Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdCard(isSelected ? .notice(.accent) : .embed, radius: .md)
    }
    .buttonStyle(.plain)
  }

  private func prepareAndLoadSessions() async {
    // Clear any abandoned stale pending offer on entry so direct approval never locks out.
    if let coordinator = viewModel.coordinator {
      try? await coordinator.cancelOtcPairing()
    }
    await loadPendingSessions()
  }

  private func loadPendingSessions() async {
    guard let coordinator = viewModel.coordinator else {
      if viewModel.pendingOtcSessions.count == 1, let only = viewModel.pendingOtcSessions.first {
        selectedSessionId = only.sessionIdHex
      }
      return
    }
    isLoadingSessions = true
    localError = nil
    defer { isLoadingSessions = false }

    await viewModel.refreshDeviceListDetectingMismatch(appState: appState)
    do {
      let sessions = try await coordinator.listPendingOtcSessions()
      let previouslyWaiting = viewModel.pendingOtcSessions.map(\.sessionIdHex)
      viewModel.pendingOtcSessions = sessions
      let nextSelection = PendingLinkSessionSelection.selection(
        afterLoading: sessions.map(\.sessionIdHex),
        previouslyWaiting: previouslyWaiting,
        current: selectedSessionId
      )
      if nextSelection != selectedSessionId {
        selectedSessionId = nextSelection
        scannedPayloadBanner = nil
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "LinkDeviceWizard")
        .error("Failed to load pending device pairing sessions: \(error.localizedDescription, privacy: .public)")
      localError = UserFacingError.message(
        for: error,
        action: String(localized: "load waiting devices", comment: "Action phrase when loading waiting device pairing sessions fails")
      )
    }
  }

  private func approveSelectedSession() async {
    guard let coordinator = viewModel.coordinator else { return }
    let sid = selectedSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = cleanedSixDigits
    guard !sid.isEmpty, digits.count == 6 else { return }

    isApproving = true
    localError = nil
    defer { isApproving = false }

    do {
      try await coordinator.respondOtcPairing(sessionIdHex: sid, sixDigitCode: digits)
      codeInput = ""
      selectedSessionId = ""
      scannedPayloadBanner = nil
      await viewModel.refreshStatus(appState: appState)
      let message = String(
        localized: "Device approved. Your new device will finish unlocking your encrypted chats automatically."
      )
      viewModel.statusBanner = message
      onApproved(message)
    } catch {
      Logger(subsystem: "blue.catbird", category: "LinkDeviceWizard")
        .error("Failed to approve device pairing session: \(error.localizedDescription, privacy: .public)")
      localError = UserFacingError.message(
        for: error,
        action: String(localized: "approve this device", comment: "Action phrase when approving a linked device fails")
      )
    }
  }
}

// MARK: - P2 Hybrid-PQ QR Rendezvous Approval Sheet (2-Digit Check Code + OS Biometrics)

@MainActor
private struct P2RendezvousApproveSheet: View {
  let payload: QrRendezvousQrPayload
  let rawJSON: String
  let accountDID: String
  let delegationProvider: (any DeviceDelegationAuthorizationProvider)?
  var onCompleted: (String) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var approver = QRDeviceRendezvousApprover()

  private var normalizedCheckCode: String? {
    QRDeviceRendezvousConfig.normalizedTwoDigitCheckCode(approver.checkCodeInput)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          switch approver.phase {
          case .idle, .loadingOffer:
            loadingView(String(localized: "Connecting securely to your new device…"))
          case .awaitingConfirmation(let deviceLabel, let supportsDelegation):
            confirmationView(deviceLabel: deviceLabel, supportsDelegation: supportsDelegation)
          case .approving:
            loadingView(String(localized: "Verifying and approving device…"))
          case .completed(_, let message):
            completedView(message: message)
          case .failed(let message):
            failedView(message: message)
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(String(localized: "Approve Sign-In"))
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Cancel"), role: .cancel) {
            Task { @MainActor in
              await approver.cancelAndDeleteChannel()
              dismiss()
            }
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .task {
      await approver.beginResponding(
        rawQRJSON: rawJSON,
        payload: payload,
        delegationProvider: delegationProvider,
        accountDID: accountDID.isEmpty ? nil : accountDID
      )
    }
    .onDisappear {
      Task { @MainActor in
        await approver.cancelAndDeleteChannel()
      }
    }
  }

  private func loadingView(_ text: String) -> some View {
    VStack(spacing: Space.md) {
      ProgressView()
      Text(text)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .padding(Space.xxl)
    .catbirdCard(.embed, radius: .lg)
  }

  private func confirmationView(deviceLabel: String, supportsDelegation: Bool) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          Image(systemName: "laptopcomputer.and.iphone")
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)

          Text(deviceLabel)
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
        }

        Text(
          supportsDelegation
            ? String(
              localized: "Your server supports passwordless device sign-in. Approving will sign in this device automatically without typing your password."
            )
            : String(
              localized: "After approving, your new device will complete standard sign-in with encrypted chat permissions bundled upfront."
            )
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Space.lg)
      .catbirdCard(.embed, radius: .lg)

      VStack(alignment: .leading, spacing: Space.sm) {
        Text("2-Digit Check Code Shown on New Device")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))

        BackupCodeTextField(
          text: Binding(
            get: { approver.checkCodeInput },
            set: { approver.checkCodeInput = RecoveryCodeFormatting.asciiDigitsOnly($0, maxLength: 2) }
          ),
          prompt: String(localized: "42"),
          label: String(localized: "2-digit check code"),
          leadingSystemImage: "number",
          isNumeric: true,
          submitLabel: .done,
          onSubmit: {
            if let code = normalizedCheckCode {
              Task { @MainActor in
                await approve(code: code)
              }
            }
          }
        )
        .accessibilityIdentifier("p2-rendezvous-check-code-input")

        Text("You’ll confirm with Face ID, Touch ID, or your device passcode before anything is sent.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .fixedSize(horizontal: false, vertical: true)
      }

      Button {
        guard let code = normalizedCheckCode else { return }
        Task { @MainActor in
          await approve(code: code)
        }
      } label: {
        Label(String(localized: "Approve Device"), systemImage: "faceid")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .disabled(normalizedCheckCode == nil || accountDID.isEmpty)
      .accessibilityIdentifier("p2-rendezvous-approve-button")
    }
  }

  private func approve(code: String) async {
    await approver.confirmAndSeal(
      enteredCheckCode: code,
      accountDID: accountDID,
      delegationProvider: delegationProvider
    )
    if case .completed(_, let message) = approver.phase {
      onCompleted(message)
      dismiss()
    }
  }

  private func completedView(message: String) -> some View {
    VStack(spacing: Space.lg) {
      CatbirdNotice(
        tone: .success,
        title: Text(String(localized: "Device Approved")),
        message: Text(message)
      )
      Button {
        onCompleted(message)
        dismiss()
      } label: {
        Text("Done")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }

  private func failedView(message: String) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .danger,
        title: Text(String(localized: "Couldn’t Approve Device")),
        message: Text(message)
      )
      Button {
        Task { @MainActor in
          await approver.cancelAndDeleteChannel()
          dismiss()
        }
      } label: {
        Text("Close")
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
    }
  }
}
