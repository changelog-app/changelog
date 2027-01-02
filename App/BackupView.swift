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
  @Binding var isWorking: Bool
  /// Set by a sheet that has its own way out.
  private var restored: (() -> Void)?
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
  @State private var page: Preview?
  @State private var busy: BackupOperation?
  @State private var message: String?
  @State private var blocked: BackupRefusal.Notice?
  @State private var importing = false
  @State private var share: BackupExport?
  @State private var archives: [UUID] = []
  @State private var archiveJournal: Journal?
  @State private var didStart = false
  @State private var didShare = false

  init(
    store: QuickLogStore, start: Start, isWorking: Binding<Bool>, restored: (() -> Void)? = nil
  ) {
    self.store = store
    self.start = start
    _isWorking = isWorking
    self.restored = restored
  }

  var body: some View {
    let title = didShare ? "Journal backup" : (page?.title ?? start.rawValue)
    SettingsPage(title: title, spacing: Pebble.Size.SettingsGroup.sectionGap) {
      if let busy {
        ProgressView(busy.rawValue)
          .accessibilityIdentifier("backupProgress")
        #if DEBUG && targetEnvironment(simulator)
          if QAHooks.enabled, UserDefaults.standard.bool(forKey: "qaSlowBackup") {
            Button("Request Open Today") {
              NotificationCenter.default.post(
                name: OpenTodayForTimerIntent.notification, object: nil)
            }
            .accessibilityIdentifier("qaBackupOpenToday")
          }
        #endif
      } else if let page {
        content(page)
      } else if let blocked {
        BackupRefusalNotice(notice: blocked)
        if !archives.isEmpty { restartAction }
      } else if !didShare {
        restartAction
      }
      result
    }
    .navigationBarBackButtonHidden(busy != nil || page != nil || didShare)
    .toolbar {
      if busy == nil && page != nil && restored == nil {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("backupCancel")
        }
      } else if busy == nil && didShare {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("backupDone")
        }
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url):
        run(.readFile) { try await showRestore(BackupFiles.shared.read(url)) }
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          report(BackupOperation.readFile.message(for: error))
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
        run(.readJournal, refusal: .export(store.sharingSourceJournal)) {
          await loadArchives()
          if archives.isEmpty && message == nil { try await showJournalPreview() }
        }
      case .restore: chooseFile()
      }
    }
  }

  @ViewBuilder private var restartAction: some View {
    switch start {
    case .export:
      SettingsAction("Export backup", symbol: "square.and.arrow.up", action: readJournal)
        .accessibilityIdentifier("backupExport")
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
      Text(BackupMessages.exportNotice)
        .accessibilityIdentifier("backupExportNotice")
      SettingsAction("Share backup", symbol: "square.and.arrow.up") {
        run(.prepareShare) { try await prepareShare(preview.backup) }
      }
      .accessibilityIdentifier("backupShare")
    case .restore(let preview):
      summary(preview)
      Text("Existing events stay on this iPhone. Matching events won’t be added twice.")
        .accessibilityIdentifier("backupMergeNotice")
      if let notice = BackupMessages.includes(preview.backup.birthDetails.values) {
        Text(notice).accessibilityIdentifier("backupBirthDetails")
      }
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
    VStack(alignment: .leading, spacing: 4) {
      SettingsCount(text: eventCount(preview)).accessibilityIdentifier("backupCount")
      Text(range(preview)).accessibilityIdentifier("backupRange")
      Text(units(preview.backup)).foregroundStyle(palette.textSecondary)
    }
    .padding(.horizontal, Pebble.Size.SettingsGroup.rowPadding.leading)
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
}

extension BackupContent {
  private func readJournal() {
    run(.readJournal, refusal: .export(store.sharingSourceJournal)) {
      try await showJournalPreview()
    }
  }

  private func showJournalPreview() async throws {
    let backup = try await store.backup(
      volumeUnit: preferences.volumeUnit, growthUnits: preferences.growthUnits)
    page = .export(await BackupFiles.shared.preview(backup))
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
    run(.restore, refusal: .restore(store.sharingSourceJournal)) {
      let changedUnits = unitsWillChange(backup)
      let old = store.birth.values
      let count = try await store.restore(backup)
      page = nil
      var result: String
      switch count {
      case 0: result = changedUnits ? "All events were already here." : "Already up to date."
      case 1: result = "Restored 1 event."
      default: result = "Restored \(count.formatted()) events."
      }
      if store.birth.values != old, let names = store.birth.values.names {
        result = (count == 0 ? "" : result + " ") + "Restored \(names)."
      }
      if changedUnits { result += " Display units updated." }
      if store.phase == .unavailable { result += " Reopen the journal to see your entries." }
      report(result)
      if store.phase != .unavailable { restored?() }
    }
  }

  private func run(
    _ operation: BackupOperation, refusal: BackupRefusal? = nil,
    work: @escaping @MainActor () async throws -> Void
  ) {
    guard busy == nil else { return }
    busy = operation
    isWorking = true
    message = nil
    blocked = nil
    Task {
      defer { (busy, isWorking) = (nil, false) }
      do {
        #if DEBUG && targetEnvironment(simulator)
          if QAHooks.enabled, UserDefaults.standard.bool(forKey: "qaSlowBackup") {
            try await Task.sleep(for: .seconds(12))
          }
        #endif
        try await work()
      } catch JournalError.unsupportedHistory where refusal != nil {
        page = nil
        blocked = await refusal?.notice()
        if let blocked { AccessibilityNotification.Announcement(blocked.message).post() }
      } catch {
        Report.problem(operation.step, error)
        report(operation.message(for: error))
      }
    }
  }

  private func report(_ text: String) {
    message = text
    AccessibilityNotification.Announcement(text).post()
  }
}

extension BackupContent {
  private func loadArchives() async {
    guard store.accountFiles != nil else { return }
    do {
      let journal = store.sharingSourceJournal
      archives = try await journal.archivedLogIDs()
      archiveJournal = journal
    } catch {
      Report.problem(.makeBackup, error)
      report("Couldn’t read the list of archived entries on this iPhone.")
    }
  }

  @ViewBuilder private var archiveExports: some View {
    if let archiveJournal {
      ForEach(Array(archives.enumerated()), id: \.element) { index, id in
        let title: LocalizedStringKey =
          archives.count == 1 ? "Export archived entries" : "Export archived entries (\(index + 1))"
        SettingsAction(title, symbol: "archivebox") {
          run(.readJournal, refusal: .archive(archiveJournal, id)) {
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
      if QAHooks.enabled, UserDefaults.standard.bool(forKey: "qaCompleteBackupShare") {
        await BackupFiles.shared.remove(export)
        finishShare(.shared)
        return
      }
    #endif
    share = export
  }
  private func finishShare(_ outcome: BackupShareOutcome) {
    share = nil
    switch outcome {
    case .failed:
      Report.problem(.shareBackup)
      report("Couldn’t share the backup. Try again.")
    case .shared:
      SettingsPreferences.recordBackupShare(completed: true, failed: false)
      AppReports.shared.use(.backup)
      page = nil
      didShare = true
      report("Backup shared.")
    case .cancelled: break
    }
  }
}

struct BackupRefusalNotice: View {
  let notice: BackupRefusal.Notice
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(notice.headline)
        .font(Pebble.TypeStyle.cardTitle)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .background { palette.surfaceRecessed.padding(.horizontal, -Pebble.Spacing.readingInset) }
      Text(notice.update)
      Text(notice.outcome)
    }
    .padding(.horizontal, Pebble.Spacing.readingInset - Pebble.Spacing.screenMargin)
    .padding(.top, -Pebble.Spacing.screenMargin)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(notice.message)
    .accessibilityAddTraits(.isStaticText)
    .accessibilityIdentifier("backupResult")
  }
}
