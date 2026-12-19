import Core
import SwiftUI

struct RunningFeedAccessory: View {
  let store: QuickLogStore
  var includesSwitch = false
  @Environment(\.dynamicTypeSize) private var typeSize

  func pinnedFeedTray() -> some View {
    frame(maxWidth: .infinity)
      .pebbleRecessed(radius: Pebble.Radius.tray)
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
          ViewThatFits(in: .horizontal) {
            HStack(spacing: gap) { slots(summary) }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: gap) { slots(summary) }
          }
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
      SessionSlot(kind: .nursing, store: store, accessory: true, showPastPump: {})
    }
    if !typeSize.isAccessibilitySize || summary.openPump != nil {
      SessionSlot(kind: .pump, store: store, accessory: true) {
        store.timelinePastPumpPresented = true
      }
    }
    if includesSwitch, let open = summary.openNursing {
      NursingSwitchButton(current: summary.openSide) { side in
        Task { _ = await store.save(.nursingSwitch(startID: open.id, side: side)) }
      }
    }
  }
}
