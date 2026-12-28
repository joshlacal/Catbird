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
  @Environment(\.catbirdTheme) private var catbirdTheme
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
          permissionDeniedView
        } else if !isScannerAvailable {
          scannerUnavailableView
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
        manualHandleSheet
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
            comment: "Alert message when a scanned QR code does not point to a valid Bluesky profile."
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
          scannerUnavailableView
        }
      #else
        scannerUnavailableView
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

        viewfinderControlDock
          .padding(.horizontal, Space.xxl)
          .padding(.bottom, Space.xxl)
      }
    }
  }

  private var viewfinderControlDock: some View {
    HStack(spacing: Space.md) {
      Button {
        toggleTorch()
      } label: {
        dockItemLabel(
          systemImage: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill",
          title: String(localized: "Torch", comment: "Scanner control button toggling the camera flashlight.")
        )
      }
      .buttonStyle(.plain)
      .disabled(!isTorchAvailable)
      .accessibilityLabel(
        Text("Flashlight", comment: "VoiceOver label for the QR scanner torch toggle.")
      )
      .accessibilityValue(
        Text(
          isTorchOn ? "On" : "Off",
          comment: "VoiceOver state value for the QR scanner flashlight."
        )
      )

      PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
        dockItemLabel(
          systemImage: "photo.on.rectangle.angled",
          title: String(localized: "Photos", comment: "Scanner control button importing a QR code from the photo library.")
        )
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("Import QR from Photos", comment: "VoiceOver label for importing a QR code image from the photo library.")
      )

      Button {
        showManualEntry = true
      } label: {
        dockItemLabel(
          systemImage: "at",
          title: String(localized: "Handle", comment: "Scanner control button opening manual Bluesky handle entry.")
        )
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("Enter Handle", comment: "VoiceOver label for opening manual handle entry from the QR scanner.")
      )
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
    .background(CatbirdScrim.statusBackdrop, in: Radius.xl.shape)
  }

  private func dockItemLabel(systemImage: String, title: String) -> some View {
    VStack(spacing: Space.xs) {
      Image(systemName: systemImage)
        .catbirdSymbol(.toolbar, weight: .medium)
        .foregroundStyle(CatbirdScrim.inkPrimary)

      Text(title)
        .appFont(AppTextRole.caption.weight(.medium))
        .foregroundStyle(CatbirdScrim.inkSecondary)
        .lineLimit(1)
    }
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
  }

  // MARK: - Fallback / Permission Views

  private var permissionDeniedView: some View {
    VStack(spacing: Space.xl) {
      Spacer()

      Image(systemName: "camera.badge.ellipsis")
        .catbirdSymbol(.hero, weight: .regular)
        .foregroundStyle(CatbirdScrim.inkSecondary)

      VStack(spacing: Space.sm) {
        Text("Camera Access Needed")
          .appFont(AppTextRole.title2.weight(.bold))
          .foregroundStyle(CatbirdScrim.inkPrimary)

        Text("Turn on camera access for Catbird in Settings to scan Bluesky profile QR codes.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(CatbirdScrim.inkSecondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.x3l)
      }

      Spacer()

      VStack(spacing: Space.md) {
        Button {
          openSystemSettings()
        } label: {
          Text("Open Settings")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
          HStack(spacing: Space.sm) {
            Image(systemName: "photo.on.rectangle.angled")
            Text("Choose Photo")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

        Button("Enter Handle Manually") {
          showManualEntry = true
        }
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(CatbirdScrim.inkSecondary)
        .frame(minHeight: ControlHeight.minHitTarget)
        .padding(.top, Space.xs)
      }
      .padding(.horizontal, Space.xxl)
      .padding(.bottom, Space.xxl)
    }
  }

  private var scannerUnavailableView: some View {
    VStack(spacing: Space.xl) {
      Spacer()

      Image(systemName: "qrcode.viewfinder")
        .catbirdSymbol(.hero, weight: .regular)
        .foregroundStyle(CatbirdScrim.inkSecondary)

      VStack(spacing: Space.sm) {
        Text("QR Scanning Unavailable")
          .appFont(AppTextRole.title2.weight(.bold))
          .foregroundStyle(CatbirdScrim.inkPrimary)

        Text("QR code scanning isn’t available on this device. You can import a photo or enter a handle instead.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(CatbirdScrim.inkSecondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.x3l)
      }

      Spacer()

      VStack(spacing: Space.md) {
        Button {
          showManualEntry = true
        } label: {
          Text("Enter Handle Manually")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
          HStack(spacing: Space.sm) {
            Image(systemName: "photo.on.rectangle.angled")
            Text("Choose Photo")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      }
      .padding(.horizontal, Space.xxl)
      .padding(.bottom, Space.xxl)
    }
  }

  private var manualHandleSheet: some View {
    NavigationStack {
      VStack(spacing: Space.xl) {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text("Bluesky Handle", comment: "Field label for manually entering a Bluesky handle.")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.secondary))

          manualHandleField
        }
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.xl)

        Spacer()

        Button {
          submitManualHandle()
        } label: {
          Text("Go to Profile")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .disabled(manualHandleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .padding(.horizontal, Space.xl)
        .padding(.bottom, Space.xxl)
      }
      .background(catbirdTheme.surface(.grouped))
      .navigationTitle("Enter Handle")
      .modifier(ScannerInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            showManualEntry = false
          }
        }
      }
    }
    .catbirdSheetChrome(usesGroupedBackground: true)
  }

  @ViewBuilder
  private var manualHandleField: some View {
    let fieldLabel = String(
      localized: "Bluesky Handle",
      comment: "Accessibility label for manually entering a Bluesky handle."
    )
    #if os(iOS)
      CatbirdTextField(
        text: $manualHandleInput,
        prompt: "alice.bsky.social",
        label: fieldLabel,
        leadingSystemImage: "at",
        autocorrectionDisabled: true,
        keyboardType: .URL,
        textContentType: .username,
        autocapitalization: .never,
        submitLabel: .go,
        onSubmit: {
          submitManualHandle()
        }
      )
    #else
      CatbirdTextField(
        text: $manualHandleInput,
        prompt: "alice.bsky.social",
        label: fieldLabel,
        leadingSystemImage: "at",
        autocorrectionDisabled: true,
        submitLabel: .go,
        onSubmit: {
          submitManualHandle()
        }
      )
    #endif
  }

  // MARK: - Scanner Logic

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
      self.isScannerAvailable = DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    #else
      self.isScannerAvailable = false
    #endif

    if status == .notDetermined {
      AVCaptureDevice.requestAccess(for: .video) { granted in
        Task { @MainActor in
          self.cameraPermission = granted ? .authorized : .denied
          // VisionKit reports the scanner as unavailable until camera access is granted.
          #if os(iOS) && canImport(VisionKit)
            self.isScannerAvailable = DataScannerViewController.isSupported && DataScannerViewController.isAvailable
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
        comment: "Alert message when a scanned QR code does not point to a valid Bluesky profile."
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

private struct ScannerDarkNavBarModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    #else
      content
    #endif
  }
}

private struct ScannerInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

// MARK: - VisionKit Representable

#if os(iOS) && canImport(VisionKit)
  struct DataScannerRepresentable: UIViewControllerRepresentable {
    /// Changing the session restarts scanning after a code was rejected.
    var session: Int = 0
    var onScanned: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
      let scanner = DataScannerViewController(
        recognizedDataTypes: [.barcode(symbologies: [.qr])],
        qualityLevel: .balanced,
        recognizesMultipleItems: false,
        isHighFrameRateTrackingEnabled: false,
        isHighlightingEnabled: true
      )
      scanner.delegate = context.coordinator
      try? scanner.startScanning()
      return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {
      context.coordinator.onScanned = onScanned
      guard context.coordinator.lastSession != session else { return }
      context.coordinator.lastSession = session
      context.coordinator.hasFoundCode = false
      try? uiViewController.startScanning()
    }

    func makeCoordinator() -> Coordinator {
      Coordinator(session: session, onScanned: onScanned)
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
      var onScanned: (String) -> Void
      var hasFoundCode: Bool = false
      var lastSession: Int

      init(session: Int, onScanned: @escaping (String) -> Void) {
        self.lastSession = session
        self.onScanned = onScanned
      }

      func dataScanner(
        _ dataScanner: DataScannerViewController,
        didAdd addedItems: [RecognizedItem],
        allItems: [RecognizedItem]
      ) {
        guard !hasFoundCode else { return }
        for item in addedItems {
          if case .barcode(let barcode) = item, let payload = barcode.payloadStringValue {
            hasFoundCode = true
            dataScanner.stopScanning()
            DispatchQueue.main.async {
              self.onScanned(payload)
            }
            break
          }
        }
      }
    }
  }
#endif
