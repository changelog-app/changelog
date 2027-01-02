import SwiftUI

/// The one Stop nursing, with Switch, right above the bar on every page. Nil while no feed runs.
struct PinnedStop: Equatable {
  /// Switch under Stop: side by side the largest text doesn't fit.
  let isStacked: Bool
  /// A hold offers other times. The ring needs the room of Today.
  let hasRing: Bool

  init?(nursing: Bool, page: MainPage, accessibilitySize: Bool) {
    guard nursing else { return nil }
    isStacked = accessibilitySize
    hasRing = page == .today
  }
}

/// The part of Today's list between the status bar and the footer.
@MainActor
final class ListClearance {
  private var visible = CGRect.zero
  /// On the screen, also behind the footer. Nil while the list has scrolled them away.
  private(set) var logButtons: CGRect?
  private var lastLogButtons: CGRect?

  func showLogButtons(_ frame: CGRect) {
    logButtons = frame
    lastLogButtons = frame
  }

  func hideLogButtons() { logButtons = nil }

  /// Back from another page they stand where they were, and no new frame is reported.
  func restoreLogButtons() { logButtons = lastLogButtons }

  func show(_ visible: CGRect) { self.visible = visible }

  func isClear(_ frame: CGRect) -> Bool {
    frame.minY >= visible.minY - 0.5 && frame.maxY <= visible.maxY + 0.5
  }

  /// How far the list has to scroll until the frame is clear.
  func distance(to frame: CGRect) -> CGFloat {
    if frame.minY < visible.minY { return frame.minY - visible.minY }
    return max(0, min(frame.maxY - visible.maxY, frame.minY - visible.minY))
  }
}

extension EnvironmentValues {
  /// Set for the log buttons in Today's list only.
  @Entry var listClearance: ListClearance?
  /// Of a page between the status bar and the footer, as if no feed ran.
  @Entry var idlePageHeight: CGFloat = 0
  /// What Offline, Stop and Switch cover of a page. The bar below them insets it by itself.
  @Entry var footerHeight: CGFloat = 0
}
