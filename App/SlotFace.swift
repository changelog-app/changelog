import SwiftUI

struct SlotFace: View {
  let title: String
  let glyph: String
  var systemGlyph = false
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
  @State private var singleLine: CGSize?
  @State private var wrapped: CGSize?
  private typealias GridSize = Pebble.Size.LogButtonGrid

  private var glyphSize: CGFloat {
    let logSize =
      stop ? min(stopGlyphSize, GridSize.stopGlyphMax) : min(logGlyphSize, GridSize.glyphMax)
    return accessory ? min(accessoryGlyphSize, Pebble.Size.pillGlyphMax) : logSize
  }

  private func glyphView(maxSize: CGFloat = .infinity) -> some View {
    let size = min(glyphSize, maxSize)
    let image = systemGlyph ? Image(systemName: glyph) : Image(glyph)
    return image.resizable().scaledToFit()
      .frame(width: size, height: size)
      .foregroundStyle(stop ? palette.stopLabel : palette.logButtonGlyph)
      .accessibilityHidden(true)
  }

  var body: some View {
    if let held {
      GeometryReader { geometry in
        let height = geometry.size.height
        if let lane = held.label ?? held.glyph {
          let width = lane.upperBound - lane.lowerBound
          Color.clear
            .frame(width: width, height: height)
            .overlay {
              if held.label != nil {
                heldContent(width: width, height: height)
              } else {
                heldGlyph(width: width, height: height)
              }
            }
            .padding(.leading, lane.lowerBound)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    } else {
      labeledFace
    }
  }

  private func heldContent(width: CGFloat, height: CGFloat) -> some View {
    let wrappedTitle = title.split(maxSplits: 1, whereSeparator: \.isWhitespace)
      .joined(separator: "\n")
    // Measure both text layouts without exposing either probe as held content.
    return ZStack {
      label.fixedSize()
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          singleLine = $0
        }
      faceLabel(wrappedTitle).fixedSize()
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          wrapped = $0
        }
    }
    .hidden()
    .accessibilityHidden(true)
    .frame(width: width, height: height)
    .overlay {
      if let singleLine, singleLine.height <= height, singleLine.width <= width {
        HStack(spacing: glyphGap) {
          if singleLine.width + glyphGap + glyphSize <= width, glyphSize <= height {
            glyphView()
          }
          heldLabel.fixedSize()
        }
        .fixedSize()
      } else if let wrapped, wrapped.width <= width, wrapped.height <= height {
        faceLabel(wrappedTitle).fixedSize()
          .accessibilityLabel(title)
          .accessibilityIdentifier("radialHeldLabel")
      } else {
        heldGlyph(width: width, height: height)
      }
    }
  }

  private var glyphGap: CGFloat { accessory ? 7 : GridSize.glyphGap }

  private var label: some View { faceLabel(title) }

  private func faceLabel(_ text: String) -> some View {
    Text(text).font(accessory ? Pebble.TypeStyle.pillLabel : Pebble.TypeStyle.logButtonLabel)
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
      #if DEBUG && targetEnvironment(simulator)
        .overlay {
          if QAHooks.enabled {
            GeometryReader { geometry in
              let frame = geometry.frame(in: .global)
              let bounds = [frame.minX, frame.minY, frame.width, frame.height]
              Text("Held glyph bounds")
              .font(.system(size: 1)).foregroundStyle(.clear)
              .accessibilityIdentifier("qaRadialGlyphBounds")
              .accessibilityValue(bounds.map { String(Double($0)) }.joined(separator: ","))
            }
          }
        }
      #endif
  }

  private var labeledFace: some View {
    let layout =
      accessory ? AnyLayout(HStackLayout(spacing: glyphGap)) : AnyLayout(VStackLayout(spacing: 2))
    return layout {
      glyphView()
      label.fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(
      maxWidth: .infinity,
      minHeight: accessory ? Pebble.Size.accessoryButtonHeight : GridSize.height,
      maxHeight: typeSize.isAccessibilitySize ? nil : .infinity
    )
    .contentShape(Rectangle())
  }
}
