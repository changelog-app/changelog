import Core
import SwiftUI

struct BottleShortcutsSettings: View {
  let unit: VolumeUnit
  @Environment(\.dismiss) private var dismiss
  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  /// Nothing until the page is on screen with its locale.
  @State private var draft: BottleShortcutDraft?
  @FocusState private var focus: Int?
  var shortcuts = ShortcutSettings()

  var body: some View {
    CustomizePage(title: "Bottle amount shortcuts") {
      if let draft { rows(draft) }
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
          endTyping()
          shortcuts.setBottleAmounts([], in: unit)
          draft = nil
          dismiss()
        }
      }
    }
    .endsTypingOnTap()
    .onAppear {
      guard draft == nil else { return }
      draft = BottleShortcutDraft(
        stored: shortcuts.bottleAmounts(in: unit), unit: unit, locale: locale)
    }
    .onChange(of: focus) { old, _ in
      guard old != nil else { return }
      store()
      if focus == nil, let issue = draft?.issue(typing: nil, locale: locale) {
        AccessibilityNotification.Announcement(issue.text).post()
      }
    }
    .onDisappear { store() }
  }

  private func rows(_ draft: BottleShortcutDraft) -> some View {
    let issue = draft.issue(typing: focus, locale: locale)
    return SettingsTray(title: "Amounts (\(unit.displayName))") {
      ForEach(draft.texts.indices, id: \.self) { index in
        let problem = issue?.index == index ? issue?.text : nil
        VStack(alignment: .leading, spacing: 0) {
          SettingsRow(
            title: "Shortcut \(index + 1)", symbol: "", stackTrailing: true,
            chipText: String(index + 1)
          ) {
            TextField("Amount", text: text(index))
              .keyboardType(unit == .milliliters ? .numberPad : .decimalPad)
              .focused($focus, equals: index)
              .font(Pebble.TypeStyle.pillLabel)
              .foregroundStyle(palette.textPrimary)
              .frame(minHeight: Pebble.Size.minTapTarget)
              .accessibilityLabel("Shortcut \(index + 1), \(unit.displayName)")
              .accessibilityHint(problem ?? "")
              .accessibilityIdentifier("bottleShortcut\(index + 1)")
          }
          if let problem { ShortcutIssueLabel(text: problem) }
        }
      }
    }
  }

  private func text(_ index: Int) -> Binding<String> {
    Binding {
      draft?.texts[index] ?? ""
    } set: {
      draft?.setText($0, at: index)
    }
  }

  private func store() {
    guard let amounts = draft?.leave(locale: locale) else { return }
    shortcuts.setBottleAmounts(amounts, in: unit)
  }
}

/// Why the value in the row above isn't stored.
struct ShortcutIssueLabel: View {
  let text: String
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Label(text, systemImage: "exclamationmark.circle")
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.bottom, 8)
      .accessibilityIdentifier("shortcutIssue")
  }
}
