import Core
import SwiftUI

struct BirthDetailSheet: View {
  let store: QuickLogStore
  let field: BirthDetailField
  @Binding var edit: BirthDetailEdit
  @State private var asksToRemove = false
  @State private var today = LogSheetClock.now
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let saved = field.text(store.birth.values) != nil
    LogSheet(title: field.title, store: store, canCancel: false, savesOnClose: true) {
      if store.birth.shared {
        Text(BirthDetailsSettings.sharedNotice)
          .font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      switch field {
      case .birthDate: wheel
      case .sex: choices
      }
    } actions: {
      VStack(spacing: 8) {
        SheetPrimaryButton(title: "Done", id: "birthDetailDone", enabled: true, logs: false) {
          dismiss()
        }
        if saved {
          Button {
            asksToRemove = true
          } label: {
            Text("Remove \(field.title.lowercased())")
              .font(Pebble.TypeStyle.logButtonLabel)
              .foregroundStyle(palette.destructiveText)
              .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget, alignment: .leading)
              .padding(.horizontal, 8)
              .contentShape(Rectangle())
          }
          .buttonStyle(PebbleButtonStyle(drawsSurface: false))
          .accessibilityIdentifier("birthDetailRemove")
        }
      }
    }
    .sheet(isPresented: $asksToRemove, onDismiss: closeIfRemoved) {
      BirthDetailRemoval(store: store, field: field) { edit.removes = field }
    }
  }

  private func closeIfRemoved() {
    if edit.removes != nil { dismiss() }
  }

  private var wheel: some View {
    DatePicker(
      field.title,
      selection: Binding {
        (edit.birthDate ?? store.birth.values.birthDate)?.start(in: .current) ?? today
      } set: {
        edit.birthDate = BirthDate($0, calendar: .current)
      }, in: ...today, displayedComponents: .date
    )
    .datePickerStyle(.wheel)
    .labelsHidden()
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.LogSheet.wheelHeight)
    .accessibilityIdentifier("birthDatePicker")
  }

  private var choices: some View {
    VStack(spacing: 0) {
      ForEach(BabySex.allCases, id: \.self) { sex in
        let selected = (edit.sex ?? store.birth.values.sex) == sex
        Button {
          edit.sex = sex
        } label: {
          HStack {
            Text(sex.title).font(Pebble.TypeStyle.rowTitle)
              .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
              Image(systemName: "checkmark").font(.body.bold())
                .foregroundStyle(palette.logButtonGlyph)
                .accessibilityHidden(true)
            }
          }
          .frame(minHeight: Pebble.Size.SettingsGroup.rowMinHeight)
          .contentShape(Rectangle())
        }
        .buttonStyle(PebbleButtonStyle(drawsSurface: false))
        .accessibilityLabel(sex.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sex-\(sex.rawValue)")
      }
    }
  }
}

private struct BirthDetailRemoval: View {
  let store: QuickLogStore
  let field: BirthDetailField
  let remove: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette

  private var message: String {
    let place = store.birth.shared ? "for everyone in this log" : "from this log on this iPhone"
    let (name, other) = field == .birthDate ? ("the birth date", "sex") : ("sex", "birth date")
    return """
      This removes \(name) \(place). Measurements and \(other) stay. Trends won’t show \
      percentiles without both details.
      """
  }

  var body: some View {
    let name = field.title.lowercased()
    LogSheet(title: "Remove \(name)?", store: store, canCancel: true) {
      Text(message).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    } actions: {
      VStack(spacing: 12) {
        SheetChoiceButton(title: "Remove \(name)", id: "birthDetailConfirmRemoval", accent: true) {
          remove()
          dismiss()
        }
        SheetChoiceButton(title: "Cancel", id: "birthDetailKeep") { dismiss() }
      }
    }
  }
}

/// One of two equal answers at the bottom of a drawer.
struct SheetChoiceButton: View {
  let title: String
  let id: String
  var accent = false
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(Pebble.TypeStyle.logButtonLabel)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetPrimary.height)
        .foregroundStyle(accent ? palette.logButtonGlyph : palette.textPrimary)
    }
    .buttonStyle(PebbleButtonStyle())
    .accessibilityIdentifier(id)
  }
}
