import Core
import SwiftUI

struct RunningFeedAccessory: View {
  let store: QuickLogStore
  var includesSwitch = false
  @Environment(\.dynamicTypeSize) private var typeSize

  func pinnedFeedTray() -> some View {
    frame(maxWidth: .infinity)
      .pebbleRecessed(radius: 26)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("pinnedTray")
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, Pebble.Spacing.accessoryButtonGap)
  }

  var body: some View {
    if let summary = store.summary {
      let gap = Pebble.Spacing.accessoryButtonGap
      Group {
        if typeSize.isAccessibilitySize {
          VStack(spacing: gap) { slots(summary) }
        } else {
          slots(summary)
        }
      }
      .padding(Pebble.Spacing.accessoryInnerPadding)
      .disabled(store.phase != .ready)
    }
  }

  @ViewBuilder private func slots(_ summary: Summary) -> some View {
    if summary.openNursing != nil {
      // Shown only while nursing: this slot is always Stop.
      NursingSlot(store: store, accessory: true) {}
    }
    if includesSwitch, let open = summary.openNursing {
      NursingSwitchButton(current: summary.openSide) { side in
        Task { _ = await store.save(.nursingSwitch(startID: open.id, side: side)) }
      }
    }
  }
}

/// Reads the Stop placement outside `PebbleRoot`, so that a scroll never updates the log.
struct StopAccessory: ViewModifier {
  let store: QuickLogStore
  let routing: MainScreenRouting
  let clearance: ListClearance
  let radial: RadialInteraction
  let typeSize: DynamicTypeSize

  func body(content: Content) -> some View {
    let shown =
      StopPlacement(
        nursing: store.summary?.openNursing != nil, page: routing.page,
        accessibilitySize: typeSize.isAccessibilitySize, slotClear: clearance.stopSlotClear)
      == .accessory
    // Switch the accessory, not the tab hierarchy that owns the sheets.
    content.tabViewBottomAccessory(isEnabled: shown) {
      RunningFeedAccessory(store: store)
        .environment(\.ownsStopFocus, shown)
        .environment(\.radialInteraction, routing.page == .today ? radial : nil)
    }
  }
}
