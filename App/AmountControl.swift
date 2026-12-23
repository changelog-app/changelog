import Core
import SwiftUI

struct MilkTypeControl: View {
  @Binding var milk: MilkType?
  var showsClearButton = false
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Pebble.Size.MilkToggle.gap))
      : AnyLayout(HStackLayout(spacing: Pebble.Size.MilkToggle.gap))
    VStack(alignment: .leading, spacing: 8) {
      SheetSectionLabel("MILK")
      layout {
        ForEach(MilkType.allCases, id: \.self) { option in
          Button {
            milk = option
          } label: {
            SheetChoiceLabel(title: option.displayName, selected: milk == option)
              .padding(.horizontal, 4)
              .frame(maxWidth: .infinity, minHeight: Pebble.Size.MilkToggle.height)
              .background { SheetSelection(selected: milk == option) }
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .pebbleRecessed(radius: Pebble.Radius.strip)
      .accessibilityRepresentation {
        Picker("Milk", selection: $milk) {
          ForEach(MilkType.allCases, id: \.self) { option in
            Text(option.displayName).tag(Optional(option))
          }
        }
        .pickerStyle(.segmented)
      }
      if showsClearButton && milk != nil {
        Button {
          milk = nil
        } label: {
          Text("Clear milk type").font(Pebble.TypeStyle.pillLabel)
            .foregroundStyle(palette.textSecondary)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
      }
    }
  }
}

struct AmountControl: View {
  enum Kind { case bottle, pump }
  @Binding var amount: String
  @Binding var unit: VolumeUnit
  let kind: Kind
  let validation: SheetVolume.Validation
  var suggestion: Volume?
  var caption: String?
  let fieldID: String
  var editing: Binding<Bool>?
  var clearBottleDefaults: (() -> Void)?

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .largeTitle) private var amountSize = Pebble.Size.AmountStepper.value
  @ScaledMetric(relativeTo: .title3) private var unitSize = Pebble.Size.AmountStepper.unit
  @ScaledMetric(relativeTo: .title2) private var emptySize = Pebble.Size.AmountStepper.empty
  @State private var localEditing = false
  @FocusState private var focused: Bool

  private var isEditing: Binding<Bool> { editing ?? $localEditing }
  private var volume: Volume? {
    if case .tooLarge(let entered) = validation { return entered }
    return validation.volume
  }
  private var maximum: Double { Double(SheetVolume.maximum(for: unit)) }
  private var step: Double { unit == .milliliters ? 10 : 0.5 }
  private var presets: [Int] {
    Self.presets(in: unit, kind: kind)
  }

  static func presets(in unit: VolumeUnit, kind: Kind) -> [Int] {
    if unit == .milliliters { return kind == .bottle ? [60, 90, 120, 150] : [60, 90, 120] }
    return kind == .bottle ? [2, 3, 4, 5] : [2, 3, 4]
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      detailLayout {
        SheetSectionLabel("AMOUNT")
        if !typeSize.isAccessibilitySize { Spacer() }
        unitToggle
      }
      if isEditing.wrappedValue {
        detailLayout {
          TextField("Amount", text: $amount)
            .keyboardType(.decimalPad)
            .frame(minHeight: 44)
            .focused($focused)
            .accessibilityLabel("Amount, optional")
            .accessibilityIdentifier(fieldID)
          Button {
            finishEditing()
            if let hint = validation.hint { AccessibilityNotification.Announcement(hint).post() }
          } label: {
            Text("Done").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }
        }
        .padding(.horizontal, Pebble.Size.AmountStepper.padding)
        .frame(minHeight: Pebble.Size.AmountStepper.height)
        .pebbleRecessed(radius: Pebble.Radius.strip)
      } else {
        stepper
      }
      if let caption {
        detailLayout {
          Text(caption).font(Pebble.TypeStyle.rowSubtitle)
            .foregroundStyle(palette.textSecondary)
          if let clearBottleDefaults {
            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
            clearButton("Clear") {
              clearBottleDefaults()
            }
            .accessibilityLabel("Clear bottle defaults")
          }
        }
      }
      if let hint = validation.hint {
        Label(hint, systemImage: "exclamationmark.circle")
          .font(Pebble.TypeStyle.rowSubtitle)
          .fixedSize(horizontal: false, vertical: true)
      }
      if kind == .pump {
        VStack(alignment: .leading, spacing: 4) {
          Text(unit.displayName)
            .font(Pebble.TypeStyle.pillLabel)
            .foregroundStyle(palette.textSecondary)
            .accessibilityIdentifier("pumpPresetUnit")
          chips
        }
      } else {
        chips
      }
      if !amount.isEmpty && (caption == nil || clearBottleDefaults == nil) {
        clearButton("Clear amount") { amount = "" }
      }
    }
  }

  private var detailLayout: AnyLayout {
    typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
  }

  private func clearButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button {
      action()
      finishEditing()
    } label: {
      Text(title).font(Pebble.TypeStyle.pillLabel)
        .foregroundStyle(palette.logButtonGlyph)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
  }

  private var unitToggle: some View {
    detailLayout {
      ForEach(VolumeUnit.allCases, id: \.self) { option in
        Button {
          guard option != unit else { return }
          if let volume { amount = SheetVolume.text(volume, in: option, locale: locale) }
          unit = option
        } label: {
          SheetChoiceLabel(title: option.displayName, selected: unit == option)
            .padding(.horizontal, Pebble.Size.UnitToggle.padding)
            .frame(
              minWidth: Pebble.Size.UnitToggle.minOptionWidth,
              minHeight: Pebble.Size.UnitToggle.visualHeight
            )
            .background { SheetSelection(selected: unit == option) }
            .frame(minHeight: Pebble.Size.UnitToggle.hitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option == .milliliters ? "Milliliters" : "Fluid ounces")
        .accessibilityAddTraits(unit == option ? .isSelected : [])
      }
    }
  }

  private var stepper: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
    return layout {
      stepButton(increase: false)
      Button {
        beginEditing()
      } label: {
        Group {
          if let volume {
            let valueLayout =
              typeSize.isAccessibilitySize
              ? AnyLayout(VStackLayout(spacing: 4))
              : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 4))
            valueLayout {
              Text(number(volume.value)).font(.system(size: amountSize, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(palette.timer)
              Text(unit.displayName).font(.system(size: unitSize, weight: .semibold))
                .foregroundStyle(palette.textSecondary)
            }
          } else {
            Text(amount.isEmpty ? "Not set" : amount)
              .font(.system(size: emptySize, weight: .semibold))
              .foregroundStyle(palette.textSecondary)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
      }
      .buttonStyle(.plain)
      stepButton(increase: true)
    }
    .padding(Pebble.Size.AmountStepper.padding)
    .frame(minHeight: Pebble.Size.AmountStepper.height)
    .pebbleRecessed(radius: Pebble.Radius.strip)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Amount")
    .accessibilityValue(volume.map { spoken($0.value) } ?? "Not set")
    .accessibilityIdentifier("amountValue")
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: adjust(increase: true)
      case .decrement: adjust(increase: false)
      @unknown default: break
      }
    }
    .accessibilityAction { beginEditing() }
  }

  private func stepButton(increase: Bool) -> some View {
    let disabled = increase ? (volume?.value ?? 0) >= maximum : volume == nil
    return SheetStepButton(
      symbol: increase ? "plus" : "minus", label: increase ? "Increase amount" : "Decrease amount",
      size: Pebble.Size.AmountStepper.stepButton, disabled: disabled
    ) { adjust(increase: increase) }
  }

  private func adjust(increase: Bool) {
    let current = volume?.value ?? 0
    guard increase ? current < maximum : current > 0 else { return }
    let value = min(maximum, max(0, current + (increase ? step : -step)))
    amount =
      value > 0 ? SheetVolume.text(Volume(value: value, unit: unit), in: unit, locale: locale) : ""
  }
}

