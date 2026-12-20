import Core
import SwiftUI

extension View {
  func pumpStopSheet(store: QuickLogStore) -> some View {
    modifier(ConfirmedPumpSheet(store: store))
  }
}

private struct ConfirmedPumpSheet: ViewModifier {
  let store: QuickLogStore

  private struct Receipt: Identifiable {
    let stop: CareEvent
    let start: Date
    var id: UUID { stop.id }
  }

  struct PumpStopNote: View {
    let start: Date
    let end: Date
    let undo: () -> Void
    @Environment(\.pebblePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
      let duration = Int(max(0, end.timeIntervalSince(start)) / 60)
      layout {
        Image(systemName: "checkmark")
          .foregroundStyle(palette.chipGlyph)
          .frame(width: 40, height: 40)
          .background(palette.chipFill, in: Circle())
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("Pump saved, \(duration) min").font(Pebble.TypeStyle.rowTitle)
          Text("\(interval). Add the amount now or later.")
            .font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        Button(action: undo) {
          Label("Undo", systemImage: "arrow.uturn.backward")
            .font(Pebble.TypeStyle.pillLabel)
            .padding(.horizontal, 12).frame(minHeight: 44)
        }
        .buttonStyle(PebbleButtonStyle())
        .accessibilityIdentifier("undoStop")
      }
      .padding(14)
      .pebbleRecessed(radius: Pebble.Size.SheetNote.radius)
    }

    private var interval: String {
      let formatter = DateIntervalFormatter()
      formatter.dateStyle = .none
      formatter.timeStyle = .short
      return formatter.string(from: start, to: end)
    }
  }

  func body(content: Content) -> some View {
    content.sheet(item: receipt) { receipt in
      PumpEntrySheet(mode: .afterStop(stop: receipt.stop, start: receipt.start), store: store)
    }
  }

  private var receipt: Binding<Receipt?> {
    Binding {
      guard let stop = store.confirmedPumpStop, case .pumpStop(let startID) = stop.kind,
        let entry = store.entries.first(where: { $0.id == startID }),
        case .pump = entry.value, store.pumpAmountTarget(for: startID) == stop.id
      else { return nil }
      return Receipt(stop: stop, start: entry.value.date)
    } set: { receipt in
      if receipt == nil { store.confirmedPumpStop = nil }
    }
  }
}
