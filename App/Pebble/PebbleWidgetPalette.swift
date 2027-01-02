import SwiftUI
import WidgetKit

extension PebblePalette {
  /// Clay (#686): Home Screen widgets in full color. Lock Screen, Tinted, Clear and StandBy keep the app's colors.
  static func widget(
    _ scheme: ColorScheme, family: WidgetFamily, mode: WidgetRenderingMode, showsBackground: Bool
  ) -> Self {
    let home = [WidgetFamily.systemSmall, .systemMedium, .systemLarge].contains(family)
    let clay = home && mode == .fullColor && showsBackground
    if scheme == .dark { return clay ? .clayDark : .dark }
    return clay ? .clayLight : .light
  }

  static let clayLight = Self(
    clay: .light,
    face: Color(rgb: 0xFFF3E1),
    key: Color(rgb: 0xF2DAB0),
    edge: Color(rgb: 0x996027),
    chip: Color(rgb: 0xEDC992),
    chipGlyph: Color(rgb: 0x5D2D18),
    dayLine: Color(rgb: 0x926239),
    estimate: Color(rgb: 0x6E6446),
    primary: Color(rgb: 0x2E2418),
    secondary: Color(rgb: 0x58432E),
    glyph: Color(rgb: 0x714418),
    accent: Color(rgb: 0x78320C),
    stopLabel: Color(rgb: 0xFFF3E1))

  /// The approved boards after iOS's shading, at the middle of the face. The content fill covers that shading, so the
  /// design table's "before iOS shading" values would come out darker than what was approved.
  static let clayDark = Self(
    clay: .dark,
    face: Color(rgb: 0x32251F),
    key: Color(rgb: 0x5F402E),
    edge: Color(rgb: 0xDEA573),
    chip: Color(rgb: 0x724C1F),
    chipGlyph: Color(rgb: 0xFFC676),
    dayLine: Color(rgb: 0xCEA076),
    estimate: Color(rgb: 0xB49A70),
    primary: Color(rgb: 0xFFF5E8),
    secondary: Color(rgb: 0xE5D7C6),
    glyph: Color(rgb: 0xFFC676),
    accent: Color(rgb: 0xFFC676),
    stopLabel: Color(rgb: 0x5F301E))

  /// Colors no widget draws come from `app`.
  private init(
    clay app: Self, face: Color, key: Color, edge: Color, chip: Color, chipGlyph: Color,
    dayLine: Color, estimate: Color, primary: Color, secondary: Color, glyph: Color, accent: Color,
    stopLabel: Color
  ) {
    self.init(
      background: app.background, sheetBackground: app.sheetBackground, surfaceRaised: face,
      surfaceRecessed: key, textPrimary: primary, textSecondary: secondary, separator: dayLine,
      timer: accent, runBar: accent, dayLineEstimate: estimate, chipFill: chip,
      chipGlyph: chipGlyph, logButtonFill: key, logButtonLabel: primary, logButtonGlyph: glyph,
      stopFill: accent, stopLabel: stopLabel, destructiveText: app.destructiveText,
      estimateOutline: edge, radialScrim: app.radialScrim,
      radialChipOutline: app.radialChipOutline, tabInactive: app.tabInactive,
      tabSelected: app.tabSelected, tabSelectedFill: app.tabSelectedFill,
      mockGlassBar: app.mockGlassBar, clay: true)
  }
}

extension View {
  /// Every timeline widget's outermost modifier: iOS's container background, and a new entry replaces the old at once.
  func widgetSurface(_ background: some ShapeStyle, entry: some Equatable) -> some View {
    containerBackground(background, for: .widget).unanimated(on: entry)
  }

  /// iOS blurs changed text by default. An Always-On display runs no animations, so that blur would stay (#990).
  /// `Transaction` doesn't work in widgets.
  func unanimated(on value: some Equatable) -> some View {
    contentTransition(.identity).transition(.identity).animation(nil, value: value)
  }

  /// In dark mode iOS shades the container from top to bottom. The same color drawn as content covers that, and goes
  /// away with the container (#686).
  func widgetFace(_ palette: PebblePalette, margins: EdgeInsets) -> some View {
    background {
      if palette.clay {
        palette.surfaceRaised
          .padding(.top, -margins.top - 2).padding(.bottom, -margins.bottom - 2)
          .padding(.leading, -margins.leading - 2).padding(.trailing, -margins.trailing - 2)
      }
    }
  }
}
