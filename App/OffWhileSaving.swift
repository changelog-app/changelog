import SwiftUI

/// Off until the log is ready, so also during a save. Reads the store by itself: when a save starts or ends, nothing
/// around it is drawn again, above all not Today's list.
struct OffWhileSaving: ViewModifier {
  let store: QuickLogStore

  func body(content: Content) -> some View {
    content.disabled(store.phase != .ready)
  }
}

/// Offers Delete on a row of Today's list, and reads the store by itself as well.
struct SwipeToDelete: ViewModifier {
  let id: UUID
  let store: QuickLogStore
  let perform: () -> Void

  func body(content: Content) -> some View {
    content.swipeActions(edge: .trailing, allowsFullSwipe: true) {
      // Not `.destructive`: List would drop the row before the save is verified.
      if store.canDeleteFromTimeline(id) {
        // iOS writes white in both modes: 6.1:1 on the light fill, 1.8:1 on the dark one.
        Button("Delete", action: perform).tint(PebblePalette.light.stopFill)
      }
    }
  }
}
