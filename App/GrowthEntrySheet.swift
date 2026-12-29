import Core
import SwiftUI

/// Logs a measurement, or edits one.
struct GrowthEntrySheet: View {
  private struct Original {
    let entry: TimelineEntry
    let measurement: GrowthMeasurement
  }

  let store: QuickLogStore
  private let original: Original?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @State private var draft: GrowthDraft
  @State private var loaded = false
  @State private var time: GrowthTime
  @State private var confirmingRemoval = false
  @FocusState private var focus: GrowthFocus?

  init(store: QuickLogStore) {
    self.store = store
    original = nil
    _draft = State(initialValue: Self.newDraft(in: store))
    _time = State(initialValue: .now)
  }

  init(
    store: QuickLogStore, editing entry: TimelineEntry, date: Date, measurement: GrowthMeasurement
  ) {
    self.store = store
    original = Original(entry: entry, measurement: measurement)
    _draft = State(
      initialValue: GrowthDraft(measurement, units: SettingsPreferences().growthUnits))
    _time = State(initialValue: .fixed(date))
  }

  var body: some View {
    LogSheet(
      title: original == nil ? "Growth" : "Edit measurement", store: store, canCancel: true
    ) {
      VStack(alignment: .leading, spacing: 0) {
        GrowthEntryFields(draft: $draft, focus: $focus)
        GrowthTimeControl(store: store, time: $time)
        if let message { warning(message) }
        if original != nil { deletion }
      }
    } actions: {
      SheetPrimaryButton(
        title: original == nil ? "Log growth" : "Save changes", id: "entrySave", enabled: canSave
      ) {
        submit(replacement)
      }
      GrowthTypingBar(draft: draft, focus: $focus)
    }
    .task {
      if original == nil { await store.refresh() }
    }
    .onChange(of: store.phase) {
      // Once, as soon as the entries are there. The fields are disabled until then.
      guard original == nil, !loaded, store.phase == .ready else { return }
      loaded = true
      if draft.measurement == GrowthMeasurement(), !draft.hasInvalidField {
        draft = Self.newDraft(in: store)
      }
    }
  }

  private static func newDraft(in store: QuickLogStore) -> GrowthDraft {
    GrowthDraft(
      lastReadings: GrowthDraft.lastReadings(in: store.entries),
      units: SettingsPreferences().growthUnits)
  }

  private var replacement: Entry {
    .growth(date: time.date(at: LogSheetClock.now), measurement: draft.measurement)
  }

  private var canSave: Bool {
    guard store.phase == .ready else { return false }
    return draft.canSave(replacing: original?.measurement) && message == nil
      && replacement != original?.entry.value
  }

  private var message: String? {
    guard !draft.hasInvalidField else { return nil }
    if draft.measurement == GrowthMeasurement() {
      return original == nil ? nil : "Enter at least one measurement."
    }
    if !draft.canSave(replacing: original?.measurement) { return "Measurement is out of range." }
    return original.flatMap { store.validation(for: $0.entry.id, replacement: replacement) }
  }

  private func warning(_ message: String) -> some View {
    Label(message, systemImage: "exclamationmark.circle")
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, 8)
  }

  private var deletion: some View {
    Button("Delete entry", role: .destructive) { confirmingRemoval = true }
      .font(Pebble.TypeStyle.pillLabel)
      .foregroundStyle(palette.destructiveText)
      .buttonStyle(.plain)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
      .padding(.top, 8)
      .accessibilityIdentifier("entryDelete")
      .confirmationDialog(
        "Remove this entry?", isPresented: $confirmingRemoval, titleVisibility: .visible
      ) {
        Button("Remove from timeline", role: .destructive) { submit(nil) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          "This hides the entry from your lists. The original stays in your journal and in any backups."
        )
      }
  }

  private func submit(_ value: Entry?) {
    let id = UUID()
    focus = nil
    Task {
      var saved = false
      if let entry = original?.entry {
        saved = await store.correct(
          entry.id, replacement: value, expecting: entry.value, eventID: id)
        if case .rejected = store.banner, store.resultID == id { saved = true }
      } else if case .growth(let date, let measurement) = value {
        saved = await store.save(CareEvent(id: id, date: date, kind: .growth(measurement)))
      }
      if saved || store.failures.contains(where: { $0.id == id }) { dismiss() }
    }
  }
}
