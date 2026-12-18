import AVFoundation
import SwiftUI
import VisionKit

struct CaregiverScanner: View {
  let scanned: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @State private var ready = false
  @State private var error: String?
  @State private var finished = false

  var body: some View {
    NavigationStack {
      VStack(spacing: Pebble.Spacing.cardPaddingHorizontal) {
        if let error {
          ContentUnavailableView(error, systemImage: "qrcode.viewfinder")
        } else if fakeScanner {
          #if DEBUG && targetEnvironment(simulator)
            Button("Scan practice invite") {
              Task {
                do { receive(try await CaregiverQA.scan()) } catch { unavailable() }
              }
            }
            .accessibilityIdentifier("caregiverFakeScan")
          #endif
        } else if ready && scenePhase == .active {
          Text("Point your camera at the invite code on your partner’s iPhone.")
            .padding(.horizontal)
          QRReader(receive: receive, unavailable: unavailable)
        } else {
          ProgressView("Opening camera")
        }
      }
      .navigationTitle("Scan invite")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
      .task {
        guard !fakeScanner, DataScannerViewController.isSupported else {
          if !fakeScanner { unavailable() }
          return
        }
        let allowed = await AVCaptureDevice.requestAccess(for: .video)
        guard !Task.isCancelled else { return }
        if allowed, DataScannerViewController.isAvailable {
          ready = true
        } else {
          error =
            allowed ? "Camera unavailable" : "Allow camera access in Settings to scan an invite."
        }
      }
    }
  }

  private var fakeScanner: Bool {
    #if DEBUG && targetEnvironment(simulator)
      return CaregiverQA.fakeScanner
    #else
      return false
    #endif
  }

  private func receive(_ value: String) {
    guard !finished, scenePhase == .active else { return }
    finished = true
    scanned(value)
    dismiss()
  }

  private func unavailable() { error = "This iPhone can’t scan an invite right now." }
}

private struct QRReader: UIViewControllerRepresentable {
  let receive: (String) -> Void
  let unavailable: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(receive: receive, unavailable: unavailable) }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])],
      recognizesMultipleItems: false, isGuidanceEnabled: true, isHighlightingEnabled: true)
    scanner.delegate = context.coordinator
    return scanner
  }

  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
    guard !scanner.isScanning else { return }
    do { try scanner.startScanning() } catch {
      Task { @MainActor in unavailable() }
    }
  }

  static func dismantleUIViewController(
    _ scanner: DataScannerViewController, coordinator: Coordinator
  ) {
    scanner.stopScanning()
  }

  @MainActor
  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let receive: (String) -> Void
    let unavailable: () -> Void

    init(receive: @escaping (String) -> Void, unavailable: @escaping () -> Void) {
      self.receive = receive
      self.unavailable = unavailable
    }

    func dataScanner(
      _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for case .barcode(let barcode) in addedItems {
        if let value = barcode.payloadStringValue {
          receive(value)
          return
        }
      }
    }

    func dataScanner(
      _ dataScanner: DataScannerViewController,
      becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) {
      unavailable()
    }
  }
}
