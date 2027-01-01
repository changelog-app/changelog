import Core
import SwiftUI

struct BirthDetailsSettings: View {
  let store: QuickLogStore
  @State private var field: BirthDetailField?

  static let sharedNotice =
    "Everyone in this log can see and change birth date and sex. "
    + "Both are encrypted before they leave your iPhone."

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
      SettingsTray(title: "Growth percentiles") {
        ForEach(BirthDetailField.allCases) { field in
          Button {
            self.field = field
          } label: {
            BirthDetailRow(field: field, values: store.birth.values, opens: true)
          }
          .buttonStyle(PebbleButtonStyle(drawsSurface: false))
          .accessibilityLabel(field.title)
          .accessibilityValue(field.text(store.birth.values) ?? "Not set")
          .accessibilityIdentifier("birthDetails-\(field.id)")
        }
      }
      SettingsFootnote {
        VStack(alignment: .leading, spacing: 8) {
          if store.birth.saveFailed {
            Text(BirthDetailsState.saveFailedText)
              .accessibilityIdentifier("birthDetailsFailed")
          }
          Text(
            """
            Both are optional. Trends uses both to show growth percentiles for the first two \
            years.
            """)
          Text(PercentileText.ageNote)
          if store.birth.shared {
            Text(Self.sharedNotice).accessibilityIdentifier("birthDetailsShared")
          }
        }
        .font(Pebble.TypeStyle.rowSubtitle)
      }
    }
    .modifier(BirthDetailDrawer(store: store, field: $field))
  }
}

/// The drawer for one detail. It saves when it closes.
struct BirthDetailDrawer: ViewModifier {
  let store: QuickLogStore
  @Binding var field: BirthDetailField?
  @State private var edit = BirthDetailEdit()

  func body(content: Content) -> some View {
    content.sheet(item: $field) {
      let closed = edit
      edit = BirthDetailEdit()
      Task { await store.saveBirthDetails(closed) }
    } content: {
      BirthDetailSheet(store: store, field: $0, edit: $edit)
    }
  }
}

struct BirthDetailRow: View {
  let field: BirthDetailField
  let values: BirthDetailValues
  var opens = false
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.Size.SettingsGroup

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Size.gap))
      : AnyLayout(HStackLayout(spacing: Size.gap))
    layout {
      Text(field.title).font(Pebble.TypeStyle.rowTitle).foregroundStyle(palette.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: Size.gap) {
        Text(field.text(values) ?? "Not set")
          .font(.body.bold()).foregroundStyle(palette.logButtonGlyph)
        if opens { SettingsChevron() }
      }
    }
    .padding(Size.rowPadding)
    .frame(maxWidth: .infinity, minHeight: Size.rowMinHeight, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}
