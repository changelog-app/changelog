import Core
import SwiftUI

enum HuckleberrySource {
  case file(URL)
  case unreadable
  #if DEBUG && targetEnvironment(simulator)
    case fixture(Data)
  #endif

  func read() async throws -> HuckleberryFile {
    switch self {
    case .file(let url): try await BackupFiles.shared.readCSV(url, timeZone: .current)
    case .unreadable: throw CocoaError(.fileReadUnknown)
    #if DEBUG && targetEnvironment(simulator)
      case .fixture(let data): try await BackupFiles.shared.readFixtureCSV(data, timeZone: .current)
    #endif
    }
  }
}

struct HuckleberryImportSheet: View {
  let store: QuickLogStore
  let source: HuckleberrySource
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase

  private enum Page {
    case reading
    case preview(HuckleberryPreview)
    case writing
    case result(String)
  }
  @State private var page: Page = .reading

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Pebble.Spacing.cardPaddingHorizontal) {
          switch page {
          case .reading: ProgressView("Reading export…")
          case .preview(let preview):
            HuckleberryDetails(preview: preview)
            Button {
              confirm(preview)
            } label: {
              Text("Import \(Self.entries(preview.count))")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
            }
            .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
            .disabled(preview.count == 0)
            .accessibilityIdentifier("huckleberryConfirm")
          case .writing: ProgressView("Importing entries…")
          case .result(let text):
            Text(text).font(.body.weight(.medium)).accessibilityIdentifier("backupResult")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Pebble.Spacing.screenMargin)
      }
      .foregroundStyle(palette.textPrimary)
      .background { PebbleBackground() }
      .navigationTitle("Huckleberry import")
      .pebbleInlineTitleColor()
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if case .result = page {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.accessibilityIdentifier("backupDone")
          }
        } else if !isWriting {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }.accessibilityIdentifier("huckleberryCancel")
          }
        }
      }
    }
    .interactiveDismissDisabled(isWriting)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
    .presentationBackground(palette.background)
    .task { await load() }
  }

  private var isWriting: Bool {
    if case .writing = page { return true }
    return false
  }

  private func load() async {
    guard case .reading = page else { return }
    let file: HuckleberryFile
    do {
      file = try await source.read()
    } catch {
      if !Task.isCancelled { finish(Self.readError(error)) }
      return
    }
    do {
      try Task.checkCancellation()
      let preview = try await store.previewImport(file)
      try Task.checkCancellation()
      page = .preview(preview)
      announce("Import preview. \(Self.entries(preview.count)) to import.")
    } catch {
      if !Task.isCancelled { finish(Self.journalError(error)) }
    }
  }

  private func confirm(_ preview: HuckleberryPreview) {
    guard case .preview = page, preview.count > 0 else { return }
    page = .writing
    Task {
      do {
        let count = try await store.confirmImport(preview)
        var result =
          count == 0
          ? "These entries are already in your journal." : "Imported \(Self.entries(count))."
        if store.phase == .unavailable { result += " Reopen the journal to see your entries." }
        finish(result)
      } catch {
        finish(Self.journalError(error))
      }
    }
  }

  fileprivate static func entries(_ count: Int) -> String {
    count == 1 ? "1 entry" : "\(count.formatted()) entries"
  }

  private static func readError(_ error: any Error) -> String {
    switch error {
    case HuckleberryError.unknownHeader: "This isn’t a Huckleberry export."
    case HuckleberryError.malformed(let line):
      "Line \(line) couldn’t be read. Nothing was imported."
    case HuckleberryError.tooLarge: "This export is too large. Choose a smaller Huckleberry export."
    default: "Couldn’t read the file. Check that you can open it in Files."
    }
  }

  private static func journalError(_ error: any Error) -> String {
    switch error {
    case BackupStoreError.notReady:
      "Return to Today and resolve any unsaved entries, then try again."
    case JournalError.invalidCorrection(.overlapsNursing):
      "A nursing session overlaps another feed. Nothing was imported."
    case JournalError.invalidCorrection(.overlapsPump):
      "A pumping session overlaps another pump. Nothing was imported."
    case JournalError.invalidCorrection(.inFuture):
      "An entry is in the future. Check your iPhone’s time zone. Nothing was imported."
    case JournalError.restoreConflict:
      "An entry conflicts with your journal. Nothing was imported. "
        + "If you imported it before, check that your iPhone is using the same time zone."
    case JournalError.corrupted: "Couldn’t read your journal. Nothing was imported."
    default: "Couldn’t import. Your journal hasn’t changed."
    }
  }

  private func finish(_ message: String) {
    page = .result(message)
    announce(message)
  }

  private func announce(_ message: String) {
    guard scenePhase == .active else { return }
    AccessibilityNotification.Announcement(message).post()
  }
}

private struct HuckleberryDetails: View {
  let preview: HuckleberryPreview
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
      Text("\(HuckleberryImportSheet.entries(preview.count)) to import")
        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("huckleberryCount")
      Text(range).foregroundStyle(palette.textSecondary)
        .accessibilityIdentifier("huckleberryRange")
    }
    section("Entries", id: "huckleberryKinds") {
      ForEach(ImportKind.allCases, id: \.self) { kind in
        Text("\(kind.title): \(preview.counts[kind, default: 0])")
      }
    }
    section("Not imported", id: "huckleberrySkipped") {
      Text("Already in journal: \(preview.alreadyImported)")
      Text("Duplicate rows: \(preview.duplicateRows)")
      Text("Unfinished feeds: \(preview.runningFeeds)")
      Text("Diaper sizes: \(preview.diaperSizes)")
      Text("Diaper colors: \(preview.diaperColors)")
      Text("Diaper consistencies: \(preview.diaperConsistencies)")
    }
    VStack(alignment: .leading, spacing: 8) {
      Text("Diaper detail counts are per row.")
      Text(
        "Times use your iPhone’s time zone. If a time repeats when clocks turn back, Changelog uses the earlier one."
      )
    }
    .font(.subheadline)
    .foregroundStyle(palette.textSecondary)
  }

  private func section<Content: View>(
    _ title: String, id: String, @ViewBuilder rows: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.headline).accessibilityAddTraits(.isHeader).accessibilityIdentifier(id)
      let columns = Array(
        repeating: GridItem(.flexible(), alignment: .leading),
        count: typeSize.isAccessibilitySize ? 1 : 2)
      LazyVGrid(columns: columns, alignment: .leading, spacing: 8, content: rows)
    }
    .padding(Pebble.Spacing.cardPaddingHorizontal)
    .frame(maxWidth: .infinity, alignment: .leading)
    .pebbleRecessed(radius: Pebble.Radius.estimateBox)
  }

  private var range: String {
    guard let range = preview.dateRange else { return "No new entry dates" }
    let first = range.lowerBound.formatted(date: .abbreviated, time: .omitted)
    if Calendar.current.isDate(range.lowerBound, inSameDayAs: range.upperBound) { return first }
    return "\(first) to \(range.upperBound.formatted(date: .abbreviated, time: .omitted))"
  }
}

extension ImportKind {
  fileprivate var title: String {
    switch self {
    case .bottle: "Bottles"
    case .nursing: "Nursing sessions"
    case .pump: "Pumps"
    case .diaper: "Diapers"
    case .weight: "Weights"
    case .note: "Notes"
    }
  }
}
