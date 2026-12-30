import Core
import SwiftUI

struct TimeShortcutsSettings: View {
  private var shortcuts = ShortcutSettings()
  @Environment(\.pebblePalette) private var palette
  /// The row whose minutes are typed, or were left with a value that can't be stored.
  @State private var draft: TimeShortcutDraft?
  /// What leaving the field just stored: an open menu still names the old minutes.
  @State private var stored: (old: Int, new: Int)?
  @FocusState private var typing: Bool

  private var minutes: [Int] { shortcuts.value.minutes }

  var body: some View {
    CustomizePage(title: "Time shortcuts") {
      VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
        SettingsTray(title: "Shortcuts") {
          ForEach(minutes.indices, id: \.self) { index in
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
    .endsTypingOnTap()
    .onChange(of: typing) { if !typing { leave() } }
    .onDisappear { leave() }
  }

  private func shortcut(_ index: Int) -> some View {
    let title: LocalizedStringKey = "Shortcut \(index + 1)"
    let current = minutes[index]
    let edited = draft?.shortcut == current ? draft : nil
    let issue = edited?.issue(typing: typing, stored: minutes)
    return VStack(alignment: .leading, spacing: 0) {
      SettingsRow(
        title: title, symbol: "", stackTrailing: true, titleIsDecorative: true,
        chipText: String(index + 1)
      ) {
        HStack(spacing: 6) {
          if edited != nil { field(index, issue: issue) }
          menu(current, showsValue: edited == nil)
            .accessibilityLabel(Text(title))
            .accessibilityValue("\(DurationText.spoken(minutes: current)) ago")
            .accessibilityIdentifier("timeShortcut\(index + 1)")
        }
        // Else the menu's element spans the row, and a tap on its middle opens nothing.
        .accessibilityElement(children: .contain)
      }
      if let issue { ShortcutIssueLabel(text: issue) }
    }
  }

  private func field(_ index: Int, issue: String?) -> some View {
    HStack(spacing: 2) {
      TextField(
        "Minutes", text: Binding(get: { draft?.text ?? "" }, set: { draft?.text = $0 }),
        prompt: Text("0").foregroundStyle(palette.textSecondary)
      )
      .keyboardType(.numberPad)
      .focused($typing)
      .fixedSize()
      .overlay(alignment: .bottom) {
        if typing { palette.runBar.frame(height: 2).accessibilityHidden(true) }
      }
      .accessibilityLabel("Shortcut \(index + 1), minutes")
      .accessibilityHint(issue ?? "")
      .accessibilityIdentifier("timeShortcutMinutes")
      .onAppear {
        typing = true
        selectTypedText()
      }
      Text("min ago").accessibilityHidden(true)
    }
    .font(Pebble.TypeStyle.pillLabel)
    .foregroundStyle(palette.textPrimary)
    .frame(minHeight: Pebble.Size.minTapTarget)
  }

  private func menu(_ current: Int, showsValue: Bool) -> some View {
    Menu {
      ForEach(Set(TimeShortcutPreferences.options + [current]).sorted(), id: \.self) { value in
        Button {
          pick(value, for: current)
        } label: {
          if value == current {
            Label(DurationText.compact(minutes: value), systemImage: "checkmark")
          } else {
            Text(DurationText.compact(minutes: value))
          }
        }
        .accessibilityLabel(DurationText.spoken(minutes: value))
        .disabled(value != current && minutes.contains(value))
      }
      Button("Custom…") {
        draft = TimeShortcutDraft(minutes[row(of: current)])
        typing = true
      }
    } label: {
      HStack(spacing: 6) {
        if showsValue {
          Text("\(DurationText.compact(minutes: current)) ago")
            .font(Pebble.TypeStyle.pillLabel)
            .foregroundStyle(palette.textPrimary)
        }
        SettingsChevron(menu: true)
      }
      .frame(
        minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget,
        alignment: .trailing
      )
      .contentShape(Rectangle())
    }
  }

  /// By value, never by position: storing one shortcut can move the others.
  private func row(of current: Int) -> Int {
    minutes.firstIndex(of: current) ?? minutes.firstIndex(of: stored?.new ?? current) ?? 0
  }

  private func pick(_ value: Int, for current: Int) {
    let index = row(of: current)
    draft = nil
    guard value == minutes[index] || !minutes.contains(value) else { return }
    shortcuts.replace(at: index, with: value)
  }

  private func leave() {
    guard let change = TimeShortcutDraft.leave(&draft, stored: minutes),
      let index = minutes.firstIndex(of: change.old)
    else { return }
    stored = change
    shortcuts.replace(at: index, with: change.new)
  }
}
