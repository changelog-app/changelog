import Core
import SwiftUI
import UniformTypeIdentifiers

struct BackupContent: View {
  enum Start: String {
    case export = "Export backup"
    case restore = "Restore backup"
  }

  let store: QuickLogStore
  let start: Start
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase
  private var preferences = SettingsPreferences()

  private enum Preview {
    case export(BackupPreview)
    case restore(BackupPreview)

    var title: String {
      switch self {
      case .export: Start.export.rawValue
      case .restore: "Restore preview"
      }
    }
  }
  private enum Operation: String {
    case readJournal = "Reading journal…"
    case prepareShare = "Preparing file…"
    case readFile = "Reading backup…"
    case restore = "Restoring backup…"

    var failure: String {
      switch self {
      case .readJournal: "Couldn’t read your journal to make a backup."
      case .prepareShare: "Couldn’t create the backup file. Check the free space on your iPhone."
      case .readFile: "Couldn’t read the file. Check that you can open it in Files."
      case .restore: "Couldn’t save the backup to this iPhone. Your journal hasn’t changed."
      }
    }
  }
  @State private var page: Preview?
  @State private var busy: Operation?
  @State private var message: String?
  @State private var importing = false
  @State private var share: BackupExport?
  @State private var archives: [UUID] = []
  @State private var archiveJournal: Journal?
  @State private var didStart = false
  @State private var didShare = false

