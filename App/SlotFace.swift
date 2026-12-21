import SwiftUI

struct SlotFace: View {
  let title: String
  let glyph: String
  var stop = false
  var accessory = false
  var heldGlyphFrame: CGRect?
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
    if let heldGlyphFrame {
      Color.clear.overlay {
        glyphView(maxSize: min(heldGlyphFrame.width, heldGlyphFrame.height))
          .position(x: heldGlyphFrame.midX, y: heldGlyphFrame.midY)
      }
    } else {
      labeledFace
    }
  }

  private var labeledFace: some View {
    let vertical = !accessory && typeSize.isAccessibilitySize
    return HStack(spacing: accessory ? 7 : GridSize.glyphGap) {
      glyphView()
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
