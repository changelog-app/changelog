import SwiftUI

enum BackupShareOutcome: Sendable {
  case shared, cancelled, failed
}

struct BackupShareSheet: UIViewControllerRepresentable {
  let export: BackupExport
  let finished: @MainActor @Sendable (BackupShareOutcome) -> Void

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(
      activityItems: [export.url], applicationActivities: nil)
    let export = export
    let finished = finished
    controller.completionWithItemsHandler = { @Sendable _, completed, _, error in
      let outcome: BackupShareOutcome
      if error != nil {
        outcome = .failed
      } else {
        outcome = completed ? .shared : .cancelled
      }
      Task { @MainActor in
        await BackupFiles.shared.remove(export)
        finished(outcome)
      }
    }
    return controller
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}

  func makeCoordinator() -> BackupExport { export }

  static func dismantleUIViewController(
    _ controller: UIActivityViewController, coordinator: BackupExport
  ) {
    Task { await BackupFiles.shared.remove(coordinator) }
  }
}
