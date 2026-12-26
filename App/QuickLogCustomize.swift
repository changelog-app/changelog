import Core
import SwiftUI
import WidgetKit

struct QuickLogCustomize: View {
  @AppStorage(LogButtonDefaults.key, store: LogButtonDefaults.suite) private var stored = Data()
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.locale) private var locale
  private var shortcuts = ShortcutSettings()

  var body: some View {
    SettingsTray(title: "Customize") {
      settingsLink("Log buttons", symbol: "rectangle.grid.2x2") { LogButtonsSettings() }
        .accessibilityValue(
          LogButtonPreferences(stored: stored).shown.map(\.title).joined(separator: ", ")
        )
        .accessibilityIdentifier("settingsLogButtons")
      settingsLink("Time shortcuts", symbol: "clock.arrow.circlepath") {
        TimeShortcutsSettings()
      }
      .accessibilityValue(timeSubtitle)
      .accessibilityIdentifier("settingsTimeShortcuts")
      NavigationLink {
        BottleShortcutsSettings(unit: unit)
      } label: {
        SettingsRow(
          title: "Bottle amount shortcuts", symbol: "", subtitle: bottleSubtitle,
          stackTrailing: true, image: Image("glyph-bottle")
        ) { SettingsChevron() }
      }
      .buttonStyle(PebbleButtonStyle(drawsSurface: false))
      .accessibilityLabel("Bottle amount shortcuts")
      .accessibilityValue(bottleSubtitle)
      .accessibilityIdentifier("settingsBottleShortcuts")
      LiveActivityToggle()
    }
  }

  private var bottleSubtitle: String {
    let stored = shortcuts.bottleAmounts(in: unit)
    let maximum = SheetVolume.maximum(for: unit)
    guard let amounts = BottleAmountRing.customValues(stored, unit: unit, maximum: maximum)
    else { return "Based on last bottle" }
    let values = amounts.map { $0.formatted(.number.locale(locale)) }.joined(separator: ", ")
    return "\(values) \(unit.displayName)"
  }

  private var timeSubtitle: String {
    guard shortcuts.ringEnabled else { return "Ring off." }
    let values = shortcuts.value.minutes
    let text = values.map(DurationText.spoken(minutes:)).joined(separator: ", ")
    return "\(text) ago. Ring on."
  }
}

private struct BottleShortcutsSettings: View {
  let unit: VolumeUnit
  @Environment(\.dismiss) private var dismiss
  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  @State private var fields = ["", "", ""]
  private var shortcuts = ShortcutSettings()

  private var values: [Double]? {
    let amounts = fields.compactMap {
      SheetVolume.parse($0, unit: unit, locale: locale).volume?.value
    }
    return BottleAmountRing.customValues(
      amounts, unit: unit, maximum: SheetVolume.maximum(for: unit))
  }

  var body: some View {
    CustomizePage(title: "Bottle amount shortcuts") {
      SettingsTray(title: "Amounts (\(unit.displayName))") {
        ForEach(fields.indices, id: \.self) { index in
          SettingsRow(
            title: "Shortcut \(index + 1)", symbol: "", stackTrailing: true,
            chipText: String(index + 1)
          ) {
            TextField("Amount", text: $fields[index])
              .keyboardType(unit == .milliliters ? .numberPad : .decimalPad)
              .font(Pebble.TypeStyle.pillLabel)
              .foregroundStyle(palette.textPrimary)
              .frame(minHeight: Pebble.Size.minTapTarget)
              .accessibilityLabel("Shortcut \(index + 1), \(unit.displayName)")
              .accessibilityIdentifier("bottleShortcut\(index + 1)")
          }
        }
      }
      SettingsFootnote {
        let maximum = SheetVolume.maximum(for: unit)
        Text("Enter three different amounts, up to \(maximum) \(unit.displayName).")
        if unit == .milliliters {
          Text("Use whole milliliters. The ring shows them smallest first.")
        } else {
          Text("Use up to one decimal place. The ring shows them smallest first.")
        }
      }
      SettingsTray(title: "Use shortcuts") {
        settingsButton("Use last bottle", symbol: "arrow.counterclockwise") {
          shortcuts.setBottleAmounts([], in: unit)
          dismiss()
        }
        settingsButton("Save shortcuts", symbol: "checkmark") {
          guard let values else { return }
          shortcuts.setBottleAmounts(values, in: unit)
          dismiss()
        }
        .disabled(values == nil)
        .accessibilityIdentifier("saveBottleShortcuts")
      }
    }
    .onAppear {
      let ring = BottleAmountRing(
        last: nil, unit: unit, maximum: SheetVolume.maximum(for: unit),
        stored: shortcuts.bottleAmounts(in: unit))
      fields = ring.values.map { amount in
        amount.map { SheetVolume.text(Volume(value: $0, unit: unit), in: unit, locale: locale) }
          ?? ""
      }
    }
  }
}

