import Core
import SwiftUI

/// One number with its unit. The number is a field at all times, so a tap puts the caret in it.
struct GrowthPartField: View {
  @Binding var field: GrowthField
  let part: GrowthField.Part
  let units: GrowthUnits
  let focus: FocusState<GrowthFocus?>.Binding
  let issue: String?

  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .largeTitle) private var numberSize = Pebble.Size.AmountStepper.value
  @ScaledMetric(relativeTo: .title3) private var unitSize = Pebble.Size.AmountStepper.unit

  private var target: GrowthFocus { GrowthFocus(kind: field.kind, part: part) }
  private var focused: Bool { focus.wrappedValue == target }
  private var numberFont: Font { .system(size: numberSize, weight: .bold).monospacedDigit() }

  var body: some View {
    let text = field.text(part, in: units, locale: locale)
    let prompt = field.placeholder(part, in: units, locale: locale)
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text(text.isEmpty ? prompt : text)
        .lineLimit(1)
        .hidden()
        .accessibilityHidden(true)
        .overlay {
          TextField(
            name, text: input,
            prompt: Text(prompt).foregroundStyle(palette.textSecondary)
          )
          .keyboardType(part == .pounds ? .numberPad : .decimalPad)
          .focused(focus, equals: target)
          // Room for the caret after the last digit.
          .padding(.trailing, -4)
          .accessibilityLabel(name)
          .accessibilityHint(issue ?? "")
          .accessibilityIdentifier(identifier)
        }
        .font(numberFont)
        .foregroundStyle(palette.textPrimary)
        .overlay(alignment: .bottom) {
          if focused { palette.runBar.frame(height: 3).accessibilityHidden(true) }
        }
      Text(unit).font(.system(size: unitSize, weight: .semibold))
        .foregroundStyle(palette.textSecondary)
        .fixedSize()
        .accessibilityHidden(true)
    }
    .frame(minWidth: 44, minHeight: Pebble.Size.AmountStepper.stepButton)
    .contentShape(Rectangle())
    .onTapGesture { focus.wrappedValue = target }
  }

  private var input: Binding<String> {
    Binding {
      field.text(part, in: units, locale: locale)
    } set: {
      field.setText($0, part, in: units, locale: locale)
    }
  }

  private var name: String { part.title ?? field.kind.entryTitle }

  private var identifier: String {
    part.title.map { "measurement\($0)" } ?? "measurement\(field.kind.rawValue.capitalized)"
  }

  private var unit: String {
    switch part {
    case .pounds: "lb"
    case .ounces: "oz"
    case .value:
      field.kind == .weight ? units.entryWeightUnit.symbol : units.lengthUnit.symbol
    }
  }
}

/// Pounds beside ounces, or below each other when they don't fit. The fields keep their focus.
struct GrowthPartsLayout: Layout {
  let stacked: Bool
  private let gap: CGFloat = 10

  init(stacked: Bool) { self.stacked = stacked }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    let sizes = sizes(subviews, width)
    guard isRow(sizes, width) else {
      return CGSize(
        width: sizes.map(\.width).max() ?? 0, height: sizes.reduce(0) { $0 + $1.height })
    }
    return CGSize(width: rowWidth(sizes), height: sizes.map(\.height).max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let width = proposal.width ?? bounds.width
    let sizes = sizes(subviews, width)
    let row = isRow(sizes, width)
    var point = CGPoint(x: bounds.midX - rowWidth(sizes) / 2, y: bounds.minY)
    for (subview, size) in zip(subviews, sizes) {
      if !row { point.x = bounds.midX - size.width / 2 }
      subview.place(at: point, proposal: ProposedViewSize(size))
      if row { point.x += size.width + gap } else { point.y += size.height }
    }
  }

  private func sizes(_ subviews: Subviews, _ width: CGFloat) -> [CGSize] {
    subviews.map {
      let size = $0.sizeThatFits(.unspecified)
      return CGSize(width: min(size.width, width), height: size.height)
    }
  }

  private func rowWidth(_ sizes: [CGSize]) -> CGFloat {
    sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, sizes.count - 1))
  }

  private func isRow(_ sizes: [CGSize], _ width: CGFloat) -> Bool {
    !stacked && rowWidth(sizes) <= width
  }
}
