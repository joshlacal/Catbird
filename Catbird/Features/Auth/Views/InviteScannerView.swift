import AVFoundation
import OSLog
import Petrel
import PhotosUI
import SwiftUI

#if os(iOS) && canImport(VisionKit)
  import VisionKit
#endif

/// QR code scanner view for scanning Bluesky profile invite codes (G66).
public struct InviteScannerView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase

  public var onScannedProfile: ((String) -> Void)?

  @State private var scannerState = InviteScannerState()
  @State private var manualHandleInput: String = ""
  @State private var showManualEntry: Bool = false
  @State private var selectedPhotoItem: PhotosPickerItem?

  private let logger = Logger(subsystem: "blue.catbird", category: "InviteScannerView")

  private static let reticleSize: CGFloat = 260

  public init(onScannedProfile: ((String) -> Void)? = nil) {
    self.onScannedProfile = onScannedProfile
  }

  public var body: some View {
    NavigationStack {
      ZStack {
        CatbirdScrim.backdrop.ignoresSafeArea()

        switch scannerState.mode {
        case .permissionDenied:
          InviteScannerPermissionDeniedView(
            selectedPhotoItem: $selectedPhotoItem,
            onOpenSettings: openSystemSettings,
            onOpenManualEntry: { showManualEntry = true }
          )
        case .unavailable:
          InviteScannerUnavailableView(
            selectedPhotoItem: $selectedPhotoItem,
            onOpenManualEntry: { showManualEntry = true }
          )
        case .activeScanner:
          activeScannerView
        }
      }
      .navigationTitle("Scan QR Code")
      .modifier(ScannerDarkNavBarModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
        }
      }
      .task {
        refreshScannerEnvironment(requestAccessIfNeeded: true)
      }
      .onChange(of: scenePhase) { _, newPhase in
        if newPhase == .active {
          refreshScannerEnvironment(requestAccessIfNeeded: false)
        } else {
          setTorch(enabled: false)
        }
      }
      .onDisappear {
        setTorch(enabled: false)
      }
      .onChange(of: selectedPhotoItem) { _, newItem in
        guard let newItem else { return }
        Task { @MainActor in
          await decodeSelectedPhoto(newItem)
          selectedPhotoItem = nil
        }
      }
      .sheet(isPresented: $showManualEntry) {
        InviteManualHandleSheet(
          manualHandleInput: $manualHandleInput,
          onCancel: { showManualEntry = false },
          onSubmit: submitManualHandle
        )
      }
      .alert(
        "Invalid QR Code",
        isPresented: Binding(
          get: { scannerState.errorMessage != nil },
          set: { if !$0 { scannerState.retryAfterError() } }
        )
      ) {
        Button("Try Again", role: .cancel) {
          scannerState.retryAfterError()
        }
      } message: {
        if let errorMessage = scannerState.errorMessage {
          Text(errorMessage)
        } else {
          Text(
            "This QR code doesn’t link to a Bluesky profile.",
            comment: "Alert message when a scanned QR code is not a valid Bluesky profile."
          )
        }
      }
    }
  }

  // MARK: - Active Scanner View

  private var activeScannerView: some View {
    ZStack {
      #if os(iOS) && canImport(VisionKit)
        DataScannerRepresentable(
          session: scannerState.scanSession,
          onScanned: handleScannedString,
          onStartupFailure: handleScannerStartupFailure
        )
        .ignoresSafeArea()
      #endif

      VStack(spacing: Space.xl) {
        Spacer()

        ZStack {
          Radius.xl.shape
            .stroke(CatbirdScrim.inkSecondary, lineWidth: 3)
            .frame(width: Self.reticleSize, height: Self.reticleSize)

          Image(systemName: "viewfinder")
            .catbirdSymbol(.hero, weight: .regular)
            .foregroundStyle(CatbirdScrim.inkSecondary)
            .accessibilityHidden(true)
        }

        Text("Align the QR code within the frame")
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .padding(.horizontal, Space.lg)
          .padding(.vertical, Space.sm)
          .background(CatbirdScrim.statusBackdrop)
          .catbirdClipCapsule()

        Spacer()

        InviteScannerControlDock(
          isTorchOn: scannerState.isTorchOn,
          isTorchAvailable: scannerState.canToggleTorch,
          selectedPhotoItem: $selectedPhotoItem,
          onToggleTorch: toggleTorch,
          onOpenManualEntry: { showManualEntry = true }
        )
        .padding(.horizontal, Space.xxl)
        .padding(.bottom, Space.xxl)
      }
    }
  }
}

