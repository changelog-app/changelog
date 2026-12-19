import SwiftUI

enum NightSetting: String {
  case off, on, automatic  // swiftlint:disable:this identifier_name
}

enum PebbleMode {
  case light, dark, night

  func isStill(reduceMotion: Bool) -> Bool {
    self == .night || reduceMotion
  }
}

extension EnvironmentValues {
  @Entry var pebbleMode: PebbleMode = .light
  @Entry var pebblePalette: PebblePalette = Pebble.palette(for: .light)
}

extension Color {
  fileprivate init(rgb: UInt32, opacity: Double = 1) {
    self.init(
      .sRGB,
      red: Double((rgb >> 16) & 0xFF) / 255,
      green: Double((rgb >> 8) & 0xFF) / 255,
      blue: Double(rgb & 0xFF) / 255,
      opacity: opacity)
  }
}

struct PebblePalette {
  let background: Color
  let sheetBackground: Color
  let sheetTopEdge: Color?
  let nightStopOutline: Color?
  let surfaceRaised: Color
  let surfaceRecessed: Color
  let textPrimary: Color
  let textSecondary: Color
  let separator: Color
  let timer: Color
  let chipFill: Color
  let chipGlyph: Color
  let logButtonFill: Color
  let logButtonLabel: Color
  let logButtonGlyph: Color
  let stopFill: Color
  let stopLabel: Color
  let destructiveText: Color
  let estimateOutline: Color
  let runBar: Color
  let dayLineEstimate: Color
  let tabInactive: Color
  let tabSelected: Color
  let tabSelectedFill: Color
  let mockGlassBar: Color
  let controlOutline: Color?

  var stopColors: (fill: Color, label: Color) { (stopFill, stopLabel) }

  func estimateOutline(for contrast: ColorSchemeContrast) -> Color {
    contrast == .increased ? textSecondary : estimateOutline
  }

  static let light = Self(
    background: Color(rgb: 0xF6EBD9),
    sheetBackground: Color(rgb: 0xF6EBD9),
    sheetTopEdge: nil,
    nightStopOutline: nil,
    surfaceRaised: Color(rgb: 0xFFF8EC),
    surfaceRecessed: Color(rgb: 0xEEDFC6),
    textPrimary: Color(rgb: 0x2E2418),
    textSecondary: Color(rgb: 0x62513C),
    separator: Color(rgb: 0xE0CEAF),
    timer: Color(rgb: 0x643B0D),
    chipFill: Color(rgb: 0xF2DAB0),
    chipGlyph: Color(rgb: 0x6B3F0E),
    logButtonFill: Color(rgb: 0xFFF8EC),
    logButtonLabel: Color(rgb: 0x2E2418),
    logButtonGlyph: Color(rgb: 0x8E5212),
    stopFill: Color(rgb: 0x9A4C1C),
    stopLabel: Color(rgb: 0xFFFFFF),
    destructiveText: Color(rgb: 0x9A4C1C),
    estimateOutline: Color(rgb: 0x957F62),
    runBar: Color(rgb: 0x9A4C1C),
    dayLineEstimate: Color(rgb: 0x887358),
    tabInactive: Color(rgb: 0x62513C),
    tabSelected: Color(rgb: 0x2E2418),
    tabSelectedFill: Color(rgb: 0x2E2418, opacity: 0.08),
    mockGlassBar: Color(rgb: 0xFFFDF9, opacity: 0.72),
    controlOutline: nil)

