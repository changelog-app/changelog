import Core
import SwiftUI

struct EntryEditor: View {
  enum Creation { case measurement, note }

  let store: QuickLogStore
  let entry: TimelineEntry?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.calendar) private var calendar
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette
  @State private var draft: EntryDraft
  @State private var amountTarget: UUID?
  @State private var confirmingRemoval = false
  @State private var pendingID: UUID?
  @State private var rejected = false
  @State private var choosingDiaperKind = false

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
                Button("Cancel") { dismiss() }
                  .disabled(store.phase == .working)
              }
              ToolbarItem(placement: .confirmationAction) {
                Button(pumpAmountChange == nil ? "Save" : "Add amount") {
                  submit(draft.replacement)
                }
                .disabled(
                  validation != nil || store.phase != .ready || draft.replacement == entry?.value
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
    .onChange(of: store.banner) {
      if case .saved(let event) = store.banner, event.id == pendingID {
        pendingID = nil
        dismiss()
      }
    }
  }

  private var title: String {
    switch draft.kind {
    case .measurement: entry == nil ? "Add measurement" : "Edit measurement"
    case .note: entry == nil ? "Add note" : "Edit note"
    default: "Edit entry"
    }
  }

  private var invalidAmount: Bool {
    draft.showsAmount && !draft.amount.isEmpty && draft.parsedAmount == nil
  }

  private var validation: String? {
    if draft.kind == .measurement {
      if draft.growth.hasInvalidField {
        return "Enter a number greater than zero, or leave the field blank."
      }
      if !draft.growth.measurement.isValid { return "Enter at least one measurement." }
    }
    if draft.kind == .note && NoteText.normalized(draft.note) == nil {
      return draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? "Write a note before saving." : "Keep your note to \(NoteText.maxLength) characters."
    }
    if invalidAmount {
      return "Enter an amount greater than zero, or leave it blank."
    }
    if let entry { return store.validation(for: entry.id, replacement: draft.replacement) }
    return draft.date > Date() ? "Choose a time that isn't in the future." : nil
  }

  private var form: some View {
    Form {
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
      .listRowBackground(palette.surfaceRecessed)
      .disabled(store.phase != .ready)
      if let validation {
        Label(validation, systemImage: "exclamationmark.circle")
          .font(.subheadline)
          .listRowBackground(palette.surfaceRecessed)
      }
      if entry != nil {
        deletion
      }
      if let banner = editorBanner {
        QuickLogBanner(banner: banner, phase: store.phase) {
          Task {
            if store.phase == .unavailable {
              await store.refresh()
            } else if await store.retry(), pendingID != nil {
              pendingID = nil
              dismiss()
            }
          }
        }
        .listRowBackground(palette.background)
      }
    }
    .pickerStyle(.menu)
    .scrollDismissesKeyboard(.interactively)
    .scrollContentBackground(.hidden)
    .background(palette.background)
    .foregroundStyle(palette.textPrimary)
  }

  private var editorBanner: QuickLogStore.Banner? {
    switch store.banner {
    case .failed(let event) where event.id == pendingID: store.banner
    case .rejected where rejected || pendingID != nil: store.banner
    case .unreadable: store.banner
    default: nil
    }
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
    .listRowBackground(palette.surfaceRecessed)
    .disabled(store.phase != .ready)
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
    Task {
      let saved: Bool
      if replacement != nil, let pumpAmountChange {
        saved = await store.save(pumpAmountChange)
      } else if let entry {
        saved = await store.correct(entry.id, replacement: replacement, expecting: entry.value)
      } else {
        switch replacement {
        case .growth(let date, let measurement):
          saved = await store.save(.growth(measurement), at: date)
        case .note(let date, let text):
          saved = await store.save(.note(text), at: date)
        default: return
        }
      }
      if saved {
        dismiss()
      } else {
        switch store.banner {
        case .failed(let event): pendingID = event.id
        case .rejected: rejected = true
        default: break
        }
      }
    }
  }
}
