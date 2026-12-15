import Core
import SwiftUI

struct EntryEditor: View {
  let store: QuickLogStore
  let entry: TimelineEntry
  @Environment(\.dismiss) private var dismiss
  @Environment(\.calendar) private var calendar
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette
  @State private var draft: EntryDraft
  @State private var confirmingRemoval = false

  init(store: QuickLogStore, entry: TimelineEntry) {
    self.store = store
    self.entry = entry
    _draft = State(initialValue: EntryDraft(entry.value))
  }

  var body: some View {
    Group {
      if scenePhase == .active {
        NavigationStack {
          form
            .navigationTitle("Edit entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
              }
              ToolbarItem(placement: .confirmationAction) {
                Button("Save") { submit(draft.replacement) }
                  .disabled(
                    validation != nil || store.phase != .ready || draft.replacement == entry.value
                  )
                  .accessibilityIdentifier("entrySave")
              }
            }
        }
      } else {
        palette.background.ignoresSafeArea().accessibilityHidden(true)
      }
    }
    .interactiveDismissDisabled(store.phase == .working)
    .onChange(of: scenePhase) {
      if scenePhase != .active { confirmingRemoval = false }
    }
  }

  private var validation: String? {
    if draft.kind == .bottle && !draft.amount.isEmpty && draft.parsedAmount == nil {
      return "Enter an amount greater than zero, or leave it blank."
    }
    return store.validation(for: entry.id, replacement: draft.replacement)
  }

  private var form: some View {
    Form {
      Section {
        Picker("Entry kind", selection: $draft.kind) {
          ForEach(EntryDraft.Kind.allCases, id: \.self) { kind in
            Text(kind.rawValue).tag(kind)
          }
        }
        .accessibilityIdentifier("entryKind")
        DatePicker(
          draft.kind == .nursing ? "Start" : "Time", selection: minuteSelection($draft.date))
        switch draft.kind {
        case .bottle: bottleFields
        case .diaper:
          Picker("Diaper kind", selection: $draft.diaper) {
            ForEach(DiaperKind.allCases, id: \.self) { kind in
              Text(kind.rawValue.capitalized).tag(kind)
            }
          }
          .accessibilityIdentifier("entryDiaperKind")
        case .nursing: nursingFields
        }
      }
      .listRowBackground(palette.surfaceRecessed)
      if let validation {
        Label(validation, systemImage: "exclamationmark.circle")
          .font(.subheadline)
          .listRowBackground(palette.surfaceRecessed)
      }
      Section {
        Button("Delete entry", role: .destructive) { confirmingRemoval = true }
          .frame(minHeight: Pebble.Size.minTapTarget)
          .accessibilityIdentifier("entryDelete")
          .confirmationDialog(
            "Remove this entry?", isPresented: $confirmingRemoval, titleVisibility: .visible
          ) {
            Button("Remove from timeline", role: .destructive) { submit(nil) }
            Button("Cancel", role: .cancel) {}
          } message: {
            Text(
              "This hides the entry from Today and Timeline. The original stays in your journal and in any backups."
            )
          }
      }
      .listRowBackground(palette.surfaceRecessed)
    }
    .pickerStyle(.menu)
    .disabled(store.phase != .ready)
    .scrollDismissesKeyboard(.interactively)
    .scrollContentBackground(.hidden)
    .background(palette.background)
    .foregroundStyle(palette.textPrimary)
  }

  @ViewBuilder private var bottleFields: some View {
    TextField("Amount (optional)", text: $draft.amount)
      .keyboardType(.decimalPad)
      .accessibilityIdentifier("entryAmount")
    Picker("Unit", selection: $draft.unit) {
      ForEach(VolumeUnit.allCases, id: \.self) { unit in
        Text(unit.displayName)
          .accessibilityLabel(unit == .milliliters ? "Milliliters" : "Fluid ounces")
          .tag(unit)
      }
    }
  }

  @ViewBuilder private var nursingFields: some View {
    Picker("Side", selection: $draft.side) {
      Text("No side").tag(nil as Side?)
      ForEach(Side.allCases, id: \.self) { side in
        Text(side.rawValue.capitalized).tag(Optional(side))
      }
    }
    Toggle("Feed has ended", isOn: $draft.hasEnd)
    if draft.hasEnd { DatePicker("End", selection: minuteSelection($draft.end)) }
  }

  private func minuteSelection(_ date: Binding<Date>) -> Binding<Date> {
    Binding {
      date.wrappedValue
    } set: { selected in
      guard !calendar.isDate(selected, equalTo: date.wrappedValue, toGranularity: .minute),
        let minute = calendar.dateInterval(of: .minute, for: selected)
      else { return }
      date.wrappedValue = minute.start
    }
  }

  private func submit(_ replacement: Entry?) {
    Task {
      if await store.correct(entry.id, replacement: replacement) {
        dismiss()
      } else {
        switch store.banner {
        case .failed, .rejected: dismiss()
        default: break
        }
      }
    }
  }
}

private struct EntryDraft {
  enum Kind: String, CaseIterable {
    case bottle = "Bottle"
    case nursing = "Nursing"
    case diaper = "Diaper"
  }

  var kind: Kind
  var date: Date
  var amount = ""
  var unit: VolumeUnit = .milliliters
  var diaper: DiaperKind = .wet
  var side: Side?
  var hasEnd = true
  var end: Date

  init(_ value: Entry) {
    date = value.date
    end = date
    switch value {
    case .bottle(_, let volume):
      kind = .bottle
      if let volume {
        amount = volume.value.formatted(
          .number.grouping(.never).precision(.significantDigits(1...17)))
        unit = volume.unit
      }
    case .diaper(_, let kind):
      self.kind = .diaper
      diaper = kind
    case .nursing(_, let end, let side):
      kind = .nursing
      self.side = side
      hasEnd = end != nil
      self.end = end ?? Date()
    }
  }

  var parsedAmount: Double? {
    let parts = amount.components(separatedBy: Locale.current.decimalSeparator ?? ".")
    guard parts.count <= 2,
      parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
      let value = try? Double(amount, format: .number, lenient: false), value.isFinite, value > 0
    else { return nil }
    return value
  }

  var replacement: Entry {
    switch kind {
    case .bottle: .bottle(date: date, amount: parsedAmount.map { Volume(value: $0, unit: unit) })
    case .diaper: .diaper(date: date, kind: diaper)
    case .nursing: .nursing(start: date, end: hasEnd ? end : nil, side: side)
    }
  }
}
