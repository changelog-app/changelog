import SwiftUI

struct SlotFace: View {
  let title: String
  let glyph: String
  var stop = false
  var accessory = false
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .body) private var logGlyphSize = Pebble.Size.LogButtonGrid.glyph
  @ScaledMetric(relativeTo: .body) private var stopGlyphSize = Pebble.Size.LogButtonGrid.stopGlyph
  @ScaledMetric(relativeTo: .subheadline) private var accessoryGlyphSize = Pebble.Size.pillGlyph
  private typealias GridSize = Pebble.Size.LogButtonGrid

  var body: some View {
    let logSize =
      stop ? min(stopGlyphSize, GridSize.stopGlyphMax) : min(logGlyphSize, GridSize.glyphMax)
    let size =
      accessory ? min(accessoryGlyphSize, Pebble.Size.pillGlyphMax) : logSize
    let vertical = !accessory && typeSize.isAccessibilitySize
    HStack(spacing: accessory ? 7 : GridSize.glyphGap) {
      Image(glyph).resizable().scaledToFit()
        .frame(width: size, height: size)
        .foregroundStyle(stop ? palette.stopLabel : palette.logButtonGlyph)
        .accessibilityHidden(true)
      Text(title).font(accessory ? Pebble.TypeStyle.pillLabel : Pebble.TypeStyle.logButtonLabel)
        .foregroundStyle(stop ? palette.stopLabel : palette.logButtonLabel)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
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
