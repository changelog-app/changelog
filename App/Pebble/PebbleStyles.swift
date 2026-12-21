import SwiftUI

struct GlyphChip: View {
  let image: Image
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .body) private var chipSize = Pebble.Size.chipToday
  @ScaledMetric(relativeTo: .body) private var glyphSize = Pebble.Size.chipGlyphToday

  var body: some View {
    let size = min(glyphSize, Pebble.Size.chipGlyphTodayMax)
    let chip = min(chipSize, Pebble.Size.chipTodayMax)
    image.resizable().scaledToFit()
      .frame(width: size, height: size)
      .foregroundStyle(palette.chipGlyph)
      .frame(width: chip, height: chip)
      .background(palette.chipFill, in: Circle())
      .accessibilityHidden(true)
  }
}

struct PebbleBackground: View {
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    palette.background
      .overlay {
        if mode == .light && !reduceTransparency && contrast != .increased {
          Image(decorative: "PebbleGrain").resizable(resizingMode: .tile)
        }
      }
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
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  let shape: Surface
  let fill: Color?
  var pressed = false

  var body: some View {
    let surface = shape.fill(fill ?? palette.surfaceRaised)
    switch mode {
    case .light where pressed:
      surface.shadow(color: Pebble.warmShadow.opacity(0.12), radius: 2, y: 2)
    case .light:
      surface
        .shadow(color: Pebble.warmShadow.opacity(0.14), radius: 7, y: 6)
        .shadow(color: Pebble.warmShadow.opacity(0.10), radius: 1, y: 1)
        .overlay { topHighlight(opacity: 0.85) }
    case .dark where pressed:
      surface.shadow(color: .black.opacity(0.35), radius: 2, y: 2)
    case .dark:
      surface
        .shadow(color: .black.opacity(0.45), radius: 9, y: 8)
        .overlay { topHighlight(opacity: 0.07) }
    case .night:
      surface.overlay {
        if let outline = palette.controlOutline {
          shape.strokeBorder(
            outline, lineWidth: contrast == .increased ? 2 : Pebble.Size.nightOutline)
        }
      }
    }
  }

  private func topHighlight(opacity: Double) -> some View {
    shape.strokeBorder(
      LinearGradient(
        colors: [.white.opacity(opacity), .clear], startPoint: .top,
        endPoint: UnitPoint(x: 0.5, y: 0.15)),
      lineWidth: 1)
  }
}

private struct RecessedSurface: View {
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  let radius: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    switch mode {
    case .light:
      shape.fill(
        palette.surfaceRecessed
          .shadow(.inner(color: Pebble.warmShadow.opacity(0.14), radius: 2.5, y: 2))
          .shadow(.inner(color: .white.opacity(0.60), radius: 0, y: -1))
      )
      .overlay {
        if contrast == .increased {
          shape.strokeBorder(palette.separator, lineWidth: Pebble.Size.separator)
        }
      }
    case .dark:
      shape.fill(
        palette.surfaceRecessed.shadow(.inner(color: .black.opacity(0.5), radius: 3, y: 2)))
    case .night:
      shape.fill(palette.surfaceRecessed)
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

struct SheetPrimaryButton: View {
  let title: String
  let id: String
  let enabled: Bool
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button(action: action) {
      Text(title).font(Pebble.TypeStyle.logButtonLabel)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetPrimary.height)
        .foregroundStyle(palette.stopLabel)
    }
    .buttonStyle(PebbleButtonStyle(stop: true))
    .disabled(!enabled)
    .opacity(enabled ? 1 : Pebble.Size.SheetPrimary.disabledOpacity)
    .accessibilityIdentifier(id)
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
            fill: fill, pressed: pressed && !opacityOnly)
        } else if drawsSurface {
          RaisedSurface(
            shape: Capsule(), fill: stop ? palette.stopColors.fill : fill,
            pressed: pressed && !opacityOnly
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
