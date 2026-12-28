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

  public var onScannedProfile: ((String) -> Void)?

  @State private var cameraPermission: AVAuthorizationStatus = .notDetermined
  @State private var isScannerAvailable: Bool = false
  @State private var errorMessage: String?
  @State private var manualHandleInput: String = ""
  @State private var showManualEntry: Bool = false
  @State private var isTorchOn: Bool = false
  @State private var isTorchAvailable: Bool = false
  @State private var selectedPhotoItem: PhotosPickerItem?
  /// Incremented to restart scanning after an unrecognized code.
  @State private var scanSession: Int = 0

  private let logger = Logger(subsystem: "blue.catbird", category: "InviteScannerView")

  private static let reticleSize: CGFloat = 260

  public init(onScannedProfile: ((String) -> Void)? = nil) {
    self.onScannedProfile = onScannedProfile
  }

  public var body: some View {
    NavigationStack {
      ZStack {
        CatbirdScrim.backdrop.ignoresSafeArea()

        if cameraPermission == .denied || cameraPermission == .restricted {
          InviteScannerPermissionDeniedView(
            selectedPhotoItem: $selectedPhotoItem,
            onOpenSettings: openSystemSettings,
            onOpenManualEntry: { showManualEntry = true }
          )
        } else if !isScannerAvailable {
          InviteScannerUnavailableView(
            selectedPhotoItem: $selectedPhotoItem,
            onOpenManualEntry: { showManualEntry = true }
          )
        } else {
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
        checkCameraPermissionAndAvailability()
        refreshTorchAvailability()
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
          get: { errorMessage != nil },
          set: { if !$0 { errorMessage = nil } }
        )
      ) {
        Button("Try Again", role: .cancel) {
          errorMessage = nil
          scanSession += 1
        }
      } message: {
        if let errorMessage {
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
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
          DataScannerRepresentable(session: scanSession) { recognizedString in
            handleScannedString(recognizedString)
          }
          .ignoresSafeArea()
        } else {
          InviteScannerUnavailableView(
            selectedPhotoItem: $selectedPhotoItem,
            onOpenManualEntry: { showManualEntry = true }
          )
        }
      #else
        InviteScannerUnavailableView(
          selectedPhotoItem: $selectedPhotoItem,
          onOpenManualEntry: { showManualEntry = true }
        )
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
          isTorchOn: isTorchOn,
          isTorchAvailable: isTorchAvailable,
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

  private func refreshTorchAvailability() {
    #if os(iOS)
      guard let device = AVCaptureDevice.default(for: .video) else {
        isTorchAvailable = false
        return
      }
      isTorchAvailable = device.hasTorch
    #else
      isTorchAvailable = false
    #endif
  }

  private func toggleTorch() {
    setTorch(enabled: !isTorchOn)
  }

  private func setTorch(enabled: Bool) {
    #if os(iOS)
      guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
        isTorchOn = false
        return
      }
      do {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if enabled {
          try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
          isTorchOn = true
        } else {
          device.torchMode = .off
          isTorchOn = false
        }
        PlatformHaptics.selection()
      } catch {
        logger.warning("Failed to configure camera torch: \(error.localizedDescription)")
        isTorchOn = false
      }
    #else
      isTorchOn = false
    #endif
  }

  private func decodeSelectedPhoto(_ item: PhotosPickerItem) async {
    guard let data = try? await item.loadTransferable(type: Data.self) else {
      errorMessage = String(
        localized: "Unable to read the selected photo.",
        comment: "Alert message when loading a selected photo from the library fails."
      )
      return
    }
    guard let payload = InviteURLHelper.decodeQRCode(from: data) else {
      errorMessage = String(
        localized: "No QR code was found in that photo.",
        comment: "Alert message when a selected photo contains no recognizable QR code."
      )
      return
    }
    handleScannedString(payload)
  }

  private func checkCameraPermissionAndAvailability() {
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    self.cameraPermission = status

    #if os(iOS) && canImport(VisionKit)
      self.isScannerAvailable =
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    #else
      self.isScannerAvailable = false
    #endif

    if status == .notDetermined {
      AVCaptureDevice.requestAccess(for: .video) { granted in
        Task { @MainActor in
          self.cameraPermission = granted ? .authorized : .denied
          // VisionKit reports the scanner as unavailable until camera access is granted.
          #if os(iOS) && canImport(VisionKit)
            self.isScannerAvailable =
              DataScannerViewController.isSupported && DataScannerViewController.isAvailable
          #endif
          self.refreshTorchAvailability()
        }
      }
    }
  }

  private func handleScannedString(_ string: String) {
    guard let handleOrDID = InviteURLHelper.parseProfilePayload(string) else {
      logger.warning("Scanned invalid payload: \(string)")
      self.errorMessage = String(
        localized: "This QR code doesn’t link to a Bluesky profile.",
        comment: "Alert message when a scanned QR code is not a valid Bluesky profile."
      )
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
