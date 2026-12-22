import Core
import SwiftUI
import WidgetKit

struct QuickLogCustomize: View {
  @AppStorage(LogButtonDefaults.key, store: LogButtonDefaults.suite) private var stored = Data()
  @AppStorage("liveActivityEnabled", store: .standard) private var liveActivityEnabled = true
  private var shortcuts = ShortcutSettings()

  var body: some View {
    SettingsTray(title: "Customize") {
      settingsLink(
        "Log buttons",
        subtitle: LogButtonPreferences(stored: stored).shown.map(\.title).joined(separator: ", "),
        symbol: "rectangle.grid.2x2"
      ) { LogButtonsSettings() }
      .accessibilityIdentifier("settingsLogButtons")
      settingsLink(
        "Time shortcuts", subtitle: timeSubtitle(spoken: false), symbol: "clock.arrow.circlepath"
      ) {
        TimeShortcutsSettings()
      }
      .accessibilityValue(timeSubtitle(spoken: true))
      .accessibilityIdentifier("settingsTimeShortcuts")
      LiveActivitySetting(isOn: Binding(get: { liveActivityEnabled }, set: setLiveActivity))
    }
  }

  private func setLiveActivity(_ enabled: Bool) {
    liveActivityEnabled = enabled
    let runtime = PracticePushRuntime.shared
    FeedTimers.preferenceChanged(
      enabled: enabled, events: runtime.store.events, practice: runtime.live.entries)
    runtime.liveActivityChanged()
  }

  private func timeSubtitle(spoken: Bool) -> String {
    guard shortcuts.ringEnabled else { return "Ring off." }
    let values = shortcuts.value.minutes
    let text = values.map {
      spoken ? DurationText.spoken(minutes: $0) : DurationText.compact(minutes: $0)
    }.joined(separator: ", ")
    return "\(text) ago. Ring on."
  }
}

struct LiveActivitySetting: View {
  @Binding var isOn: Bool

  var body: some View {
    let title: LocalizedStringKey = "Live Activity"
    Toggle(isOn: $isOn) {
      SettingsRow(title: title, symbol: "platter.filled.top.iphone") {
        PebbleSwitchTrack(isOn: isOn)
      }
    }
    .toggleStyle(PebbleSwitchStyle(label: title))
    .accessibilityIdentifier("liveActivityEnabled")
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
    return VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.headerGap) {
      Text("PREVIEW")
        .font(Pebble.TypeStyle.sectionHeader)
        .tracking(Pebble.TypeStyle.sectionHeaderTracking)
        .foregroundStyle(palette.textSecondary)
        .padding(.leading, Pebble.Size.SettingsGroup.headerLeading)
      VStack(spacing: Preview.gap) {
        let rows = typeSize.isAccessibilitySize ? preference.shown.map { [$0] } : preference.rows()
        ForEach(rows, id: \.self) { row in
          HStack(spacing: Preview.gap) {
            ForEach(row, id: \.self) { kind in
              HStack(spacing: 6) {
                Image(kind.glyph).resizable().scaledToFit()
                  .frame(width: Preview.glyph, height: Preview.glyph)
                  .foregroundStyle(palette.logButtonGlyph)
                Text(kind.title).font(Pebble.TypeStyle.pillLabel)
                  .foregroundStyle(palette.logButtonLabel)
              }
              .padding(.horizontal, 6)
              .frame(maxWidth: .infinity, minHeight: Preview.buttonHeight)
              .pebbleRaised(radius: Preview.buttonHeight / 2, fill: palette.logButtonFill)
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
      title: title, symbol: "", subtitle: shown ? nil : "Hidden", image: Image(kind.glyph),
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
            title: title, symbol: "circle.dashed", subtitle: "Hold a log button to pick a time"
          ) {
            PebbleSwitchTrack(isOn: shortcuts.ringEnabled)
          }
        }
        .toggleStyle(PebbleSwitchStyle(label: title))
        .accessibilityHint("Hold a log button to pick a time")
        .accessibilityIdentifier("timeRingEnabled")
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
        ForEach(TimeShortcutPreferences.options, id: \.self) { value in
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
      } label: {
        HStack(spacing: 6) {
          Text("\(DurationText.compact(minutes: current)) ago")
            .font(Pebble.TypeStyle.pillLabel)
            .foregroundStyle(palette.textPrimary)
          SettingsChevron(menu: true)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(minHeight: 44)
        .pebbleRaised(radius: 22)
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
        .padding([.horizontal, .bottom], Pebble.Spacing.screenMargin)
        .padding(.top, 15)
    }
    .background { PebbleBackground() }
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