  static let dark = Self(
    background: Color(rgb: 0x1A150F),
    sheetBackground: Color(rgb: 0x211B14),
    sheetTopEdge: nil,
    nightStopOutline: nil,
    surfaceRaised: Color(rgb: 0x272018),
    surfaceRecessed: Color(rgb: 0x120E09),
    textPrimary: Color(rgb: 0xF5EADB),
    textSecondary: Color(rgb: 0xC2B29C),
    separator: Color(rgb: 0x362D22),
    timer: Color(rgb: 0xF2B565),
    chipFill: Color(rgb: 0x3A2C18),
    chipGlyph: Color(rgb: 0xF2B565),
    logButtonFill: Color(rgb: 0x272018),
    logButtonLabel: Color(rgb: 0xF5EADB),
    logButtonGlyph: Color(rgb: 0xF2B565),
    stopFill: Color(rgb: 0xF2B565),
    stopLabel: Color(rgb: 0x2A1A06),
    destructiveText: Color(rgb: 0xF2B565),
    estimateOutline: Color(rgb: 0x756650),
    runBar: Color(rgb: 0xF2B565),
    dayLineEstimate: Color(rgb: 0x897860),
    tabInactive: Color(rgb: 0xC2B29C),
    tabSelected: Color(rgb: 0xF5EADB),
    tabSelectedFill: Color(rgb: 0xFFF0DC, opacity: 0.10),
    mockGlassBar: Color(rgb: 0x2C282E, opacity: 0.62),
    controlOutline: nil)

  static let night = Self(
    background: Color(rgb: 0x000000),
    sheetBackground: Color(rgb: 0x000000),
    sheetTopEdge: Color(rgb: 0x7F5227),
    nightStopOutline: Color(rgb: 0xF0AC68),
    surfaceRaised: Color(rgb: 0x000000),
    surfaceRecessed: Color(rgb: 0x140D06),
    textPrimary: Color(rgb: 0xE8A15E),
    textSecondary: Color(rgb: 0xB47C45),
    separator: Color(rgb: 0x26190C),
    timer: Color(rgb: 0xF0AC68),
    chipFill: Color(rgb: 0x1F1409),
    chipGlyph: Color(rgb: 0xE8A15E),
    logButtonFill: Color(rgb: 0x000000),
    logButtonLabel: Color(rgb: 0xE8A15E),
    logButtonGlyph: Color(rgb: 0xE8A15E),
    stopFill: Color(rgb: 0x2C1B0B),
    stopLabel: Color(rgb: 0xF0AC68),
    destructiveText: Color(rgb: 0xF0AC68),
    estimateOutline: Color(rgb: 0x7C5634),
    runBar: Color(rgb: 0xF0AC68),
    dayLineEstimate: Color(rgb: 0x8A6A48),
    tabInactive: Color(rgb: 0xA87244),
    tabSelected: Color(rgb: 0xE8A15E),
    tabSelectedFill: Color(rgb: 0xE8A15E, opacity: 0.10),
    mockGlassBar: Color(rgb: 0x100A05, opacity: 0.92),
    controlOutline: Color(rgb: 0x7F5227))
}

enum Pebble {
  static func palette(for mode: PebbleMode) -> PebblePalette {
    switch mode {
    case .light: .light
    case .dark: .dark
    case .night: .night
    }
  }

  static let warmShadow = Color(rgb: 0x5A3C28)

  enum Radius {
    static let card: CGFloat = 34
    static let tray: CGFloat = 34
    static let runningRowTimeline: CGFloat = 30
    static let estimateBox: CGFloat = 22
    static let banner: CGFloat = 22
  }

  enum Spacing {
    static let screenMargin: CGFloat = 16
    static let sectionGapToday: CGFloat = 12
    static let sectionGapTimeline: CGFloat = 10
    static let cardPaddingTop: CGFloat = 16
    static let cardPaddingHorizontal: CGFloat = 18
    static let cardPaddingBottom: CGFloat = 14
    static let cardHeaderGap: CGFloat = 12
    static let timerTopGap: CGFloat = 6
    static let cardFooterTopGap: CGFloat = 8
    static let trayPaddingVertical: CGFloat = 6
    static let rowPaddingHorizontal: CGFloat = 16
    static let rowChipToText: CGFloat = 14
    static let separatorLeadingInset: CGFloat = 70
    static let estimatePaddingVertical: CGFloat = 12
    static let estimatePaddingHorizontal: CGFloat = 16
    static let estimateIconGap: CGFloat = 12
    static let logButtonGap: CGFloat = 12
    static let logButtonsAboveTabBar: CGFloat = 24
    static let bannerPaddingLeading: CGFloat = 16
    static let bannerPaddingTrailing: CGFloat = 10
    static let bannerPaddingVertical: CGFloat = 8
    static let bannerAboveButtons: CGFloat = 16
    static let accessoryInnerPadding: CGFloat = 7
    static let accessoryButtonGap: CGFloat = 8
    static let sectionHeaderTop: CGFloat = 10
    static let sectionHeaderLeading: CGFloat = 18
    static let sectionHeaderBottom: CGFloat = 2
  }

