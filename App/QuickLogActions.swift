import Core
import SwiftUI

enum QuickLogSheet: Identifiable {
  case picker, bottle, pastPump
  case entry(LogPicker.Kind)
  case addAmount(UUID, TimelineEntry)
  case settings(focusEstimate: Bool)

  var id: String {
    switch self {
    case .picker: "picker"
    case .bottle: "bottle"
    case .pastPump: "pastPump"
    case .entry(let kind): kind.rawValue
    case .addAmount(let target, _): target.uuidString
    case .settings: "settings"
    }
  }
}

struct QuickLogActions: View {
  let store: QuickLogStore
  let showEntry: (LogPicker.Kind) -> Void
  let showPastPump: () -> Void

  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias GridSize = Pebble.Size.LogButtonGrid

  var body: some View {
    if typeSize.isAccessibilitySize {
      VStack(spacing: GridSize.rowGap) {
        bottle
        diaper
        if store.summary?.openNursing == nil { nursing }
        if store.summary?.openPump == nil { pump }
      }
    } else {
      Grid(horizontalSpacing: GridSize.columnGap, verticalSpacing: GridSize.rowGap) {
        GridRow {
          bottle
          diaper
        }
        GridRow {
          nursing
          pump
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var bottle: some View {
    Button {
      showEntry(.bottle)
    } label: {
      SlotFace(title: "Bottle", glyph: "glyph-bottle")
    }
    .buttonStyle(PebbleButtonStyle())
    .accessibilityLabel("Log bottle")
    .accessibilityIdentifier("logBottle")
  }

  private var diaper: some View {
    Menu {
      ForEach(DiaperKind.allCases, id: \.self) { kind in
        Button(kind.rawValue.capitalized) { Task { _ = await store.save(.diaper(kind)) } }
      }
      Divider()
      EarlierMenuButton { showEntry(.diaper) }
    } label: {
      SlotFace(title: "Diaper", glyph: "glyph-diaper")
    }
    .menuOrder(.fixed)
    .buttonStyle(PebbleButtonStyle())
    .accessibilityLabel("Log diaper")
    .accessibilityIdentifier("logDiaper")
  }

  private var nursing: some View {
    SessionSlot(
      kind: .nursing, store: store, showEarlier: { showEntry(.nursing) }, showPastPump: showPastPump
    )
  }

  private var pump: some View {
    SessionSlot(kind: .pump, store: store, showPastPump: showPastPump)
  }
}

struct NursingSwitchButton: View {
  let current: Side?
  var fillsWidth = false
  let action: (Side) -> Void
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var glyphSize = Pebble.Size.pillGlyph

  var body: some View {
    let sideAction = FeedText.sideAction(current: current?.rawValue)
    switch sideAction {
    case .switchLeft, .switchRight:
      let destination: Side = sideAction == .switchLeft ? .left : .right
      Button {
        action(destination)
      } label: {
        face(Text("Switch to \(destination.rawValue)"))
      }
      .buttonStyle(PebbleButtonStyle())
      .accessibilityIdentifier("switchSide")
    case .set:
      Menu {
        Button("Left") { action(.left) }
        Button("Right") { action(.right) }
      } label: {
        face(Text("Set side"))
      }
      .buttonStyle(PebbleButtonStyle())
      .accessibilityIdentifier("switchSide")
    }
  }

  private func face(_ title: Text) -> some View {
    HStack(spacing: 7) {
      Image(systemName: "arrow.left.arrow.right")
        .font(.system(size: min(glyphSize, Pebble.Size.pillGlyphMax)))
        .accessibilityHidden(true)
      title.font(Pebble.TypeStyle.pillLabel)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
    .padding(.vertical, 4)
    .frame(
      maxWidth: fillsWidth || typeSize.isAccessibilitySize ? .infinity : nil,
      minHeight: fillsWidth ? Pebble.Size.TimelineSwitchInRow.height : Pebble.Size.pillHeight)
  }
}

struct SessionSlot: View {
  enum Kind { case nursing, pump }
  let kind: Kind
  let store: QuickLogStore
  var accessory = false
  var showEarlier: (() -> Void)? = nil
  let showPastPump: () -> Void

  @Environment(\.pebbleMode) private var mode
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AccessibilityFocusState private var stopFocused: Bool

  private var open: CareEvent? {
    kind == .nursing ? store.summary?.openNursing : store.summary?.openPump
  }
  private var glyph: String { kind == .nursing ? "glyph-nurse" : "glyph-pump" }
  private var title: String { kind == .nursing ? "Nursing" : "Pump" }
  private var stopTitle: String { kind == .nursing ? "Stop nursing" : "Stop pumping" }

  var body: some View {
    let still = mode.isStill(reduceMotion: reduceMotion)
    Group {
      if let open {
        Button {
          save(kind == .nursing ? .nursingStop(startID: open.id) : .pumpStop(startID: open.id))
        } label: {
          SlotFace(title: stopTitle, glyph: glyph, stop: true, accessory: accessory)
        }
        .buttonStyle(PebbleButtonStyle(stop: true))
        .accessibilityLabel(stopTitle)
        .accessibilityHint(stopHint)
        .accessibilityIdentifier(kind == .nursing ? "stopNursing" : "stopPumping")
        .accessibilityFocused($stopFocused)
        .task(id: open.id) {
          if case .saved(let confirmed) = store.banner, confirmed.id == open.id {
            stopFocused = true
          }
        }
        .transition(.opacity)
      } else {
        Menu {
          if kind == .nursing {
            ForEach(Side.allCases, id: \.self) { side in
              Button(side.rawValue.capitalized) { save(.nursingStart(side: side)) }
            }
            Button("No side") { save(.nursingStart(side: nil)) }
            if let showEarlier {
              Divider()
              EarlierMenuButton(action: showEarlier)
            }
          } else {
            Button("Start pumping", systemImage: "play.fill") { save(.pumpStart) }
            Button("Log a past pump", systemImage: "plus", action: showPastPump)
          }
        } label: {
          SlotFace(title: title, glyph: glyph, accessory: accessory)
        }
        .menuOrder(kind == .nursing && showEarlier != nil ? .fixed : .automatic)
        .modifier(SessionMenuStyle(outlined: accessory))
        .accessibilityLabel(kind == .nursing ? "Start nursing" : "Pump")
        .accessibilityHint(kind == .nursing ? "" : "Start pumping or log a past pump")
        .accessibilityIdentifier(kind == .nursing ? "logNursing" : "logPump")
        .transition(.opacity)
      }
    }
    .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.9), value: open?.id)
  }

  private var stopHint: String {
    if kind == .nursing { return "Ends and saves the feed" }
    return store.summary?.openNursing == nil
      ? "Ends and saves the pump" : "Ends and saves the pump. Nursing keeps running."
  }

  private func save(_ kind: CareEvent.Kind) {
    let tapTime = Date()
    Task { _ = await store.save(kind, at: tapTime) }
  }
}

private struct EarlierMenuButton: View {
  let action: () -> Void

  var body: some View {
    Button("Earlier…", systemImage: "clock.arrow.circlepath", action: action)
      .accessibilityIdentifier("menuEarlier")
  }
}

private struct SessionMenuStyle: ViewModifier {
  let outlined: Bool
  @Environment(\.pebblePalette) private var palette

  func body(content: Content) -> some View {
    if outlined {
      content
        .buttonStyle(.plain)
        .overlay { Capsule().strokeBorder(palette.estimateOutline, lineWidth: 1.5) }
    } else {
      content.buttonStyle(PebbleButtonStyle())
    }
  }
}

private struct SlotFace: View {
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
