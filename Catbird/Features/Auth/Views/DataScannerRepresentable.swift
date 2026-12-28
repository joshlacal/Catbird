//
//  DataScannerRepresentable.swift
//  Catbird
//
//  VisionKit DataScannerViewController bridge used by InviteScannerView.
//

import SwiftUI

#if os(iOS) && canImport(VisionKit)
  import VisionKit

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
