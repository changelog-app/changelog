import Core
import SwiftUI

struct EntryEditor: View {
  enum Creation { case measurement, note }
  private enum NursingSideChoice: Hashable {
    case recorded
    case side(Side?)
  }

  let store: QuickLogStore
  let entry: TimelineEntry?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.calendar) private var calendar
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette
  @State private var draft: EntryDraft
  @State private var amountTarget: UUID?
  @State private var confirmingRemoval = false
  @State private var choosingDiaperKind = false
  @State private var nursingSideChoice: NursingSideChoice = .recorded

  init(store: QuickLogStore, entry: TimelineEntry) {
    self.store = store
    self.entry = entry
    _draft = State(initialValue: EntryDraft(entry.value))
    _amountTarget = State(initialValue: store.pumpAmountTarget(for: entry.id))
  }

  init(store: QuickLogStore, creating kind: Creation) {
    self.store = store
    self.entry = nil
    let value: Entry =
      switch kind {
      case .measurement: .growth(date: Date(), measurement: GrowthMeasurement())
      case .note: .note(date: Date(), text: "")
      }
    _draft = State(initialValue: EntryDraft(value))
  }

  var body: some View {
    Group {
      if scenePhase == .active {
        NavigationStack {
          form
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { close() }
                  .disabled(store.phase == .working)
              }
              ToolbarItem(placement: .confirmationAction) {
                Button(pumpAmountChange == nil ? "Save" : "Add amount") {
                  submit(draft.replacement)
                }
                .disabled(
                  validation != nil || store.phase != .ready
                    || (!replacesNursingSplit && draft.replacement == entry?.value)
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

  private var title: String {
    switch draft.kind {
    case .measurement: entry == nil ? "Add measurement" : "Edit measurement"
    case .note: entry == nil ? "Add note" : "Edit note"
    default: "Edit entry"
    }
  }

  private var validation: String? {
    if draft.kind == .measurement {
      if draft.growth.hasInvalidField {
        return "Enter a number greater than zero, or leave the field blank."
      }
      let measurement = draft.growth.measurement
      if measurement == GrowthMeasurement() { return "Enter at least one measurement." }
      let original: GrowthMeasurement? =
        if case .growth(_, let value) = entry?.value { value } else { nil }
      if !measurement.isValid(preserving: original) {
        return "Measurement is out of range."
      }
    }
    if draft.kind == .note && NoteText.normalized(draft.note) == nil {
      return draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? "Write a note before saving." : "Keep your note to \(NoteText.maxLength) characters."
    }
    if draft.showsAmount, let hint = draft.amountValidation.hint { return hint }
    if let entry {
      return store.validation(
        for: entry.id, replacement: draft.replacement,
        replacingNursingSplit: replacesNursingSplit)
    }
    return draft.date > Date() ? "Choose a time that isn't in the future." : nil
  }

  private var form: some View {
    List {
      Section {
        if EntryDraft.Kind.careKinds.contains(draft.kind) {
          Picker("Entry kind", selection: $draft.kind) {
            ForEach(EntryDraft.Kind.careKinds, id: \.self) { kind in
              Text(kind.rawValue).tag(kind)
            }
          }
          .accessibilityIdentifier("entryKind")
        }
        if draft.kind != .pump {
          DatePicker(
            draft.kind == .nursing ? "Start" : "Time", selection: minuteSelection($draft.date)
          )
          .accessibilityIdentifier("entryDate")
        }
        switch draft.kind {
        case .bottle:
          MilkTypeControl(milk: $draft.milk, showsClearButton: true)
          amountFields
        case .diaper:
          diaperFields
        case .nursing: nursingFields
        case .measurement: GrowthEntryFields(draft: $draft.growth)
        case .note: noteFields
        case .pump: pumpFields
        }
      }
      .listRowBackground(Color.clear)
      .listRowSeparator(.hidden)
      .listSectionSeparator(.hidden)
      .disabled(store.phase != .ready)
      if draft.kind == .nursing, draft.hasEnd, let split = entry?.nursingSplit {
        if replacesNursingSplit {
          Text("Saving will replace the split with one side.")
            .font(.subheadline)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
          NursingStretchSection(split: split.adjusting(start: draft.date, end: draft.end) ?? split)
        }
      }
      if let validation, !draft.showsAmount || draft.amountValidation.hint == nil {
        Label(validation, systemImage: "exclamationmark.circle")
          .font(.subheadline)
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
      }
      if entry != nil {
        deletion
      }
      if store.banner == .unreadable {
        QuickLogBanner(banner: .unreadable, phase: store.phase) {
          Task { await store.refresh() }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      }
    }
    .listStyle(.plain)
    .pickerStyle(.menu)
    .scrollDismissesKeyboard(.interactively)
    .scrollContentBackground(.hidden)
    .background(palette.background)
    .foregroundStyle(palette.textPrimary)
  }

  @ViewBuilder private var noteFields: some View {
    TextField("Note", text: $draft.note, axis: .vertical)
      .lineLimit(3...10)
      .accessibilityIdentifier("noteText")
    let count = draft.note.trimmingCharacters(in: .whitespacesAndNewlines).count
    Text("\(count) of \(NoteText.maxLength) characters")
      .font(.footnote)
      .foregroundStyle(palette.textSecondary)
  }

  private var deletion: some View {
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
            "This hides the entry from your lists. The original stays in your journal and in any backups."
          )
        }
    }
    .listRowBackground(Color.clear)
    .listRowSeparator(.hidden)
    .listSectionSeparator(.hidden)
    .disabled(store.phase != .ready)
  }
}

extension EntryEditor {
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
      validation: draft.amountValidation,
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
    Picker("Side", selection: nursingSelection) {
      if keepsRecordedSide, let shown = entry?.shownNursingSide {
        Text(shown == .both ? "Both sides" : shown.rawValue.capitalized)
          .tag(NursingSideChoice.recorded)
      }
      Text("No side").tag(NursingSideChoice.side(nil))
      ForEach(Side.allCases, id: \.self) { side in
        Text(
          side == .both && entry?.nursingSplit != nil
            ? "Both (no split)" : side.rawValue.capitalized
        )
        .tag(NursingSideChoice.side(side))
      }
    }
    Toggle("Feed has ended", isOn: $draft.hasEnd)
    if draft.hasEnd { DatePicker("End", selection: minuteSelection($draft.end)) }
  }

  private var keepsRecordedSide: Bool {
    guard case .nursing(_, _, let stored) = entry?.value else { return false }
    return entry?.nursingSplit != nil || entry?.shownNursingSide != stored
  }

  private var replacesNursingSplit: Bool {
    guard draft.kind == .nursing, keepsRecordedSide else { return false }
    if case .side = nursingSideChoice { return true }
    return false
  }

  private var nursingSelection: Binding<NursingSideChoice> {
    Binding {
      keepsRecordedSide ? nursingSideChoice : .side(draft.side)
    } set: { choice in
      nursingSideChoice = choice
      switch choice {
      case .recorded:
        if case .nursing(_, _, let side) = entry?.value { draft.side = side }
      case .side(let side):
        draft.side = side
      }
    }
  }
}

extension EntryEditor {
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
    guard let entry, case .pump(let end, nil, let duration) = entry.value,
      case .pump(end, let amount?, duration) = draft.replacement,
      let target = amountTarget
    else { return nil }
    return .pumpAmount(stopID: target, amount: amount)
  }

  private func submit(_ replacement: Entry?) {
    let eventID = UUID()
    endEditing()
    Task {
      let saved: Bool
      if replacement != nil, let pumpAmountChange {
        saved = await store.save(CareEvent(id: eventID, kind: pumpAmountChange))
      } else if let entry {
        saved = await store.correct(
          entry.id, replacement: replacement, expecting: entry.value, eventID: eventID,
          replacingNursingSplit: replacesNursingSplit)
      } else {
        switch replacement {
        case .growth(let date, let measurement):
          saved = await store.save(CareEvent(id: eventID, date: date, kind: .growth(measurement)))
        case .note(let date, let text):
          saved = await store.save(CareEvent(id: eventID, date: date, kind: .note(text)))
        default: return
        }
      }
      if saved || store.failures.contains(where: { $0.id == eventID }) {
        close()
      } else if case .rejected = store.banner, store.resultID == eventID {
        close()
      }
    }
  }

  /// The keyboard goes before the sheet: the Timeline tab stayed unhittable after a note save closed
  /// the sheet with the note field still editing (#496 run 50653324884, #499 run 50665782862).
  private func close() {
    endEditing()
    dismiss()
  }

  private func endEditing() {
    _ = UIApplication.shared.sendAction(
      #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }
}
