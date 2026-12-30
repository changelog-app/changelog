import Core
import SwiftUI

/// One number of a measurement with its unit.
struct GrowthPartField: View {
  @Binding var field: GrowthField
  let part: GrowthField.Part
  let units: GrowthUnits
  let focus: FocusState<GrowthFocus?>.Binding
  let issue: String?

  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    SheetNumberField(
      name: part.title ?? field.kind.entryTitle, text: input,
      prompt: field.placeholder(part, in: units, locale: locale), unit: unit,
      color: palette.textPrimary, keyboard: part == .pounds ? .numberPad : .decimalPad,
      focus: focus, target: GrowthFocus(kind: field.kind, part: part), issue: issue,
      identifier: identifier)
  }

  private var input: Binding<String> {
    Binding {
      field.text(part, in: units, locale: locale)
    } set: {
      field.setText($0, part, in: units, locale: locale)
    }
  }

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