  enum Size {
    static let minTapTarget: CGFloat = 44
    static let chipToday: CGFloat = 40
    static let chipTodayMax: CGFloat = 64
    static let chipTimeline: CGFloat = 34
    static let chipGlyphToday: CGFloat = 21
    static let chipGlyphTodayMax: CGFloat = 34
    static let chipGlyphTimeline: CGFloat = 18
  }
}

extension Pebble {
  struct DayLine {
    let width, height: CGFloat
    let feedChip, diaperChip: CGFloat
    let lift, labelHeight: CGFloat

    var silhouette: Bool { feedChip < 15 }

    static let small = DayLine(
      width: 132, height: 40, feedChip: 14, diaperChip: 13, lift: 3, labelHeight: 0)
    static let medium = DayLine(
      width: 318, height: 54, feedChip: 18, diaperChip: 16, lift: 4, labelHeight: 13)
    static let large = DayLine(
      width: 294, height: 104, feedChip: 22, diaperChip: 20, lift: 6, labelHeight: 13)

    static let nightBandFrom = 20, nightBandTo = 6
    static let nightBandRadius: CGFloat = 5
    static let nightBandOpacityLight = 0.55, nightBandOpacityDark = 0.7
    static let pastWidth: CGFloat = 2, futureWidth: CGFloat = 1.2
    static let futureDash: [CGFloat] = [2, 3]
    static let futureOpacity = 0.8
    static let tickHeight: CGFloat = 5, tickWidth: CGFloat = 1.1
    static let tickOpacityPast = 0.4, tickOpacityFuture = 0.2
    static let stemWidth: CGFloat = 1.4
    static let chipRing: CGFloat = 1.5
    static let chipGlyphRatio: CGFloat = 0.62
    static let clusterCountRatio: CGFloat = 0.56
    static let runBarRatio: CGFloat = 0.3, runBarMin: CGFloat = 4
    static let nowDotRatio: CGFloat = 0.18, nowDotMin: CGFloat = 3
    static let estimateMarkerInset: CGFloat = 1.5
    static let estimateDash: [CGFloat] = [2.6, 2]
    static let labelEveryHours = 3
    static let labelNowClearance: TimeInterval = 50 * 60
  }

  struct HeadChip {
    let small: CGFloat = 28
    let medium: CGFloat = 32
    let large: CGFloat = 40
  }

  struct Hero {
    let small: CGFloat = 28
    let medium: CGFloat = 24
    let large: CGFloat = 26
    let unitScale: CGFloat = 0.5
    let unitSpaceEm: CGFloat = 0.5
  }

  struct Counter {
    let chip: CGFloat = 26
    let gap: CGFloat = 7
    let columnGap: CGFloat = 4
    let number: CGFloat = 19
  }

  enum Widget {
    static let tight: CGFloat = 3
    static let chipGap: CGFloat = 10
    static let flexMinSmallMedium: CGFloat = 8, flexMinLarge: CGFloat = 12
    static let groupGap: CGFloat = 16
    static let trayGap: CGFloat = 8
    static let buttonGap: CGFloat = 8
    static let headChip = HeadChip()
    static let hero = Hero()
    static let largeTray: (radius: CGFloat, padding: EdgeInsets) = (
      20, EdgeInsets(top: 11, leading: 12, bottom: 10, trailing: 12)
    )
    static let counter = Counter()
    static let dynamicTypeCap: DynamicTypeSize = .xxLarge
  }
}

extension Pebble.Size {
  enum LogButtonGrid {
    static let height: CGFloat = 60
    static let columnGap: CGFloat = 12
    static let rowGap: CGFloat = 12
    static let glyph: CGFloat = 26
    static let glyphMax: CGFloat = 44
    static let glyphGap: CGFloat = 10
    static let stopGlyph: CGFloat = 24
    static let stopGlyphMax: CGFloat = 40
    static let aboveTabBar: CGFloat = 24
  }

