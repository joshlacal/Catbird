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
    var onStartupFailure: (Error) -> Void = { _ in }

    func makeUIViewController(context: Context) -> DataScannerViewController {
      let scanner = DataScannerViewController(
        recognizedDataTypes: [.barcode(symbologies: [.qr])],
        qualityLevel: .balanced,
        recognizesMultipleItems: false,
        isHighFrameRateTrackingEnabled: false,
        isHighlightingEnabled: true
      )
      scanner.delegate = context.coordinator
      _ = context.coordinator.startSession {
        try scanner.startScanning()
      }
      return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {
      context.coordinator.onScanned = onScanned
      context.coordinator.onStartupFailure = onStartupFailure
      _ = context.coordinator.restartIfNeeded(session: session) {
        try uiViewController.startScanning()
      }
    }

    func makeCoordinator() -> Coordinator {
      Coordinator(
        session: session,
        onScanned: onScanned,
        onStartupFailure: onStartupFailure
      )
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
      var onScanned: (String) -> Void
      var onStartupFailure: (Error) -> Void
      var hasFoundCode: Bool = false
      var lastSession: Int

      init(
        session: Int,
        onScanned: @escaping (String) -> Void,
        onStartupFailure: @escaping (Error) -> Void = { _ in }
      ) {
        self.lastSession = session
        self.onScanned = onScanned
        self.onStartupFailure = onStartupFailure
      }

      @discardableResult
      func startSession(
        _ start: () throws -> Void,
        dispatchFailure: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
      ) -> Bool {
        do {
          try start()
          return true
        } catch {
          let reportFailure = onStartupFailure
          dispatchFailure {
            reportFailure(error)
          }
          return false
        }
      }

      @discardableResult
      func restartIfNeeded(
        session: Int,
        start: () throws -> Void,
        dispatchFailure: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
      ) -> Bool {
        guard lastSession != session else { return false }
        lastSession = session
        hasFoundCode = false
        return startSession(start, dispatchFailure: dispatchFailure)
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