extension AmountControl {
  private var chips: some View {
    let suggestion = SheetVolume.suggested(self.suggestion, in: unit)
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Pebble.Size.AmountChip.gap))
      : AnyLayout(AmountChipRow(hasSuggestion: suggestion != nil))
    return layout {
      if let suggestion {
        let text = SheetVolume.text(suggestion, in: unit, locale: locale)
        let value = suggestion.value(in: unit)
        chip(
          text: text, title: "Last: \(number(value))", label: "Last pump, \(spoken(value))",
          id: "lastPumpAmount")
      }
      ForEach(presets, id: \.self) { value in
        let text = number(Double(value))
        chip(text: text, title: text, label: spoken(Double(value)), id: "amountChip\(value)")
      }
    }
    .pebbleRecessed(radius: Pebble.Radius.strip)
  }

  private func chip(text: String, title: String, label: String, id: String) -> some View {
    let selected =
      volume != nil && volume == SheetVolume.parse(text, unit: unit, locale: locale).volume
    return Button {
      amount = text
      finishEditing()
    } label: {
      SheetChoiceLabel(title: title, selected: selected)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.AmountChip.height)
        .background { SheetSelection(selected: selected) }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityIdentifier(id)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func beginEditing() {
    isEditing.wrappedValue = true
    focused = true
  }

  private func finishEditing() {
    focused = false
    isEditing.wrappedValue = false
  }

  private func number(_ value: Double) -> String {
    value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...2)))
  }

  private func spoken(_ value: Double) -> String {
    let name =
      unit == .milliliters
      ? (value == 1 ? "milliliter" : "milliliters")
      : (value == 1 ? "fluid ounce" : "fluid ounces")
    return "\(number(value)) \(name)"
  }
}

private struct AmountChipRow: Layout {
  let hasSuggestion: Bool

  private func widths(_ width: CGFloat, count: Int) -> [CGFloat] {
    guard count > 0 else { return [] }
    let factor = hasSuggestion ? Pebble.Size.AmountChip.suggestionWidthFactor : 1
    let available = width - CGFloat(count - 1) * Pebble.Size.AmountChip.gap
    let regular = max(0, available) / (CGFloat(count - 1) + factor)
    return [regular * factor] + Array(repeating: regular, count: count - 1)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let ideal =
      subviews.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(.unspecified).width }
      + CGFloat(max(0, subviews.count - 1)) * Pebble.Size.AmountChip.gap
    let proposed = proposal.width ?? ideal
    let width = proposed.isFinite ? proposed : ideal
    let heights = zip(subviews, widths(width, count: subviews.count)).map {
      $0.0.sizeThatFits(ProposedViewSize(width: $0.1, height: nil)).height
    }
    return CGSize(width: width, height: heights.max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var leading = bounds.minX
    for (view, width) in zip(subviews, widths(bounds.width, count: subviews.count)) {
      view.place(
        at: CGPoint(x: leading, y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: width, height: bounds.height))
      leading += width + Pebble.Size.AmountChip.gap
    }
  }
}

struct SheetSectionLabel: View {
  let title: String
  @Environment(\.pebblePalette) private var palette
  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title).font(Pebble.TypeStyle.sectionHeader)
      .tracking(Pebble.TypeStyle.sectionHeaderTracking)
      .foregroundStyle(palette.textSecondary)
      .accessibilityAddTraits(.isHeader)
  }
}
