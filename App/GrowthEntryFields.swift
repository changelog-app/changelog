import Core
import SwiftUI

struct GrowthFocus: Hashable {
  let kind: TrendsGrowthField
  let part: GrowthField.Part
}

/// Pounds or Ounces, and Done. Sits above the keypad as part of the sheet: a keyboard toolbar
/// covers the save button the first time it shows.
struct GrowthTypingBar: View {
  let draft: GrowthDraft
  @FocusState.Binding var focus: GrowthFocus?
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    if let focus {
      HStack {
        let other = draft[focus.kind].parts(in: draft.units).first { $0 != focus.part }
        if let other, let title = other.title {
          button(title) { self.focus = GrowthFocus(kind: focus.kind, part: other) }
        }
        Spacer()
        button("Done") { self.focus = nil }
      }
      .padding(.horizontal, Pebble.Spacing.readingInset - Pebble.Spacing.screenMargin)
    }
  }

  private func button(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).font(Pebble.TypeStyle.pillLabel)
        .foregroundStyle(palette.logButtonGlyph)
        .frame(minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// The unit switch and one strip per measurement.
struct GrowthEntryFields: View {
  @Binding var draft: GrowthDraft
  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.sheetScroll) private var sheetScroll
  /// The row whose fields are on screen, also when it is not set.
  @State private var typing: TrendsGrowthField?
  @FocusState.Binding var focus: GrowthFocus?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      unitSwitch
      ForEach(TrendsGrowthField.allCases, id: \.self) { kind in
        GrowthEntryRow(
          field: $draft[kind], units: draft.units, typing: typing == kind, focus: $focus,
          open: { open(kind, $0) }, clear: { clear(kind) }
        )
        .id(kind)
      }
    }
    .onChange(of: focus) { old, new in
      if let old, old.kind != new?.kind { finish(old.kind) }
      typing = new?.kind
      if let new { scroll(new.kind) }
    }
    .onChange(of: focus.flatMap { draft[$0.kind].issue }) { _, issue in
      if issue != nil, let focus { scroll(focus.kind) }
    }
  }

  private func scroll(_ kind: TrendsGrowthField) {
    withAnimation { sheetScroll?.scrollTo(kind, anchor: .center) }
  }

  private var unitSwitch: some View {
    let gap = Pebble.Size.MilkToggle.gap
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
    return layout {
      ForEach([GrowthUnits.metric, .imperial], id: \.self) { option in
        Button {
          units.wrappedValue = option
        } label: {
          SheetChoiceLabel(title: option.entryTitle, selected: draft.units == option)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: Pebble.Size.UnitToggle.visualHeight)
            .background { SheetSelection(selected: draft.units == option) }
            .frame(minHeight: Pebble.Size.UnitToggle.hitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .accessibilityRepresentation {
      Picker("Entry units", selection: units) {
        ForEach([GrowthUnits.metric, .imperial], id: \.self) { Text($0.entryTitle).tag($0) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("measurementUnits")
    }
    .disabled(draft.hasInvalidField)
    .opacity(draft.hasInvalidField ? Pebble.Size.SheetPrimary.disabledOpacity : 1)
  }

  private var units: Binding<GrowthUnits> {
    Binding {
      draft.units
    } set: { option in
      focus = nil
      draft.switchUnits(to: option)
    }
  }

  private func open(_ kind: TrendsGrowthField, _ part: GrowthField.Part) {
    typing = kind
    focus = GrowthFocus(kind: kind, part: part)
  }

  private func clear(_ kind: TrendsGrowthField) {
    if focus?.kind == kind { focus = nil }
    draft[kind].clear()
  }

  private func finish(_ kind: TrendsGrowthField) {
    draft[kind].finishTyping()
    guard let message = draft[kind].message(locale: locale) else { return }
    AccessibilityNotification.Announcement(message).post()
  }
}

extension GrowthUnits {
  fileprivate var entryTitle: String { self == .metric ? "Metric" : "Imperial" }
}

private struct GrowthEntryRow: View {
  @Binding var field: GrowthField
  let units: GrowthUnits
  let typing: Bool
  let focus: FocusState<GrowthFocus?>.Binding
  let open: (GrowthField.Part) -> Void
  let clear: () -> Void

  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .title2) private var emptySize = Pebble.Size.AmountStepper.empty
  private typealias Size = Pebble.Size.AmountStepper
  private var stacked: Bool { typeSize.isAccessibilitySize }
  private var showsHint: Bool { !field.isSet && field.hint != nil }
  private var title: String { field.kind.entryTitle }
  /// A lone zero is on its way to "0.5" until the field is left.
  private var message: String? {
    typing && field.issue == .number ? nil : field.message(locale: locale)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SheetHeading(
        title: (showsHint ? "\(title) · last reading" : title).uppercased(),
        action: field.isSet
          ? .init(title: "Clear", label: "Clear \(title.lowercased())", run: clear) : nil)
      strip
      if let message {
        Text(message).font(Pebble.TypeStyle.rowSubtitle)
          .foregroundStyle(palette.destructiveText)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 8)
          .accessibilityIdentifier("growthIssue")
      }
    }
  }

  private var strip: some View {
    let layout =
      stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 4))
    return layout {
      if stacked {
        value
        HStack {
          stepButton(increase: false).frame(maxWidth: .infinity)
          stepButton(increase: true).frame(maxWidth: .infinity)
        }
      } else {
        stepButton(increase: false)
        value
        stepButton(increase: true)
      }
    }
    .padding(.horizontal, stacked ? Size.padding : 8)
    .padding(.vertical, stacked ? Size.padding : 0)
    .frame(maxWidth: .infinity, minHeight: Size.height)
    .pebbleRecessed(radius: Pebble.Radius.strip)
    .accessibilityElement(children: typing ? .contain : .ignore)
    .accessibilityLabel(showsHint ? "\(title), last reading" : title)
    .accessibilityValue(typing ? "" : spokenValue)
    .accessibilityIdentifier("growthRow.\(field.kind.rawValue)")
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: field.step(up: true, in: units)
      case .decrement: field.step(up: false, in: units)
      @unknown default: break
      }
    }
    .accessibilityAction { open(field.parts(in: units)[0]) }
  }

  @ViewBuilder private var value: some View {
    if typing || field.isSet || field.hint != nil {
      GrowthPartsLayout(stacked: stacked) {
        ForEach(field.parts(in: units), id: \.self) { part in
          GrowthPartField(field: $field, part: part, units: units, focus: focus, issue: message)
        }
      }
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
      .onTapGesture { open(field.parts(in: units)[0]) }
    } else {
      Button {
        open(field.parts(in: units)[0])
      } label: {
        Text("Not set").font(.system(size: emptySize, weight: .semibold))
          .foregroundStyle(palette.textSecondary)
          .frame(maxWidth: .infinity, minHeight: Size.stepButton)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }

  private var spokenValue: String {
    if let message { return message }
    if let quantity = field.quantity { return quantity.spokenEntry(in: units, locale: locale) }
    let hint = field.hint.map { "\($0.spokenEntry(in: units, locale: locale)), not set" }
    return hint ?? "Not set"
  }

  private func stepButton(increase: Bool) -> some View {
    SheetStepButton(
      symbol: increase ? "plus" : "minus",
      label: "\(increase ? "Increase" : "Decrease") \(title.lowercased())",
      size: Size.stepButton, disabled: field.stepped(up: increase, in: units) == nil
    ) { field.step(up: increase, in: units) }
  }
}
