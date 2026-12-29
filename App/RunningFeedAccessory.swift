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
          HStack(spacing: gap) { slots(summary) }
        }
      }
      .padding(Pebble.Spacing.accessoryInnerPadding)
      .disabled(store.phase != .ready)
    }
  }

  @ViewBuilder private func slots(_ summary: Summary) -> some View {
    if !typeSize.isAccessibilitySize || summary.openNursing != nil {
      NursingSlot(store: store, accessory: true) { store.timelineSheet = .nursing }
    }
    if !typeSize.isAccessibilitySize {
      PumpSlot(store: store, accessory: true) { store.timelineSheet = .pump }
    }
    if includesSwitch, let open = summary.openNursing {
      NursingSwitchButton(current: summary.openSide) { side in
        Task { _ = await store.save(.nursingSwitch(startID: open.id, side: side)) }
      }
    }
  }
}