  init(store: QuickLogStore, start: Start) {
    self.store = store
    self.start = start
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.cardPaddingHorizontal) {
        if let busy {
          ProgressView(busy.rawValue)
        } else if let page {
          content(page)
        } else if !didShare {
          restartAction
        }
        result
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Pebble.Spacing.screenMargin)
    }
    .foregroundStyle(palette.textPrimary)
    .background { PebbleBackground() }
    .navigationTitle(didShare ? "Journal backup" : (page?.title ?? start.rawValue))
    .navigationBarTitleDisplayMode(.inline)
    .pebbleInlineTitleColor()
    .navigationBarBackButtonHidden(busy != nil)
    .toolbar {
      if page != nil {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("backupCancel")
            .disabled(busy != nil)
        }
      } else if didShare {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("backupDone")
        }
      }
    }
    .accessibilityHidden(scenePhase != .active)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
    .interactiveDismissDisabled(busy != nil)
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url):
        run(.readFile) { try await showRestore(BackupFiles.shared.read(url)) }
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          report(Self.message(for: error, during: .readFile))
        }
      }
    }
    .sheet(item: $share) { export in
      BackupShareSheet(export: export) { finishShare($0) }
    }
    .task(id: scenePhase) {
      guard scenePhase == .active, !didStart else { return }
      didStart = true
      switch start {
      case .export:
        await loadArchives()
        if archives.isEmpty && message == nil { readJournal() }
      case .restore: chooseFile()
      }
    }
  }

  @ViewBuilder private var restartAction: some View {
    switch start {
    case .export:
      SettingsAction("Export backup", symbol: "square.and.arrow.up", action: readJournal)
        .accessibilityIdentifier("backupExport")
      if store.syncEnabled {
        Text("Export saves a copy of your practice journal.")
      }
      archiveExports
    case .restore:
      if !store.syncEnabled {
        SettingsAction("Restore backup", symbol: "folder", action: chooseFile)
          .accessibilityIdentifier("backupImport")
          .disabled(importing)
      }
    }
  }

  @ViewBuilder private var result: some View {
    if let message {
      Text(message)
        .font(.body.weight(.medium))
        .accessibilityIdentifier("backupResult")
    }
  }

  @ViewBuilder private func content(_ page: Preview) -> some View {
    switch page {
    case .export(let preview):
      summary(preview)
      Text("Anyone with this file can read your journal, including notes and entries you removed.")
        .accessibilityIdentifier("backupExportNotice")
      SettingsAction("Share backup", symbol: "square.and.arrow.up") {
        run(.prepareShare) { try await prepareShare(preview.backup) }
      }
      .accessibilityIdentifier("backupShare")
    case .restore(let preview):
      summary(preview)
      Text("Existing events stay on this iPhone. Matching events won’t be added twice.")
        .accessibilityIdentifier("backupMergeNotice")
      if unitsWillChange(preview.backup) {
        Text("Restoring also changes your display units to the ones shown above.")
      }
      SettingsAction("Restore backup", symbol: "square.and.arrow.down") {
        apply(preview.backup)
      }
      .accessibilityIdentifier("backupConfirm")
      .disabled(store.syncEnabled)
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
    preferences.volumeUnit != backup.volumeUnit || preferences.growthUnits != backup.growthUnits
  }

  private func readJournal() {
    run(.readJournal) {
      let backup = try await store.backup(
        volumeUnit: preferences.volumeUnit, growthUnits: preferences.growthUnits)
      page = .export(await BackupFiles.shared.preview(backup))
    }
  }

  private func chooseFile() {
    guard !store.syncEnabled, busy == nil, !importing else { return }
    message = nil
    #if DEBUG && targetEnvironment(simulator)
      if let fixture = QAHooks.backupFixture {
        run(.readFile) {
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
    guard !store.syncEnabled else { return }
    run(.restore) {
      let changedUnits = unitsWillChange(backup)
      let count = try await store.restore(backup)
      page = nil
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

  private func run(_ operation: Operation, work: @escaping @MainActor () async throws -> Void) {
    guard busy == nil else { return }
    busy = operation
    message = nil
    Task {
      defer { busy = nil }
      do {
        try await work()
      } catch {
        report(Self.message(for: error, during: operation))
      }
    }
  }

  private func report(_ text: String) {
    message = text
    AccessibilityNotification.Announcement(text).post()
  }
}

extension BackupContent {
  private static func message(for error: any Error, during operation: Operation) -> String {
    switch error {
    case BackupError.unsupportedVersion: "This backup needs a newer version of Changelog."
    case BackupError.invalidFile where operation == .readFile: "This file isn’t a Changelog backup."
    case JournalError.unsupportedHistory:
      "Your journal contains events this version of Changelog can’t back up or restore."
    case JournalError.restoreConflict: "This backup conflicts with your journal. Nothing changed."
    case JournalError.lineTooLong:
      "An event in this backup is too large to restore. Nothing changed."
    case JournalError.corrupted:
      "Changelog couldn’t read the journal on this iPhone. Nothing changed."
    case JournalError.verificationFailed:
      "Changelog couldn’t verify the restored copy. Your original journal hasn’t changed."
    case BackupStoreError.notReady:
      "Return to Today and resolve any unsaved entries, then try again."
    default: operation.failure
    }
  }
}

extension BackupContent {
  private func loadArchives() async {
    guard let directory = store.accountFiles?.directory else { return }
    do {
      let journal = try SharingJournal.select(
        directory: directory, realJournal: store.sharingSourceJournal)
      archives = try await journal.archivedLogIDs()
      archiveJournal = journal
    } catch {
      report("Couldn’t read the list of archived entries on this iPhone.")
    }
  }

  @ViewBuilder private var archiveExports: some View {
    if let archiveJournal {
      ForEach(Array(archives.enumerated()), id: \.element) { index, id in
        let title: LocalizedStringKey =
          archives.count == 1 ? "Export archived entries" : "Export archived entries (\(index + 1))"
        SettingsAction(title, symbol: "archivebox") {
          run(.readJournal) {
            let events = try await archiveJournal.archivedEvents(logID: id)
            page = .export(
              BackupPreview(
                Backup(
                  events: events, volumeUnit: preferences.volumeUnit,
                  growthUnits: preferences.growthUnits)))
          }
        }
        .accessibilityIdentifier("backupArchivedEntries")
      }
    }
  }

  private func prepareShare(_ backup: Backup) async throws {
    let export = try await BackupFiles.shared.export(backup)
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.failShare {
        await BackupFiles.shared.remove(export)
        finishShare(.failed)
        return
      }
    #endif
    share = export
  }

  private func finishShare(_ outcome: BackupShareOutcome) {
    share = nil
    switch outcome {
    case .failed: report("Couldn’t share the backup. Try again.")
    case .shared:
      SettingsPreferences.recordBackupShare(completed: true, failed: false)
      page = nil
      didShare = true
      report("Backup shared.")
    case .cancelled: break
    }
  }
}

private enum BackupShareOutcome: Sendable {
  case shared, cancelled, failed
}

private struct BackupShareSheet: UIViewControllerRepresentable {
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
