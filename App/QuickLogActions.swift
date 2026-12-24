import Core
import SwiftUI
import UIKit

enum QuickLogSheet: Identifiable {
  case picker, bottle, pastPump
  case entry(LogPicker.Kind)
  case addAmount(UUID, TimelineEntry)
  case edit(TimelineEntry)
  case settings(focusEstimate: Bool)

  var id: String {
    switch self {
    case .picker: "picker"
    case .bottle: "bottle"
    case .pastPump: "pastPump"
    case .entry(let kind): kind.rawValue
    case .addAmount(let target, _): target.uuidString
    case .edit(let entry): "edit-\(entry.id)"
    case .settings: "settings"
    }
  }
}

extension QuickLogStore {
  func canOpenBottleSheet(_ account: AccountHolder, _ sheet: QuickLogSheet?) -> Bool {
    guard phase == .ready, account.service?.isErasing != true,
      !timelinePastPumpPresented, confirmedPumpStop == nil, journal === CareJournal.shared
    else { return false }
    switch sheet {
    case nil, .bottle: return true
    default: return false
    }
  }
}

struct QuickLogActions: View {
  let store: QuickLogStore
  let preferences: LogButtonPreferences
  let showEntry: (LogPicker.Kind) -> Void
  let showPastPump: () -> Void

  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias GridSize = Pebble.Size.LogButtonGrid

  var body: some View {
    let running = LogDrawerSettings.running(in: store.summary)
    if typeSize.isAccessibilitySize {
      let visible = preferences.shown.filter { !running.contains($0) }
      if !visible.isEmpty {
        VStack(spacing: GridSize.rowGap) {
          ForEach(visible, id: \.self, content: button)
        }
        .padding(8)
        .pebbleRecessed(radius: 26)
      }
    } else {
      let rows = preferences.rows(running: running)
      Grid(horizontalSpacing: GridSize.columnGap, verticalSpacing: GridSize.rowGap) {
        ForEach(rows, id: \.self) { row in
          GridRow {
            ForEach(row, id: \.self) {
              button($0).gridCellColumns(rows.count > 1 && row.count == 1 ? 2 : 1)
            }
          }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .padding(8)
      .pebbleRecessed(radius: 26)
    }
  }

  @ViewBuilder private func button(_ kind: LogButtonKind) -> some View {
    switch kind {
    case .bottle: bottle
    case .diaper: diaper
    case .nursing: nursing
    case .pump: pump
    }
  }

  private var bottle: some View {
    RadialSlotControl(
      slot: .bottle, store: store, face: SlotFace(title: "Bottle", glyph: "glyph-bottle"),
      label: "Log bottle", id: "logBottle", primary: .action { showEntry(.bottle) })
  }

  private var diaper: some View {
    let face = SlotFace(title: "Diaper", glyph: "glyph-diaper")
    let actions: [UIMenuElement] = DiaperKind.allCases.map { kind in
      UIAction(title: kind.rawValue.capitalized) { _ in
        Task { _ = await store.save(.diaper(kind)) }
      }
    }
    return RadialSlotControl(
      slot: .diaper, store: store, face: face, label: "Log diaper", id: "logDiaper",
      primary: .menu(UIMenu(children: actions + [earlierMenu { showEntry(.diaper) }])))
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
  let action: (Side) -> Void
  @Environment(\.pebblePalette) private var palette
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
      .buttonStyle(PebbleButtonStyle(drawsSurface: false))
      .accessibilityIdentifier("switchSide")
    case .set:
      Menu {
        Button("Left") { action(.left) }
        Button("Right") { action(.right) }
      } label: {
        face(Text("Set side"))
      }
      .buttonStyle(PebbleButtonStyle(drawsSurface: false))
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
    .foregroundStyle(palette.logButtonGlyph)
    .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
    .padding(.vertical, 4)
    .frame(
      maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
      minHeight: Pebble.Size.pillHeight)
  }
}

struct SessionSlot: View {
  enum Kind { case nursing, pump }
  let kind: Kind
  let store: QuickLogStore
  var accessory = false
  var showEarlier: (() -> Void)?
  let showPastPump: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @Environment(\.ownsStopFocus) private var ownsStopFocus

  private var open: CareEvent? {
    kind == .nursing ? store.summary?.openNursing : store.summary?.openPump
  }
  private var glyph: String { kind == .nursing ? "glyph-nurse" : "glyph-pump" }
  private var title: String { kind == .nursing ? "Nursing" : "Pump" }
  private var stopTitle: String { kind == .nursing ? "Stop nursing" : "Stop pumping" }

  var body: some View {
    let still = reduceMotion || voiceOver || switchControl
    Group {
      if let open {
        let face = SlotFace(title: stopTitle, glyph: glyph, stop: true, accessory: accessory)
        RadialSlotControl(
          slot: kind == .nursing ? .stopNursing(open.id) : .stopPump(open.id), store: store,
          face: face, label: stopTitle, id: kind == .nursing ? "stopNursing" : "stopPumping",
          primary: .action {
            save(kind == .nursing ? .nursingStop(startID: open.id) : .pumpStop(startID: open.id))
          }, hint: stopHint, focusStop: focusStop(for: open.id) ? open.id : nil
        )
        .transition(.opacity)
      } else {
        let face = SlotFace(title: title, glyph: glyph, accessory: accessory)
        RadialSlotControl(
          slot: kind == .nursing ? .nursing : .pump, store: store, face: face,
          label: kind == .nursing ? "Start nursing" : "Pump",
          id: kind == .nursing ? "logNursing" : "logPump", primary: .menu(nativeMenu),
          hint: kind == .pump ? "Start pumping or log a past pump" : nil
        )
        .transition(.opacity)
      }
    }
    .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.9), value: open?.id)
  }

  private func focusStop(for id: UUID) -> Bool {
    guard ownsStopFocus, case .saved(let confirmed) = store.banner else { return false }
    return confirmed.id == id && store.radialMinutes(for: id) == nil
  }

  private var nativeMenu: UIMenu {
    if kind == .nursing {
      var actions: [UIMenuElement] = Side.allCases.map { side in
        UIAction(title: side.rawValue.capitalized) { _ in save(.nursingStart(side: side)) }
      }
      actions.append(UIAction(title: "No side") { _ in save(.nursingStart(side: nil)) })
      if let showEarlier { actions.append(earlierMenu(action: showEarlier)) }
      return UIMenu(children: actions)
    }
    return UIMenu(children: [
      UIAction(title: "Start pumping", image: UIImage(systemName: "play.fill")) { _ in
        save(.pumpStart)
      },
      UIAction(title: "Log a past pump", image: UIImage(systemName: "plus")) { _ in showPastPump()
      },
    ])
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

@MainActor private func earlierMenu(action: @escaping () -> Void) -> UIMenu {
  UIMenu(
    options: .displayInline,
    children: [
      UIAction(
        title: "Earlier…", image: UIImage(systemName: "clock.arrow.circlepath"),
        identifier: UIAction.Identifier(rawValue: "menuEarlier")
      ) { _ in action() }
    ])
}
