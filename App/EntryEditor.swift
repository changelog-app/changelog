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
  @State private var amountTarget: UUID?
  @State private var confirmingRemoval = false
  @State private var choosingDiaperKind = false

  init(store: QuickLogStore, entry: TimelineEntry) {
    self.store = store
    self.entry = entry
    _draft = State(initialValue: EntryDraft(entry.value))
    _amountTarget = State(initialValue: store.pumpAmountTarget(for: entry.id))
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
                Button(pumpAmountChange == nil ? "Save" : "Add amount") {
                  submit(draft.replacement)
                }
                .disabled(
                  invalidAmount || validation != nil || store.phase != .ready
                    || draft.replacement == entry.value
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

  private var invalidAmount: Bool {
    draft.showsAmount && !draft.amount.isEmpty && draft.parsedAmount == nil
  }

  private var validation: String? {
    store.validation(for: entry.id, replacement: draft.replacement)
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
        if draft.kind != .pump {
          DatePicker(
            draft.kind == .nursing ? "Start" : "Time", selection: minuteSelection($draft.date))
        }
        switch draft.kind {
        case .bottle:
          MilkTypeControl(milk: $draft.milk, showsClearButton: true)
          amountFields
        case .diaper:
          diaperFields
        case .nursing: nursingFields
        case .pump: pumpFields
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

  @ViewBuilder private var diaperFields: some View {
    Button {
      choosingDiaperKind.toggle()
    } label: {
      LabeledContent("Diaper kind", value: draft.diaper.rawValue.capitalized)
        .frame(minHeight: Pebble.Size.minTapTarget)
        .contentShape(Rectangle())
    }
    .accessibilityIdentifier("entryDiaperKind")
    if choosingDiaperKind {
      ForEach(DiaperKind.allCases, id: \.self) { kind in
        Button {
          draft.diaper = kind
          choosingDiaperKind = false
        } label: {
          HStack {
            Text(kind.rawValue.capitalized)
            Spacer()
            if draft.diaper == kind { Image(systemName: "checkmark").accessibilityHidden(true) }
          }
          .frame(minHeight: Pebble.Size.minTapTarget)
          .contentShape(Rectangle())
        }
        .accessibilityAddTraits(draft.diaper == kind ? .isSelected : [])
      }
    }
  }

  private var amountFields: some View {
    AmountControl(
      amount: $draft.amount, unit: $draft.unit, kind: draft.kind == .bottle ? .bottle : .pump,
      caption: draft.kind == .pump ? "Total from both sides." : nil, fieldID: "entryAmount"
    )
    .buttonStyle(.borderless)
  }

  @ViewBuilder private var pumpFields: some View {
    Toggle("Pump has ended", isOn: $draft.hasEnd)
    if draft.hasEnd {
      DatePicker("Ended", selection: minuteSelection($draft.end))
      Toggle("Include duration", isOn: $draft.hasDuration)
      if draft.hasDuration {
        DatePicker("Start", selection: minuteSelection($draft.date))
      }
      amountFields
    } else {
      DatePicker("Start", selection: minuteSelection($draft.date))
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

  private var pumpAmountChange: CareEvent.Kind? {
    guard case .pump(let end, nil, let duration) = entry.value,
      case .pump(end, let amount?, duration) = draft.replacement,
      let target = amountTarget
    else { return nil }
    return .pumpAmount(stopID: target, amount: amount)
  }

  private func submit(_ replacement: Entry?) {
    let eventID = UUID()
    Task {
      let saved: Bool
      if replacement != nil, let pumpAmountChange {
        saved = await store.save(CareEvent(id: eventID, kind: pumpAmountChange))
      } else {
        saved = await store.correct(
          entry.id, replacement: replacement, expecting: entry.value, eventID: eventID)
      }
      if saved || store.failures.contains(where: { $0.id == eventID }) {
        dismiss()
      } else if case .rejected = store.banner, store.resultID == eventID {
        dismiss()
      }
    }
  }
}

private struct EntryDraft {
  enum Kind: String, CaseIterable {
    case bottle = "Bottle"
    case nursing = "Nursing"
    case pump = "Pump"
    case diaper = "Diaper"
  }

  var kind: Kind
  var date: Date
  var amount = ""
  var unit =
    UserDefaults.standard.string(forKey: "bottleVolumeUnit")
    .flatMap(VolumeUnit.init(rawValue:)) ?? .milliliters
  var milk: MilkType?
  var diaper: DiaperKind = .wet
  var side: Side?
  var hasEnd = true
  var hasDuration = false
  private var originalDuration: TimeInterval?
  var end: Date

  init(_ value: Entry) {
    date = value.date
    end = date
    switch value {
    case .bottle(_, let volume, let milk):
      kind = .bottle
      self.milk = milk
      setAmount(volume)
    case .diaper(_, let kind):
      self.kind = .diaper
      diaper = kind
    case .nursing(_, let end, let side):
      kind = .nursing
      self.side = side
      hasEnd = end != nil
      self.end = end ?? Date()
    case .pumping(let start):
      kind = .pump
      date = start
      end = Date()
      hasEnd = false
      hasDuration = true
    case .pump(let end, let amount, let duration):
      kind = .pump
      self.end = end
      date = end.addingTimeInterval(-(duration ?? 0))
      hasDuration = duration != nil
      originalDuration = duration
      setAmount(amount)
    }
  }

  private mutating func setAmount(_ volume: Volume?) {
    if let volume {
      amount = volume.value.formatted(
        .number.grouping(.never).precision(.significantDigits(1...17)))
      unit = volume.unit
    }
  }

  var showsAmount: Bool { kind == .bottle || (kind == .pump && hasEnd) }

  private var duration: TimeInterval? {
    guard hasDuration else { return nil }
    if let originalDuration, end.addingTimeInterval(-originalDuration) == date {
      return originalDuration
    }
    return end.timeIntervalSince(date)
  }

  var parsedAmount: Volume? { SheetVolume.parse(amount, unit: unit, locale: .current) }

  var replacement: Entry {
    switch kind {
    case .bottle:
      .bottle(date: date, amount: parsedAmount, milk: milk)
    case .diaper: .diaper(date: date, kind: diaper)
    case .nursing: .nursing(start: date, end: hasEnd ? end : nil, side: side)
    case .pump:
      if hasEnd {
        .pump(end: end, amount: parsedAmount, duration: duration)
      } else {
        .pumping(start: date)
      }
    }
  }
}
