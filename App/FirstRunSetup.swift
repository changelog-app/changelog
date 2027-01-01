import Core
import SwiftUI

struct FirstRunUnits: View {
  let progress: FirstRunProgress
  @AppStorage("bottleVolumeUnit") private var bottle = VolumeUnit.milliliters
  @AppStorage("growthUnits") private var growth: GrowthUnits = .metric

  var body: some View {
    FirstRunBody {
      FirstRunHeading(
        title: "How do you measure a bottle?", text: "Choose the units on your bottle."
      )
      .padding(.bottom, 14)
      FirstRunPair {
        volume("120 mL", "Milliliters", .milliliters)
        volume("4 fl oz", "Fluid ounces", .fluidOunces)
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      FirstRunHeading(title: "How do you measure weight and length?", leads: false)
        .padding(.top, 32)
        .padding(.bottom, 14)
      FirstRunPair {
        size("5 kg\n60 cm", "Kilograms and centimeters", .metric)
        size("11 lb\n24 in", "Pounds and inches", .imperial)
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      FirstRunNote(text: note).padding(.vertical, 16)
        .accessibilityIdentifier("firstRunUnitsNote")
    }
  }

  private var note: String {
    progress.isRegional(bottle, growth)
      ? "We picked these units based on your iPhone’s region."
      : "You can change these units in Settings."
  }

  private func volume(_ title: String, _ detail: String, _ unit: VolumeUnit) -> some View {
    FirstRunCard(
      title: title, detail: detail, id: "firstRunBottle-\(unit.rawValue)", selected: bottle == unit
    ) { bottle = unit }
  }

  private func size(_ title: String, _ detail: String, _ units: GrowthUnits) -> some View {
    FirstRunCard(
      title: title, detail: detail, id: "firstRunGrowth-\(units.rawValue)",
      selected: growth == units
    ) { growth = units }
  }
}

/// Birth date and sex stay a draft until Open Today. Skip drops it.
struct FirstRunDetails: View {
  let progress: FirstRunProgress
  let store: QuickLogStore
  @State private var field: BirthDetailField?
  @State private var draft = BirthDetailEdit()
  @State private var asks = false
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let values = BirthDetailValues(birthDate: draft.birthDate, sex: draft.sex)
    VStack(spacing: 0) {
      FirstRunBody {
        FirstRunHeading(
          title: "Want to see percentiles?",
          text: "Changelog uses birth date and sex to show growth percentiles in Trends."
        )
        .padding(.bottom, 16)
        FirstRunPair {
          ForEach(missing) { field in card(field, values) }
        }
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        FirstRunNote(text: "Both are optional. You can add them later in Settings.")
          .padding(.vertical, 16)
        if store.birth.shared {
          FirstRunNote(text: BirthDetailsSettings.sharedNotice).padding(.bottom, 16)
            .accessibilityIdentifier("firstRunShared")
        }
      }
      FirstRunActions(
        back: progress.back, skip: progress.skip,
        next: (progress.isLast ? "Open Today" : "Continue", { open(values) }))
    }
    .sheet(item: $field) { BirthDetailSheet(store: store, field: $0, edit: $draft) }
    .alert("Add \(values.names ?? "") to the shared log?", isPresented: $asks) {
      Button("Add") { save(values) }
      Button("Don’t add", role: .cancel) { progress.next() }
    } message: {
      Text(
        BirthDetailField.allCases.compactMap { field in
          field.text(values).map { "\(field.title): \($0)" }
        }.joined(separator: "\n") + "\n\n" + BirthDetailsSettings.sharedNotice)
    }
  }

  /// What a joined or restored log already has isn't asked for.
  private var missing: [BirthDetailField] {
    BirthDetailField.allCases.filter { $0.text(store.birth.values) == nil }
  }

  private func card(_ field: BirthDetailField, _ values: BirthDetailValues) -> some View {
    VStack(spacing: 4) {
      FirstRunCard(
        title: field.title,
        detail: field.text(values) ?? (field == .birthDate ? "Add a date" : "Choose"),
        id: "firstRunDetail-\(field.id)", selected: field.text(values) != nil
      ) { self.field = field }
      let isSet = field.text(values) != nil
      // Beside a set card, the other one keeps the same height.
      if isSet || (!values.isEmpty && !typeSize.isAccessibilitySize) {
        Button("Clear") { clear(field) }
          .font(Pebble.TypeStyle.pillLabel)
          .frame(minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget)
          .accessibilityLabel("Clear \(field.title.lowercased())")
          .accessibilityIdentifier("firstRunClear-\(field.id)")
          .opacity(isSet ? 1 : 0)
          .disabled(!isSet)
          .accessibilityHidden(!isSet)
      }
    }
  }

  private func clear(_ field: BirthDetailField) {
    switch field {
    case .birthDate: draft.birthDate = nil
    case .sex: draft.sex = nil
    }
  }

  private func open(_ values: BirthDetailValues) {
    if values.isEmpty { return progress.next() }
    if store.birth.shared { asks = true } else { save(values) }
  }

  private func save(_ values: BirthDetailValues) {
    Task {
      // A value that came with the log meanwhile stays.
      if let date = values.birthDate, store.birth.values.birthDate == nil {
        await store.changeBirthDetails(.birthDate(date))
      }
      if let sex = values.sex, store.birth.values.sex == nil {
        await store.changeBirthDetails(.sex(sex))
      }
      // Back or Skip in the meantime already went on.
      if progress.page == .details { progress.next() }
    }
  }
}
