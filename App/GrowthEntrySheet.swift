import Core
import SwiftUI

/// Logs a measurement.
struct GrowthEntrySheet: View {
  let store: QuickLogStore
  @Bindable var draft: LogDrawerDraft
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focus: GrowthFocus?

  var body: some View {
    LogSheet(title: "Growth", store: store, canCancel: true, kind: .growth) {
      VStack(alignment: .leading, spacing: 0) {
        GrowthEntryFields(draft: $draft.growth, focus: $focus)
        GrowthTimeControl(store: store, time: $draft.day)
        if isOutOfRange { SheetReason("Measurement is out of range.").padding(.top, 8) }
      }
    } actions: {
      SheetPrimaryButton(
        title: "Log growth", id: "entrySave",
        enabled: store.phase == .ready && draft.growth.canSave(),
        action: submit)
      GrowthTypingBar(draft: draft.growth, focus: $focus)
    }
    .task { await store.refresh() }
    .onChange(of: store.phase) { draft.fill(from: store, unit: draft.amount.unit) }
  }

  private var isOutOfRange: Bool {
    !draft.growth.hasInvalidField && draft.growth.measurement != GrowthMeasurement()
      && !draft.growth.canSave()
  }

  private func submit() {
    let event = CareEvent(
      date: draft.day.date(at: LogSheetClock.now), kind: .growth(draft.growth.measurement))
    focus = nil
    Task {
      let saved = await store.save(event)
      if saved || store.failures.contains(where: { $0.id == event.id }) { dismiss() }
    }
  }
}
