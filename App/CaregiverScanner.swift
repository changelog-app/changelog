import AVFoundation
import Core
import SwiftUI
import VisionKit

struct CaregiverScanner: View {
  let scanned: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase
  @State private var camera = CaregiverCamera.checking
  @State private var finished = false

  var body: some View {
    NavigationStack {
      VStack(spacing: Pebble.Spacing.cardPaddingHorizontal) {
        switch camera {
        case .checking:
          ProgressView("Opening camera")
        case .explain:
          ContentUnavailableView {
            Label("Scan your partner’s invite", systemImage: "qrcode.viewfinder")
          } description: {
            Text("Changelog uses the camera to read the invite code on your partner’s iPhone.")
          } actions: {
            Button("Continue", action: requestCamera)
              .buttonStyle(.borderedProminent)
              .accessibilityIdentifier("caregiverCameraContinue")
          }
        case .settings:
          ContentUnavailableView {
            Label("Camera access is off", systemImage: "camera")
          } description: {
            Text("Allow camera access in Settings to scan an invite.")
          } actions: {
            if let url = URL(string: UIApplication.openSettingsURLString) {
              Button("Open Settings") { openURL(url) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("caregiverCameraSettings")
            }
          }
        case .unavailable:
          ContentUnavailableView(
            "This iPhone can’t scan an invite right now.", systemImage: "qrcode.viewfinder")
        case .ready:
          reader
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(palette.background.ignoresSafeArea())
      .navigationTitle("Scan invite")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
      .onChange(of: scenePhase, initial: true) { refreshCamera() }
    }
    .presentationBackground(palette.background)
  }

  @ViewBuilder private var reader: some View {
    if fakeScanner {
      #if DEBUG && targetEnvironment(simulator)
        Button(SyncPolicy.realDataEnabled ? "Scan invite" : "Scan practice invite") {
          Task {
            do { receive(try await CaregiverQA.scan()) } catch { unavailable() }
          }
        }
        .accessibilityIdentifier("caregiverFakeScan")
      #endif
    } else if scenePhase == .active {
      Text("Point your camera at the invite code on your partner’s iPhone.")
        .padding(.horizontal)
      QRReader(receive: receive, unavailable: unavailable)
    }
  }

  private func refreshCamera() {
    #if DEBUG && targetEnvironment(simulator)
      if fakeScanner {
        guard camera == .checking else { return }
        switch CaregiverQA.camera {
        case "explain": camera = .explain
        case "denied": camera = .settings
        default: camera = .ready
        }
        return
      }
    #endif
    camera.refresh(
      active: scenePhase == .active, supported: DataScannerViewController.isSupported,
      status: AVCaptureDevice.authorizationStatus(for: .video),
      available: DataScannerViewController.isAvailable)
  }

  private func requestCamera() {
    if fakeScanner {
      camera = .ready
      return
    }
    camera = .checking
    Task {
      _ = await AVCaptureDevice.requestAccess(for: .video)
      refreshCamera()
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

  private func unavailable() {
    guard camera == .ready else { return }
    camera = .unavailable
  }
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