private struct LogButtonsSettings: View {
  @AppStorage(LogButtonDefaults.key, store: LogButtonDefaults.suite) private var stored = Data()
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  private var preference: LogButtonPreferences { LogButtonPreferences(stored: stored) }

  var body: some View {
    CustomizePage(title: "Log buttons") {
      preview.accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
        SettingsTray(title: "Shown on Today") {
          ForEach(Array(preference.order.enumerated()), id: \.element) { index, kind in
            row(kind, index: index)
              .dropDestination(for: String.self) { values, _ in
                guard let value = values.first, let dragged = LogButtonKind(rawValue: value)
                else { return false }
                change { $0.move(dragged, to: index) }
                return true
              }
          }
        }
        SettingsFootnote {
          Text(
            "Hidden buttons also leave the Quick log widget. Timeline and Siri can still log them.")
        }
      }
    }
  }

  private var preview: some View {
    typealias Preview = Pebble.Size.LogButtonPreview
    return SettingsTray(title: "Preview") {
      VStack(spacing: Preview.gap) {
        let rows = typeSize.isAccessibilitySize ? preference.shown.map { [$0] } : preference.rows()
        ForEach(rows, id: \.self) { row in
          HStack(spacing: Preview.gap) {
            ForEach(row, id: \.self) { kind in
              VStack(spacing: 2) {
                Image(kind.glyph).resizable().scaledToFit()
                  .frame(width: Preview.glyph, height: Preview.glyph)
                  .foregroundStyle(palette.logButtonGlyph)
                Text(kind.title).font(Pebble.TypeStyle.pillLabel)
                  .foregroundStyle(palette.textPrimary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .padding(.horizontal, 6)
              .frame(maxWidth: .infinity, minHeight: Preview.buttonHeight)
            }
          }
        }
      }
      .padding(Preview.padding)
      .pebbleRecessed(radius: Preview.radius)
    }
  }

  private func row(_ kind: LogButtonKind, index: Int) -> some View {
    let shown = !preference.hidden.contains(kind)
    let title = LocalizedStringKey(kind.title)
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
    return SettingsRow(
      title: title, symbol: "", subtitle: shown ? nil : "Hidden", stackTrailing: true,
      image: Image(kind.glyph),
      titleIsDecorative: true, chipOpacity: shown ? 1 : 0.45
    ) {
      layout {
        Toggle(isOn: Binding(get: { shown }, set: { _ in change { $0.toggle(kind) } })) {
          PebbleSwitchTrack(isOn: shown)
            .frame(minHeight: Pebble.Size.minTapTarget)
            .contentShape(Rectangle())
        }
        .toggleStyle(PebbleSwitchStyle(label: title))
        .accessibilityActions { moveActions(kind, index: index) }
        .accessibilityIdentifier("logButton\(kind.title)")
        .disabled(!preference.canToggle(kind))

        Menu {
          moveActions(kind, index: index)
        } label: {
          Image(systemName: "line.3.horizontal")
            .foregroundStyle(palette.textSecondary)
            .frame(minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Reorder \(kind.title)")
        .draggable(kind.rawValue)
      }
    }
  }

  @ViewBuilder private func moveActions(_ kind: LogButtonKind, index: Int) -> some View {
    if index > 0 {
      Button("Move up") { change { $0.move(kind, to: index - 1) } }
    }
    if index < preference.order.count - 1 {
      Button("Move down") { change { $0.move(kind, to: index + 1) } }
    }
  }

  private func change(_ edit: (inout LogButtonPreferences) -> Void) {
    var next = preference
    edit(&next)
    guard next != preference, let encoded = try? next.encoded() else { return }
    stored = encoded
    WidgetCenter.shared.reloadTimelines(ofKind: CareWidgetFile.quickLogKind)
  }
}

private struct TimeShortcutsSettings: View {
  private var shortcuts = ShortcutSettings()
  @Environment(\.pebblePalette) private var palette
  @State private var editing: Int?
  @State private var customMinutes = ""
  @State private var showsCustomMinutes = false

  private var validMinutes: Int? {
    guard let editing, let minutes = Int(customMinutes),
      TimeShortcutPreferences.allowedMinutes.contains(minutes),
      !shortcuts.value.minutes.enumerated().contains(where: {
        $0.offset != editing && $0.element == minutes
      })
    else { return nil }
    return minutes
  }

  var body: some View {
    CustomizePage(title: "Time shortcuts") {
      VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
        SettingsTray(title: "Shortcuts") {
          ForEach(shortcuts.value.minutes.indices, id: \.self) { index in
            shortcut(index).opacity(shortcuts.ringEnabled ? 1 : Pebble.Size.disabledOpacity)
          }
        }
        .disabled(!shortcuts.ringEnabled)
        SettingsFootnote { Text("Used by the time ring. Sorted shortest first.") }
      }
      SettingsTray(title: "Long-press") {
        let title: LocalizedStringKey = "Time ring"
        Toggle(isOn: Binding(get: { shortcuts.ringEnabled }, set: { shortcuts.ringEnabled = $0 })) {
          SettingsRow(
            title: title, symbol: "circle.dashed", subtitle: "Hold a log button to pick a time",
            stackTrailing: true
          ) {
            PebbleSwitchTrack(isOn: shortcuts.ringEnabled)
          }
        }
        .toggleStyle(PebbleSwitchStyle(label: title))
        .accessibilityHint("Hold a log button to pick a time")
        .accessibilityIdentifier("timeRingEnabled")
      }
    }
    .sheet(isPresented: $showsCustomMinutes) {
      NavigationStack {
        CustomizePage(title: "Custom time shortcut") {
          SettingsTray(title: "Minutes ago") {
            SettingsRow(title: "Minutes", symbol: "clock", stackTrailing: true) {
              TextField("Minutes", text: $customMinutes)
                .keyboardType(.numberPad)
                .frame(minHeight: Pebble.Size.minTapTarget)
            }
          }
          SettingsFootnote { Text("Enter 1 to 120 minutes. Each shortcut must be different.") }
        }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { showsCustomMinutes = false }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              guard let editing, let validMinutes else { return }
              shortcuts.replace(at: editing, with: validMinutes)
              showsCustomMinutes = false
            }
            .disabled(validMinutes == nil)
          }
        }
      }
    }
  }

  private func shortcut(_ index: Int) -> some View {
    let title: LocalizedStringKey = "Shortcut \(index + 1)"
    let current = shortcuts.value.minutes[index]
    return SettingsRow(
      title: title, symbol: "", stackTrailing: true, titleIsDecorative: true,
      chipText: String(index + 1)
    ) {
      Menu {
        ForEach(Set(TimeShortcutPreferences.options + [current]).sorted(), id: \.self) { value in
          Button {
            shortcuts.replace(at: index, with: value)
          } label: {
            if value == current {
              Label(DurationText.compact(minutes: value), systemImage: "checkmark")
            } else {
              Text(DurationText.compact(minutes: value))
            }
          }
          .accessibilityLabel(DurationText.spoken(minutes: value))
          .disabled(value != current && shortcuts.value.minutes.contains(value))
        }
        Button("Custom…") {
          editing = index
          customMinutes = String(current)
          showsCustomMinutes = true
        }
        .accessibilityIdentifier("customTimeShortcut")
      } label: {
        HStack(spacing: 6) {
          Text("\(DurationText.compact(minutes: current)) ago")
            .font(Pebble.TypeStyle.pillLabel)
            .foregroundStyle(palette.textPrimary)
          SettingsChevron(menu: true)
        }
        .frame(minHeight: Pebble.Size.minTapTarget)
        .contentShape(Rectangle())
      }
      .accessibilityLabel(Text(title))
      .accessibilityValue("\(DurationText.spoken(minutes: current)) ago")
      .accessibilityIdentifier("timeShortcut\(index + 1)")
    }
  }
}

private struct CustomizePage<Content: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.sectionGap, content: content)
        .padding(Pebble.Spacing.screenMargin)
    }
    .background { PebbleBackground() }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .pebbleInlineTitleColor()
  }
}

extension LogButtonKind {
  fileprivate var title: String { rawValue.capitalized }

  fileprivate var glyph: String {
    switch self {
    case .bottle: "glyph-bottle"
    case .diaper: "glyph-diaper"
    case .nursing: "glyph-nurse"
    case .pump: "glyph-pump"
    }
  }
}
