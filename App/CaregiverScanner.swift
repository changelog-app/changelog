import AVFoundation
import Core
import SwiftUI
import VisionKit

struct CaregiverScanner: View {
  enum Purpose { case invite, key }

  var purpose = Purpose.invite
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
          cameraPrompt(
            forKey ? "Scan a code for this log" : "Scan your partner’s invite",
            systemImage: "qrcode.viewfinder",
            description: forKey
              ? "Changelog uses the camera to read a code on an iPhone that’s already in this log."
              : "Changelog uses the camera to read the invite code on your partner’s iPhone."
          ) {
            SheetPrimaryButton(
              title: "Continue", id: "caregiverCameraContinue", enabled: true, insetsLabel: true,
              logs: false,
              action: requestCamera)
          }
        case .settings:
          cameraPrompt(
            "Camera access is off", systemImage: "camera",
            description: forKey
              ? "Allow camera access in Settings to scan a code."
              : "Allow camera access in Settings to scan an invite."
          ) {
            if let url = URL(string: UIApplication.openSettingsURLString) {
              SheetPrimaryButton(
                title: "Open Settings", id: "caregiverCameraSettings", enabled: true,
                insetsLabel: true, logs: false
              ) { openURL(url) }
            }
          }
        case .unavailable:
          ContentUnavailableView(
            forKey
              ? "This iPhone can’t scan a code right now."
              : "This iPhone can’t scan an invite right now.", systemImage: "qrcode.viewfinder")
        case .ready:
          reader
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(palette.background.ignoresSafeArea())
      .navigationTitle(forKey ? "Scan a code" : "Scan invite")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
      .onChange(of: scenePhase, initial: true) { refreshCamera() }
    }
    .presentationBackground(palette.background)
  }

  private var forKey: Bool { purpose == .key }

  private var instruction: LocalizedStringKey {
    forKey
      ? "In Changelog on the other iPhone, open Settings › Caregivers › Show a code for a new iPhone."
      : "Point your camera at the invite code on your partner’s iPhone."
  }

  private func cameraPrompt<Action: View>(
    _ title: LocalizedStringKey, systemImage: String, description: LocalizedStringKey,
    @ViewBuilder action: () -> Action
  ) -> some View {
    ScrollView {
      VStack(spacing: Pebble.Size.LogSheet.primaryGap) {
        ContentUnavailableView {
          Label(title, systemImage: systemImage)
        } description: {
          Text(description)
        }
        action()
          .padding(.horizontal, Pebble.Spacing.screenMargin)
      }
      .frame(maxWidth: .infinity)
    }
    .defaultScrollAnchor(.center, for: .alignment)
    .scrollBounceBehavior(.basedOnSize)
  }

  @ViewBuilder private var reader: some View {
    if fakeScanner {
      #if DEBUG && targetEnvironment(simulator)
        if forKey { Text(instruction).padding(.horizontal) }
        Button("Scan invite") {
          Task {
            do { receive(try await CaregiverQA.scan()) } catch { unavailable() }
          }
        }
        .accessibilityIdentifier("caregiverFakeScan")
      #endif
    } else if scenePhase == .active {
      Text(instruction)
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
      Report.problem(.openCamera, error)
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
      Report.problem(.openCamera, error)
      unavailable()
    }
  }
}
