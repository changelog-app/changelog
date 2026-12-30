import Core
import SwiftUI
import UIKit

enum QuickLogSheet: Identifiable {
  case picker, bottle, estimateDetails
  case entry(LogPicker.Kind)
  case edit(EntryEditSession)
  case settings(focusEstimate: Bool)

  var id: String {
    switch self {
    case .picker: "picker"
    case .bottle: "bottle"
    case .estimateDetails: "estimateDetails"
    case .entry(let kind): kind.rawValue
    case .edit(let session): "edit-\(session.id)"
    case .settings: "settings"
    }
  }

  @MainActor static func edit(_ entry: TimelineEntry, in store: QuickLogStore) -> Self {
    .edit(EntryEditSession(store: store, entry: entry))
  }

  var editing: EntryEditSession? {
    if case .edit(let session) = self { session } else { nil }
  }
}

extension QuickLogStore {
  func canOpen(
    _ requested: LogSheetRequest.Sheet, _ account: AccountHolder, over sheet: QuickLogSheet?
  ) -> Bool {
    guard phase == .ready, account.service?.isErasing != true, journal === CareJournal.shared
    else { return false }
    switch sheet {
    case nil, .estimateDetails: return true
    case .bottle: return requested == .bottle
    case .entry(.pump): return requested == .pump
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

  @ViewBuilder private var nursing: some View {
    if typeSize.isAccessibilitySize {
      NursingSlot(store: store) { showEntry(.nursing) }
    } else {
      GridNursingSlot(store: store) { showEntry(.nursing) }
    }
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

struct NursingSlot: View {
  let store: QuickLogStore
  var accessory = false
  let open: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @Environment(\.ownsStopFocus) private var ownsStopFocus

  var body: some View {
    let still = reduceMotion || voiceOver || switchControl
    let running = store.summary?.openNursing
    Group {
      if let running {
        let face = SlotFace(
          title: "Stop nursing", glyph: "glyph-nurse", stop: true, accessory: accessory)
        RadialSlotControl(
          slot: .stopNursing(running.id), store: store, face: face, label: "Stop nursing",
          id: "stopNursing", primary: { stop(running.id) },
          hint: "Ends and saves the feed",
          focusStop: focusStop(for: running.id) ? running.id : nil
        )
        .transition(.opacity)
      } else {
        RadialSlotControl(
          slot: .nursing, store: store,
          face: SlotFace(title: "Nursing", glyph: "glyph-nurse", accessory: accessory),
          label: "Start nursing", id: "logNursing", primary: open,
          hint: "Opens the nursing drawer"
        )
        .transition(.opacity)
      }
    }
    .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.9), value: running?.id)
  }

  private func focusStop(for id: UUID) -> Bool {
    guard ownsStopFocus, case .saved(let confirmed) = store.banner else { return false }
    return confirmed.id == id && store.radialMinutes(for: id) == nil
  }

  private func stop(_ id: UUID) {
    let tapTime = RadialSlot.now
    Task { _ = await store.save(.nursingStop(startID: id), at: tapTime) }
  }
}

/// The grid's Nursing or Stop nursing slot. An inert copy keeps its place while Stop is in the accessory.
struct GridNursingSlot: View {
  let store: QuickLogStore
  let open: () -> Void
  @Environment(\.listClearance) private var clearance
  @State private var owner = UUID()

  var body: some View {
    let placement = StopPlacement(
      nursing: store.summary?.openNursing != nil, page: .today, accessibilitySize: false,
      slotClear: clearance?.stopSlotClear ?? true)
    Group {
      if placement == .accessory {
        SlotFace(title: "Nursing", glyph: "glyph-nurse")
          .opacity(Pebble.Size.disabledOpacity)
          .hiddenBehindRing()
          .accessibilityHidden(true)
      } else {
        NursingSlot(store: store, open: open)
      }
    }
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      clearance?.place(slot: $0, owner: owner)
    }
    .onDisappear { clearance?.removeSlot(owner: owner) }
  }
}
