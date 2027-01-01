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
        BottleShortcutsSettings(unit: unit).clearOfFooter()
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
            """
            Growth never appears on the Quick log widget. Other buttons you hide leave it too. \
            You can still log everything with +.
            """
          )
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
                kind.glyph.resizable().scaledToFit()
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
      image: kind.glyph,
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

extension LogButtonKind {
  fileprivate var title: String { rawValue.capitalized }

  fileprivate var glyph: Image {
    switch self {
    case .bottle: Image("glyph-bottle")
    case .diaper: Image("glyph-diaper")
    case .nursing: Image("glyph-nurse")
    case .pump: Image("glyph-pump")
    case .growth: Image(systemName: "ruler")
    }
  }
}
