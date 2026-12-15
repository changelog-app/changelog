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
  @State private var confirmingRemoval = false
  @State private var pendingID: UUID?
  @State private var rejected = false

  init(store: QuickLogStore, entry: TimelineEntry) {
    self.store = store
    self.entry = entry
    _draft = State(initialValue: EntryDraft(entry.value))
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
                Button("Save") { submit(draft.replacement) }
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
    if draft.kind == .bottle && !draft.amount.isEmpty && draft.parsedAmount == nil {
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
        DatePicker(
          draft.kind == .nursing ? "Start" : "Time", selection: minuteSelection($draft.date)
        )
        .accessibilityIdentifier("entryDate")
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
        case .measurement: GrowthEntryFields(draft: $draft.growth)
        case .note: noteFields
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
      let success: Bool
      if let entry {
        success = await store.correct(entry.id, replacement: replacement)
      } else {
        switch replacement {
        case .growth(let date, let measurement):
          success = await store.save(.growth(measurement), date: date)
        case .note(let date, let text):
          success = await store.save(.note(text), date: date)
        default: return
        }
      }
      if success {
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

private struct EntryDraft {
  enum Kind: String {
    case bottle = "Bottle"
    case nursing = "Nursing"
    case diaper = "Diaper"
    case measurement = "Measurement"
    case note = "Note"

    static let careKinds: [Kind] = [.bottle, .nursing, .diaper]
  }

  var kind: Kind
  var date: Date
  var amount = ""
  var unit: VolumeUnit = .milliliters
  var diaper: DiaperKind = .wet
  var side: Side?
  var hasEnd = true
  var end: Date
  var growth = GrowthDraft()
  var note = ""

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
    case .growth(_, let measurement):
      kind = .measurement
      growth = GrowthDraft(measurement)
    case .note(_, let text):
      kind = .note
      note = text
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
    case .measurement: .growth(date: date, measurement: growth.measurement)
    case .note: .note(date: date, text: NoteText.normalized(note) ?? "")
    }
  }
}
