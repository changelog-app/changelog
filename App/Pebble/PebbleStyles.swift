import SwiftUI

struct TodayGlyph: View {
  let image: Image
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .body) private var glyphSize = Pebble.Size.chipGlyphToday

  var body: some View {
    let size = min(glyphSize, Pebble.Size.chipGlyphTodayMax)
    image.resizable().scaledToFit()
      .frame(width: size, height: size)
      .foregroundStyle(palette.logButtonGlyph)
      .accessibilityHidden(true)
  }
}

struct PebbleBackground: View {
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    palette.background
      .ignoresSafeArea()
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

extension View {
  func pebbleRaised(radius: CGFloat, fill: Color? = nil) -> some View {
    background {
      RaisedSurface(
        shape: RoundedRectangle(cornerRadius: radius, style: .continuous), fill: fill)
    }
  }

  func pebbleRecessed(radius: CGFloat) -> some View {
    background { RecessedSurface(radius: radius) }
  }

  func pebbleBanner(verticalPadding: CGFloat = Pebble.Spacing.bannerPaddingVertical) -> some View {
    padding(.leading, Pebble.Spacing.bannerPaddingLeading)
      .padding(.trailing, Pebble.Spacing.bannerPaddingTrailing)
      .padding(.vertical, verticalPadding)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.bannerMinHeight, alignment: .leading)
      .pebbleRaised(radius: Pebble.Radius.banner)
  }
}

private struct RaisedSurface<Surface: InsettableShape>: View {
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  let shape: Surface
  let fill: Color?

  var body: some View {
    shape.fill(fill ?? palette.surfaceRaised).overlay {
      if let outline = palette.controlOutline {
        shape.strokeBorder(
          outline, lineWidth: contrast == .increased ? 2 : Pebble.Size.nightOutline)
      }
    }
  }
}

private struct RecessedSurface: View {
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  let radius: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    shape.fill(palette.surfaceRecessed).overlay {
      if contrast == .increased {
        shape.strokeBorder(palette.separator, lineWidth: Pebble.Size.separator)
      }
    }
  }
}

struct PebbleButtonStyle: ButtonStyle {
  var radius: CGFloat?
  var fill: Color?
  var stop = false
  var drawsSurface = true

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.modifier(
      PebblePressSurface(
        radius: radius, fill: fill, stop: stop, drawsSurface: drawsSurface,
        pressed: configuration.isPressed))
  }
}

struct PebbleDestructiveButtonStyle: ButtonStyle {
  @Environment(\.pebblePalette) private var palette
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline.bold())
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .foregroundStyle(palette.stopColors.label)
      .padding(.horizontal, Pebble.Size.DestructiveButton.sideMargin)
      .padding(.vertical, Pebble.Size.captionGap)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.DestructiveButton.height)
      .modifier(PebblePressSurface(stop: true, pressed: configuration.isPressed))
      .opacity(isEnabled ? 1 : Pebble.Size.disabledOpacity)
  }
}

struct PebblePressSurface: ViewModifier {
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var radius: CGFloat?
  var fill: Color?
  var stop = false
  var drawsSurface = true
  let pressed: Bool

  func body(content: Content) -> some View {
    let opacityOnly = mode.isStill(reduceMotion: reduceMotion)
    content
      .background {
        if drawsSurface, let radius {
          RaisedSurface(
            shape: RoundedRectangle(cornerRadius: radius, style: .continuous),
            fill: fill)
        } else if drawsSurface {
          RaisedSurface(
            shape: Capsule(), fill: stop ? palette.stopColors.fill : fill
          )
          .overlay {
            if stop, let outline = palette.nightStopOutline {
              Capsule().strokeBorder(outline, lineWidth: Pebble.Size.DestructiveButton.nightOutline)
            }
          }
        }
      }
      .contentShape(Rectangle())
      .scaleEffect(pressed && !opacityOnly ? 0.97 : 1)
      .opacity(pressed && opacityOnly ? 0.7 : 1)
      .animation(
        opacityOnly ? .easeOut(duration: 0.12) : .spring(response: 0.4, dampingFraction: 0.85),
        value: pressed)
  }
}