// MARK: - Scanner Logic

extension InviteScannerView {
  private func openSystemSettings() {
    #if os(iOS)
      if let url = URL(string: UIApplication.openSettingsURLString) {
        openURL(url)
      }
    #endif
  }

  private func submitManualHandle() {
    let clean = manualHandleInput.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    guard !clean.isEmpty else { return }
    showManualEntry = false
    navigateToProfile(handleOrDID: clean)
  }

  private func hardwareTorchAvailability() -> Bool {
    #if os(iOS)
      return AVCaptureDevice.default(for: .video)?.hasTorch ?? false
    #else
      return false
    #endif
  }

  private func hardwareScannerAvailability() -> Bool {
    #if os(iOS) && canImport(VisionKit)
      return DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    #else
      return false
    #endif
  }

  private func toggleTorch() {
    scannerState.toggleTorch { targetState in
      applyHardwareTorch(enabled: targetState)
    }
  }

  private func setTorch(enabled: Bool) {
    if enabled, !scannerState.canToggleTorch {
      scannerState.setTorchOn(false)
      return
    }
    let applied = applyHardwareTorch(enabled: enabled)
    scannerState.setTorchOn(enabled && applied)
  }

  @discardableResult
  private func applyHardwareTorch(enabled: Bool) -> Bool {
    #if os(iOS)
      guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
        return false
      }
      if !enabled, !scannerState.isTorchOn, device.torchMode == .off {
        return true
      }
      do {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if enabled {
          try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
        } else {
          device.torchMode = .off
        }
        PlatformHaptics.selection()
        return true
      } catch {
        logger.warning("Failed to configure camera torch: \(error.localizedDescription)")
        return false
      }
    #else
      return false
    #endif
  }

  private func decodeSelectedPhoto(_ item: PhotosPickerItem) async {
    guard let data = try? await item.loadTransferable(type: Data.self) else {
      scannerState.setErrorMessage(
        String(
          localized: "Unable to read the selected photo.",
          comment: "Alert message when loading a selected photo from the library fails."
        )
      )
      return
    }
    guard let payload = InviteURLHelper.decodeQRCode(from: data) else {
      scannerState.setErrorMessage(
        String(
          localized: "No QR code was found in that photo.",
          comment: "Alert message when a selected photo contains no recognizable QR code."
        )
      )
      return
    }
    handleScannedString(payload)
  }

  private func refreshScannerEnvironment(requestAccessIfNeeded: Bool) {
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    scannerState.refreshEnvironment(
      authorizationStatus: status,
      scannerAvailable: hardwareScannerAvailability(),
      torchAvailable: hardwareTorchAvailability()
    )
    if !scannerState.canToggleTorch {
      setTorch(enabled: false)
    }

    if requestAccessIfNeeded, status == .notDetermined {
      AVCaptureDevice.requestAccess(for: .video) { granted in
        Task { @MainActor in
          scannerState.refreshEnvironment(
            authorizationStatus: granted ? .authorized : .denied,
            scannerAvailable: hardwareScannerAvailability(),
            torchAvailable: hardwareTorchAvailability()
          )
          if !scannerState.canToggleTorch {
            setTorch(enabled: false)
          }
        }
      }
    }
  }

  private func handleScannerStartupFailure(_ error: Error) {
    logger.warning("Failed to start QR scanner: \(error.localizedDescription)")
    setTorch(enabled: false)
    scannerState.handleStartupFailure()
  }

  private func handleScannedString(_ string: String) {
    guard let handleOrDID = scannerState.handleScannedPayload(string) else {
      logger.warning("Scanned invalid payload: \(string)")
      return
    }

    logger.info("Successfully scanned Bluesky profile: \(handleOrDID)")
    navigateToProfile(handleOrDID: handleOrDID)
  }

  private func navigateToProfile(handleOrDID: String) {
    setTorch(enabled: false)
    if let onScannedProfile {
      onScannedProfile(handleOrDID)
      dismiss()
    } else {
      // Dismiss scanner sheet and use app navigation
      dismiss()
      Task { @MainActor in
        if let url = URL(string: "https://bsky.app/profile/\(handleOrDID)") {
          _ = sceneContext.urlHandler.handle(url)
        }
      }
    }
  }
}
