import SwiftUI

struct SlotFace: View {
  let title: String
  let glyph: String
  var stop = false
  var accessory = false
  struct HeldLanes {
    let label: ClosedRange<CGFloat>?
    let glyph: ClosedRange<CGFloat>?
  }

  var held: HeldLanes?
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .body) private var logGlyphSize = Pebble.Size.LogButtonGrid.glyph
  @ScaledMetric(relativeTo: .body) private var stopGlyphSize = Pebble.Size.LogButtonGrid.stopGlyph
  @ScaledMetric(relativeTo: .subheadline) private var accessoryGlyphSize = Pebble.Size.pillGlyph
  private typealias GridSize = Pebble.Size.LogButtonGrid

  private var glyphSize: CGFloat {
    let logSize =
      stop ? min(stopGlyphSize, GridSize.stopGlyphMax) : min(logGlyphSize, GridSize.glyphMax)
    return accessory ? min(accessoryGlyphSize, Pebble.Size.pillGlyphMax) : logSize
  }

  private func glyphView(maxSize: CGFloat = .infinity) -> some View {
    let size = min(glyphSize, maxSize)
    return Image(glyph).resizable().scaledToFit()
      .frame(width: size, height: size)
      .foregroundStyle(stop ? palette.stopLabel : palette.logButtonGlyph)
      .accessibilityHidden(true)
  }

  var body: some View {
    if let held {
      GeometryReader { geometry in
        let height = geometry.size.height
        if let lane = held.label {
          let width = lane.upperBound - lane.lowerBound
          ViewThatFits {
            HStack(spacing: glyphGap) {
              glyphView()
              heldLabel.fixedSize()
            }
            .fixedSize()
            heldLabel.fixedSize()
            HeldWrap(width: width, height: height) { heldLabel }
            heldGlyph(width: width, height: height)
          }
          .frame(width: width, height: height)
          .position(x: lane.lowerBound + width / 2, y: geometry.size.height / 2)
        } else if let lane = held.glyph {
          let width = lane.upperBound - lane.lowerBound
          heldGlyph(width: width, height: height)
            .position(x: lane.lowerBound + width / 2, y: geometry.size.height / 2)
        }
      }
    } else {
      labeledFace
    }
  }

  private var glyphGap: CGFloat { accessory ? 7 : GridSize.glyphGap }

  private var label: some View {
    Text(title).font(accessory ? Pebble.TypeStyle.pillLabel : Pebble.TypeStyle.logButtonLabel)
      .foregroundStyle(stop ? palette.stopLabel : palette.logButtonLabel)
      .multilineTextAlignment(.center)
  }

  private var heldLabel: some View {
    label.accessibilityIdentifier("radialHeldLabel")
  }

  private func heldGlyph(width: CGFloat, height: CGFloat) -> some View {
    ZStack { glyphView(maxSize: min(width, height)) }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(title)
      .accessibilityIdentifier("radialHeldGlyphOnly")
  }

  private var labeledFace: some View {
    let vertical = !accessory && typeSize.isAccessibilitySize
    return HStack(spacing: glyphGap) {
      glyphView()
      label.fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(
      maxWidth: .infinity,
      minHeight: accessory ? Pebble.Size.accessoryButtonHeight : (vertical ? 64 : GridSize.height),
      maxHeight: typeSize.isAccessibilitySize ? nil : .infinity,
      alignment: vertical ? .leading : .center
    )
    .contentShape(Rectangle())
  }
}

private struct HeldWrap: Layout {
  let width: CGFloat
  let height: CGFloat

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    guard let label = subviews.first else { return .zero }
    let full = label.sizeThatFits(ProposedViewSize(width: width, height: nil))
    let oneLine = label.sizeThatFits(.unspecified).height
    // Measure without a line limit: overflow must reject the candidate, not truncate.
    return full.height <= 2 * oneLine ? full : CGSize(width: width, height: height + 1)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
      proposal: ProposedViewSize(width: width, height: nil))
  }
}
