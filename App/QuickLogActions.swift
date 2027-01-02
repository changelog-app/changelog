import Core
import SwiftUI
import UIKit

enum QuickLogSheet: Identifiable {
  case picker, estimateDetails
  case log(LogDrawerDraft)
  case edit(EntryEditSession)

  var id: String {
    switch self {
    case .picker: "picker"
    case .estimateDetails: "estimateDetails"
    case .log(let draft): draft.kind.rawValue
    case .edit(let session): "edit-\(session.id)"
    }
  }

  @MainActor static func edit(_ entry: TimelineEntry, in store: QuickLogStore) -> Self {
    .edit(EntryEditSession(store: store, entry: entry))
  }

  /// Asked for again while it is open, a log drawer keeps its draft.
  @MainActor static func log(
    _ kind: LogPicker.Kind, over sheet: Self?, in store: QuickLogStore
  ) -> Self {
    var open: LogDrawerDraft?
    if case .log(let draft) = sheet { open = draft }
    return .log(.opening(kind, over: open, in: store))
  }

  var editing: EntryEditSession? {
    if case .edit(let session) = self { session } else { nil }
  }
}

extension QuickLogStore {
  func canOpen(
    _ requested: LogSheetRequest.Sheet, _ routing: MainScreenRouting, over sheet: QuickLogSheet?
  ) -> Bool {
    guard phase == .ready, !routing.isBusy, routing.page == .today, journal === CareJournal.shared
    else { return false }
    switch sheet {
    case nil, .estimateDetails: return true
    case .log(let draft): return draft.kind == (requested == .pump ? .pump : .bottle)
    default: return false
    }
  }
}

struct QuickLogActions: View {
  let store: QuickLogStore
  let preferences: LogButtonPreferences
  let showEntry: (LogPicker.Kind) -> Void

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
      if !rows.isEmpty { grid(rows) }
    }
  }

  private func grid(_ rows: [[LogButtonKind]]) -> some View {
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

  @ViewBuilder private func button(_ kind: LogButtonKind) -> some View {
    switch kind {
    case .bottle: bottle
    case .diaper: diaper
    case .nursing: nursing
    case .pump: pump
    case .growth: GrowthSlot { showEntry(.growth) }
    }
  }

  private var bottle: some View {
    RadialSlotControl(
      slot: .bottle, store: store, face: SlotFace(title: "Bottle", glyph: "glyph-bottle"),
      label: "Log bottle", id: "logBottle", primary: { showEntry(.bottle) },
      hint: "Opens the bottle drawer")
  }

  private var diaper: some View {
    RadialSlotControl(
      slot: .diaper, store: store, face: SlotFace(title: "Diaper", glyph: "glyph-diaper"),
      label: "Log diaper", id: "logDiaper", primary: { showEntry(.diaper) },
      hint: "Opens the diaper drawer")
  }

  private var nursing: some View {
    RadialSlotControl(
      slot: .nursing, store: store, face: SlotFace(title: "Nursing", glyph: "glyph-nurse"),
      label: "Start nursing", id: "logNursing", primary: { showEntry(.nursing) },
      hint: "Opens the nursing drawer")
  }

  private var pump: some View {
    RadialSlotControl(
      slot: .pump, store: store, face: SlotFace(title: "Pump", glyph: "glyph-pump"),
      label: "Log pump", id: "logPump", primary: { showEntry(.pump) },
      hint: "Opens the pump drawer")
  }
}

/// A measurement needs numbers, so there is no ring: a hold is a tap.
private struct GrowthSlot: View {
  let open: () -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    Button(action: open) {
      SlotFace(title: "Growth", glyph: "ruler", systemGlyph: true)
        .overlay {
          if contrast == .increased {
            Capsule().strokeBorder(palette.estimateOutline(for: contrast), lineWidth: 1.5)
          }
        }
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .hiddenBehindRing()
    .accessibilityLabel("Log growth")
    .accessibilityHint("Opens the growth form")
    .accessibilityIdentifier("logGrowth")
  }
}

struct NursingSwitchButton: View {
  let current: Side?
  let action: (Side) -> Void
  @Environment(\.pebblePalette) private var palette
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
    .padding(.horizontal, Pebble.Spacing.accessoryButtonGap)
    .padding(.vertical, 4)
    .frame(
      maxWidth: .infinity,
      minHeight: Pebble.Size.pillHeight)
  }
}

struct StopNursingSlot: View {
  let store: QuickLogStore
  let id: UUID

  var body: some View {
    RadialSlotControl(
      slot: .stopNursing(id), store: store,
      face: SlotFace(title: "Stop nursing", glyph: "glyph-nurse", stop: true, accessory: true),
      label: "Stop nursing", id: "stopNursing", primary: stop, hint: "Ends and saves the feed",
      focusStop: takesFocus ? id : nil)
  }

  private var takesFocus: Bool {
    guard case .saved(let confirmed) = store.banner else { return false }
    return confirmed.id == id && store.radialMinutes(for: id) == nil
  }

  private func stop() {
    let tapTime = RadialSlot.now
    // As from its ring: only a feed has this button.
    AppReports.shared.tapped(.saveFromRing)
    Task { _ = await store.save(.nursingStop(startID: id), at: tapTime) }
  }
}
