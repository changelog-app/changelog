import Core
import SwiftUI

/// Stop nursing and Switch, above the bar on every page while a feed runs.
struct RunningFeedTray: View {
  let store: QuickLogStore
  let stacked: Bool

  var body: some View {
    if let summary = store.summary, let open = summary.openNursing {
      let gap = Pebble.Spacing.accessoryButtonGap
      let layout =
        stacked ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
      layout {
        StopNursingSlot(store: store, id: open.id)
        NursingSwitchButton(current: summary.openSide) { side in
          Task { _ = await store.save(.nursingSwitch(startID: open.id, side: side)) }
        }
      }
      .padding(Pebble.Spacing.accessoryInnerPadding)
      .disabled(store.phase != .ready)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity)
      .pebbleRecessed(radius: Pebble.Size.bottomAccessoryHeight / 2)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("pinnedTray")
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, gap)
    }
  }
}
