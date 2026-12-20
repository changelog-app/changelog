import Core
import SwiftUI

struct JournalFeedback: View {
  let store: QuickLogStore
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    if store.banner != nil || store.undoEntry != nil {
      VStack(spacing: 4) {
        if let banner = store.banner {
          QuickLogBanner(
            banner: banner, phase: store.phase,
            savedStatus: store.resultID.flatMap { store.syncStatus(for: $0) },
            undoStop: undoNursingStop
          ) {
            Task { await store.refresh() }
          }
        }
        if let entry = store.undoEntry {
          let reason = store.validation(for: entry.id, replacement: entry.value)
          Button("Undo removal") { Task { _ = await store.undo() } }
            .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
            .frame(minHeight: Pebble.Size.minTapTarget)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("entryUndo")
            .disabled(store.phase != .ready || reason != nil)
          if let reason { Text(reason).font(.footnote) }
        }
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, 4)
      .foregroundStyle(palette.textPrimary)
      .background(palette.background)
    }
  }

  private var undoNursingStop: (() -> Void)? {
    guard case .saved(let event) = store.banner, case .nursingStop = event.kind else { return nil }
    return { Task { _ = await store.save(.stopUndone(stopID: event.id)) } }
  }
}

extension CareEvent {
  var failedTitle: String {
    if case .stopUndone = kind { return "Couldn't resume the session" }
    return "Couldn't save \(failureSubject)"
  }

  var failureSubject: String {
    switch kind {
    case .bottle: "the bottle"
    case .diaper: "the diaper"
    case .growth: "the measurement"
    case .note: "the note"
    case .nursingStart, .nursingSwitch, .nursingStop: "the feed"
    case .pumpStart, .pumpStop, .pumpAmount, .pump: "the pump"
    case .stopUndone, .correction: "your change"
    }
  }

  func failureDetail(in unit: VolumeUnit) -> String {
    let operation =
      switch kind {
      case .bottle(let amount, let milk):
        Entry.bottle(date: date, amount: amount, milk: milk).logTitle(in: unit, spoken: true)
      case .diaper(let kind): "\(kind.rawValue.capitalized) diaper"
      case .growth: "Measurement"
      case .note: "Note"
      case .nursingStart(let side): side.map { "Start nursing, \($0.rawValue)" } ?? "Start nursing"
      case .nursingSwitch(_, let side): "Switch to \(side.rawValue)"
      case .nursingStop, .pumpStop: "Stop \(failureSubject)"
      case .pumpStart: "Start pumping"
      case .pumpAmount(_, let amount): "Add \(amount.formattedValue(in: unit)) \(unit.displayName)"
      case .pump(let amount, let duration):
        Entry.pump(end: date, amount: amount, duration: duration).logTitle(in: unit, spoken: true)
      case .stopUndone: "Resume session"
      case .correction(_, .note, _): "Edit note"
      case .correction(_, let replacement, _):
        replacement.map { "Edit: \($0.logTitle(in: unit, spoken: true))" } ?? "Remove entry"
      }
    return "\(operation), \(date.formatted(date: .abbreviated, time: .shortened))"
  }
}
