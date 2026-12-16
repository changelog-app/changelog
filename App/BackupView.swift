import Core
import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
  let store: QuickLogStore
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage("bottleVolumeUnit") private var volumeUnit = VolumeUnit.milliliters
  @AppStorage("growthUnits") private var growthUnits = GrowthUnits.metric

  private enum Page {
    case home
    case export(BackupPreview)
    case restore(BackupPreview)
  }
  @State private var page: Page = .home
  @State private var busy: String?
  @State private var message: String?
  @State private var importing = false
  @State private var share: BackupExport?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Pebble.Spacing.cardPaddingHorizontal) {
          if let busy {
            ProgressView(busy)
          } else {
            content
          }
          if let message {
            Text(message)
              .font(.body.weight(.medium))
              .accessibilityIdentifier("backupResult")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Pebble.Spacing.screenMargin)
      }
      .foregroundStyle(palette.textPrimary)
      .background { PebbleBackground() }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("backupDone")
            .disabled(busy != nil)
        }
      }
    }
    .interactiveDismissDisabled(busy != nil)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
    .presentationBackground(palette.background)
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url):
        run("Reading backup…") { try await showRestore(BackupFiles.shared.read(url)) }
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled { report(Self.readError(error)) }
      }
    }
    .sheet(item: $share) { export in
      BackupShareSheet(export: export) { failed in
        share = nil
        if failed { report("Couldn’t share the backup. Try again.") }
      }
    }
  }

  private var title: String {
    switch page {
    case .home: "Journal backup"
    case .export: "Export backup"
    case .restore: "Restore preview"
    }
  }

  @ViewBuilder private var content: some View {
    switch page {
    case .home:
      Text("Save a copy of your journal, or bring in a backup from Files.")
      action("Export backup", symbol: "square.and.arrow.up", id: "backupExport") {
        run("Reading journal…") {
          let backup = try await store.backup(volumeUnit: volumeUnit, growthUnits: growthUnits)
          page = .export(await BackupFiles.shared.preview(backup))
        }
      }
      action("Restore from Files", symbol: "folder", id: "backupImport", perform: chooseFile)
    case .export(let preview):
      summary(preview)
      Text("Anyone with this file can read your journal, including notes and entries you removed.")
        .accessibilityIdentifier("backupExportNotice")
      action("Share backup", symbol: "square.and.arrow.up", id: "backupShare") {
        run("Preparing file…") { share = try await BackupFiles.shared.export(preview.backup) }
      }
      cancel
    case .restore(let preview):
      summary(preview)
      Text("Existing events stay on this iPhone. Matching events won’t be added twice.")
        .accessibilityIdentifier("backupMergeNotice")
      if unitsWillChange(preview.backup) {
        Text("Restoring also changes your display units to the ones shown above.")
      }
      action("Restore backup", symbol: "square.and.arrow.down", id: "backupConfirm") {
        apply(preview.backup)
      }
      cancel
    }
  }

  private func summary(_ preview: BackupPreview) -> some View {
    VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
      Text(eventCount(preview)).font(.title2.bold()).accessibilityIdentifier("backupCount")
      Text(range(preview)).accessibilityIdentifier("backupRange")
      Text(units(preview.backup)).foregroundStyle(palette.textSecondary)
    }
    .padding(Pebble.Spacing.cardPaddingHorizontal)
    .frame(maxWidth: .infinity, alignment: .leading)
    .pebbleRecessed(radius: Pebble.Radius.estimateBox)
  }

  private func eventCount(_ preview: BackupPreview) -> String {
    let count = preview.backup.events.count
    return count == 1 ? "1 event" : "\(count.formatted()) events"
  }

  private func range(_ preview: BackupPreview) -> String {
    guard let first = preview.first, let last = preview.last else { return "No event dates" }
    let start = first.formatted(date: .abbreviated, time: .omitted)
    if Calendar.current.isDate(first, inSameDayAs: last) { return start }
    return "\(start) to \(last.formatted(date: .abbreviated, time: .omitted))"
  }

  private func units(_ backup: Backup) -> String {
    let volume = backup.volumeUnit == .milliliters ? "milliliters" : "fluid ounces"
    let growth = backup.growthUnits == .metric ? "kilograms and centimeters" : "pounds and inches"
    return "Volume: \(volume). Growth: \(growth)."
  }

  private func unitsWillChange(_ backup: Backup) -> Bool {
    volumeUnit != backup.volumeUnit || growthUnits != backup.growthUnits
  }

  private var cancel: some View {
    Button("Cancel") {
      page = .home
      message = nil
    }
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
    .accessibilityIdentifier("backupCancel")
  }

  private func action(
    _ title: String, symbol: String, id: String, perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) {
      Label(title, systemImage: symbol)
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
        .padding(.horizontal)
        .padding(.vertical, 4)
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
    .accessibilityIdentifier(id)
  }

  private func chooseFile() {
    message = nil
    #if DEBUG && targetEnvironment(simulator)
      if let fixture = QAHooks.backupFixture {
        run("Reading backup…") {
          try await showRestore(BackupFiles.shared.fixturePreview(fixture))
        }
        return
      }
    #endif
    importing = true
  }

  private func showRestore(_ preview: BackupPreview) {
    page = .restore(preview)
    AccessibilityNotification.Announcement(
      "Restore preview. \(eventCount(preview)). \(range(preview)). \(units(preview.backup))"
    ).post()
  }

  private func apply(_ backup: Backup) {
    run("Restoring backup…") {
      let changedUnits = unitsWillChange(backup)
      let count = try await store.restore(backup)
      page = .home
      var result: String
      switch count {
      case 0: result = changedUnits ? "All events were already here." : "Already up to date."
      case 1: result = "Restored 1 event."
      default: result = "Restored \(count.formatted()) events."
      }
      if changedUnits { result += " Display units updated." }
      if store.phase == .unavailable { result += " Reopen the journal to see your entries." }
      report(result)
    }
  }

  private func run(_ operation: String, work: @escaping @MainActor () async throws -> Void) {
    guard busy == nil else { return }
    busy = operation
    message = nil
    Task {
      defer { busy = nil }
      do {
        try await work()
      } catch {
        report(Self.readError(error))
      }
    }
  }

  private func report(_ text: String) {
    message = text
    AccessibilityNotification.Announcement(text).post()
  }

  private static func readError(_ error: any Error) -> String {
    switch error {
    case BackupError.unsupportedVersion: "This backup needs a newer version of Changelog."
    case BackupError.invalidFile: "This file isn’t a Changelog backup."
    case JournalError.unsupportedHistory:
      "Your journal contains events this version of Changelog can’t back up or restore."
    case JournalError.restoreConflict: "This backup conflicts with your journal. Nothing changed."
    case BackupStoreError.notReady:
      "Return to Today and resolve any unsaved entries, then try again."
    default: "Couldn’t finish. Check that the file is available and your iPhone has free space."
    }
  }
}

private struct BackupShareSheet: UIViewControllerRepresentable {
  let export: BackupExport
  let finished: @MainActor (Bool) -> Void

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(
      activityItems: [export.url], applicationActivities: nil)
    controller.completionWithItemsHandler = { _, _, _, error in
      Task { @MainActor in
        await BackupFiles.shared.remove(export)
        finished(error != nil)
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