  static let runningCardGap: CGFloat = 12

  enum TimelineSwitchInRow {
    static let height: CGFloat = 44
    static let leadingInset: CGFloat = 46
  }

  enum AmountStepper {
    static let height: CGFloat = 84
    static let radius: CGFloat = 34
    static let padding: CGFloat = 14
    static let stepButton: CGFloat = 56
    static let value: CGFloat = 44
    static let unit: CGFloat = 20
    static let empty: CGFloat = 26
  }

  enum AmountChip {
    static let height: CGFloat = 44
    static let gap: CGFloat = 10
    static let suggestionWidthFactor: CGFloat = 1.8
    static let selectedStroke: CGFloat = 1.5
  }

  enum MilkToggle {
    static let height: CGFloat = 56
    static let padding: CGFloat = 4
    static let gap: CGFloat = 4
    static let check: CGFloat = 18
  }

  enum UnitToggle {
    static let visualHeight: CGFloat = 36
    static let hitHeight: CGFloat = 44
    static let padding: CGFloat = 3
    static let minOptionWidth: CGFloat = 54
  }

  enum SheetRow {
    static let minHeight: CGFloat = 68
    static let radius: CGFloat = 30
    static let stepButton: CGFloat = 44
  }

  enum SheetPrimary {
    static let height: CGFloat = 60
    static let aboveSafeArea: CGFloat = 40
    static let disabledOpacity = 0.42
  }

  enum SheetSecondary { static let height: CGFloat = 48 }
  enum SheetNote { static let radius: CGFloat = 26 }
  static let pillHeight: CGFloat = 44
  static let pillPaddingHorizontal: CGFloat = 16
  static let pillGlyph: CGFloat = 17
  static let pillGlyphMax: CGFloat = 28
  static let rowMinHeightToday: CGFloat = 68
  static let rowMinHeightTimeline: CGFloat = 52
  static let runningRowMinHeightTimeline: CGFloat = 68
  static let bannerMinHeight: CGFloat = 56
  static let bottomAccessoryHeight: CGFloat = 60
  static let accessoryButtonHeight: CGFloat = 46
  static let navButton: CGFloat = 44
  static let estimateDash: [CGFloat] = [5, 4]
  static let estimateStroke: CGFloat = 1.5
  static let nightOutline: CGFloat = 1.5
  static let separator: CGFloat = 1
}

extension Pebble {
  enum TypeStyle {
    static let screenTitle = Font.largeTitle.bold()
    static let timerBaseSize: CGFloat = 54
    static let timerMaxSize: CGFloat = 76

    static func timerValue(size: CGFloat) -> Font {
      .system(size: min(size, timerMaxSize), weight: .bold, design: .rounded).monospacedDigit()
    }

    static func timerUnit(size: CGFloat) -> Font {
      .system(size: min(size, timerMaxSize) * 0.42, weight: .bold, design: .rounded)
    }

    static let timerElapsedLabel = Font.body.weight(.medium)
    static let timelineElapsed = Font.title2.bold().monospacedDigit()
    static let cardTitle = Font.headline
    static let rowTitle = Font.headline
    static let rowTitleTimeline = Font.callout.weight(.semibold)
    static let rowSubtitle = Font.subheadline.weight(.medium)
    static let rowSubtitleTimeline = Font.footnote.weight(.medium)
    static let rowTrailingTime = Font.subheadline.weight(.semibold).monospacedDigit()
    static let sectionHeader = Font.caption.weight(.semibold)
    static let sectionHeaderTracking: CGFloat = 0.6
    static let meta = Font.subheadline.weight(.medium)
    static let estimate = Font.callout.weight(.medium)
    static let estimateFootnote = Font.footnote
    static let logButtonLabel = Font.headline
    static let stopLabel = Font.callout.weight(.semibold)
    static let pillLabel = Font.subheadline.weight(.semibold)
    static let bannerTitle = Font.subheadline.weight(.semibold)
    static let bannerSubtitle = Font.footnote.weight(.medium)
  }
}
