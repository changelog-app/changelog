import Core
import SwiftUI

private typealias LogSlotSelection = (@escaping () -> Void) -> Void

enum QuickLogSheet: Identifiable {
  case bottle, pump
  case addAmount(UUID, TimelineEntry)
  case edit(TimelineEntry)
  case settings(focusEstimate: Bool)

  var id: String {
    switch self {
    case .bottle: "bottle"
    case .pump: "pastPump"
    case .addAmount(let target, _): target.uuidString
    case .edit(let entry): "edit-\(entry.id)"
    case .settings: "settings"
    }
  }
}

struct AddNoteAction: ViewModifier {
  let store: QuickLogStore
  @State private var presented = false
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette

  func body(content: Content) -> some View {
    content
      .toolbar {
        if scenePhase == .active {
          ToolbarItem(placement: .topBarTrailing) {
            Button("Add note", systemImage: "square.and.pencil") { presented = true }
              .accessibilityIdentifier("addNote")
              .disabled(store.phase != .ready)
          }
        }
      }
      .sheet(isPresented: $presented) {
        EntryEditor(store: store, creating: .note)
          .presentationBackground(palette.background)
      }
  }
}

struct QuickLogActions: View {
  let store: QuickLogStore
  let showBottle: () -> Void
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
    let face = SlotFace(title: "Bottle", glyph: "glyph-bottle")
    return Button(action: showBottle) { face }
      .buttonStyle(PebbleButtonStyle())
      .modifier(RadialTrigger(slot: .bottle, store: store, face: face))
      .accessibilityLabel("Log bottle")
      .accessibilityIdentifier("logBottle")
  }

  private var diaper: some View {
    let face = SlotFace(title: "Diaper", glyph: "glyph-diaper")
    return LogSlotPopover(slot: .diaper, store: store, face: face) { select in
      ForEach(DiaperKind.allCases, id: \.self) { kind in
        Button(kind.rawValue.capitalized) {
          select { Task { _ = await store.save(.diaper(kind)) } }
        }
      }
    }
    .buttonStyle(PebbleButtonStyle())
    .accessibilityLabel("Log diaper")
    .accessibilityIdentifier("logDiaper")
  }

  private var nursing: some View {
    SessionSlot(kind: .nursing, store: store, showPastPump: showPastPump)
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
  let showPastPump: () -> Void

  @Environment(\.pebbleMode) private var mode
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.radialInteraction) private var radial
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
        let face = SlotFace(title: stopTitle, glyph: glyph, stop: true, accessory: accessory)
        Button {
          save(kind == .nursing ? .nursingStop(startID: open.id) : .pumpStop(startID: open.id))
        } label: {
          face
        }
        .buttonStyle(PebbleButtonStyle(stop: true))
        .modifier(
          RadialTrigger(
            slot: kind == .nursing ? .stopNursing(open.id) : .stopPump(open.id), store: store,
            face: face)
        )
        .accessibilityLabel(stopTitle)
        .accessibilityHint(stopHint)
        .accessibilityIdentifier(kind == .nursing ? "stopNursing" : "stopPumping")
        .accessibilityFocused($stopFocused)
        .task(id: open.id) {
          let isRadial = store.radialMinutes(for: open.id) != nil
          if case .saved(let confirmed) = store.banner, confirmed.id == open.id, !isRadial {
            stopFocused = true
          }
        }
        .transition(.opacity)
      } else {
        let face = SlotFace(title: title, glyph: glyph, accessory: accessory)
        Group {
          if radial != nil {
            LogSlotPopover(slot: kind == .nursing ? .nursing : .pump, store: store, face: face) {
              menuItems(select: $0)
            }
          } else {
            Menu {
              menuItems(select: { $0() })
            } label: {
              face
            }
          }
        }
        .modifier(SessionMenuStyle(outlined: accessory))
        .accessibilityLabel(kind == .nursing ? "Start nursing" : "Pump")
        .accessibilityHint(kind == .nursing ? "" : "Start pumping or log a past pump")
        .accessibilityIdentifier(kind == .nursing ? "logNursing" : "logPump")
        .transition(.opacity)
      }
    }
    .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.9), value: open?.id)
  }

  @ViewBuilder private func menuItems(select: @escaping LogSlotSelection) -> some View {
    if kind == .nursing {
      ForEach(Side.allCases, id: \.self) { side in
        Button(side.rawValue.capitalized) {
          select { save(.nursingStart(side: side)) }
        }
      }
      Button("No side") {
        select { save(.nursingStart(side: nil)) }
      }
    } else {
      Button("Start pumping", systemImage: "play.fill") {
        select { save(.pumpStart) }
      }
      Button("Log a past pump", systemImage: "plus") {
        select(showPastPump)
      }
    }
  }

  private var stopHint: String {
    if kind == .nursing { return "Ends and saves the feed" }
    return store.summary?.openNursing == nil
      ? "Ends and saves the pump" : "Ends and saves the pump. Nursing keeps running."
  }

  private func save(_ kind: CareEvent.Kind) {
    let tapTime = RadialSlot.now
    Task { _ = await store.save(kind, at: tapTime) }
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

private struct LogSlotPopover<Items: View>: View {
  let slot: RadialSlot
  let store: QuickLogStore
  let face: SlotFace
  @ViewBuilder let items: (@escaping LogSlotSelection) -> Items
  @Environment(\.pebblePalette) private var palette
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @State private var presented = false
  @State private var showingEarlier = false
  @State private var selectedAction: (() -> Void)?

  var body: some View {
    Button {
      presented = true
    } label: {
      face
    }
    .modifier(RadialTrigger(slot: slot, store: store, face: face))
    .popover(isPresented: $presented, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: 0) {
        items(select)
        Divider()
        Button("Earlier…") {
          select { showingEarlier = true }
        }
        .accessibilityIdentifier("menuEarlier")
      }
      .buttonStyle(LogSlotMenuItem())
      .foregroundStyle(palette.textPrimary)
      .background(palette.surfaceRaised)
      .frame(idealWidth: 220)
      .presentationCompactAdaptation(.popover)
      .onDisappear {
        let action = selectedAction
        selectedAction = nil
        action?()
      }
    }
    .sheet(isPresented: $showingEarlier) {
      RadialEarlier(slot: slot, choices: slot.choices(store: store, unit: unit), store: store)
    }
  }

  private func select(_ action: @escaping () -> Void) {
    selectedAction = action
    presented = false
  }
}

private struct LogSlotMenuItem: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, 16)
      .frame(minHeight: 44, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(configuration.isPressed ? Color.primary.opacity(0.1) : .clear)
      .contentShape(Rectangle())
  }
}
