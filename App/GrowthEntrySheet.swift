import Core
import SwiftUI

/// Logs a measurement.
struct GrowthEntrySheet: View {
  let store: QuickLogStore
  @Environment(\.dismiss) private var dismiss
  @State private var draft: GrowthDraft
  @State private var loaded = false
  @State private var time = GrowthTime.now
  @FocusState private var focus: GrowthFocus?

  init(store: QuickLogStore) {
    self.store = store
    _draft = State(initialValue: Self.newDraft(in: store))
  }

  var body: some View {
    LogSheet(title: "Growth", store: store, canCancel: true) {
      VStack(alignment: .leading, spacing: 0) {
        GrowthEntryFields(draft: $draft, focus: $focus)
        GrowthTimeControl(store: store, time: $time)
        if isOutOfRange { SheetReason("Measurement is out of range.").padding(.top, 8) }
      }
    } actions: {
      SheetPrimaryButton(
        title: "Log growth", id: "entrySave", enabled: store.phase == .ready && draft.canSave(),
        action: submit)
      GrowthTypingBar(draft: draft, focus: $focus)
    }
    .task { await store.refresh() }
    .onChange(of: store.phase) {
      // Once, as soon as the entries are there. The fields are disabled until then.
      guard !loaded, store.phase == .ready else { return }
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

  private var isOutOfRange: Bool {
    !draft.hasInvalidField && draft.measurement != GrowthMeasurement() && !draft.canSave()
  }

  private func submit() {
    let event = CareEvent(
      date: time.date(at: LogSheetClock.now), kind: .growth(draft.measurement))
    focus = nil
    Task {
      let saved = await store.save(event)
      if saved || store.failures.contains(where: { $0.id == event.id }) { dismiss() }
    }
  }
}
