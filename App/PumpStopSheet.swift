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
