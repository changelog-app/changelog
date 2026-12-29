import SwiftUI

/// Where the one active Stop nursing is.
enum StopPlacement: Equatable {
  case hidden, grid, accessory, tray

  init(nursing: Bool, page: MainPage, accessibilitySize: Bool, slotClear: Bool) {
    if !nursing {
      self = .hidden
    } else if accessibilitySize {
      self = .tray
    } else {
      self = page == .today && slotClear ? .grid : .accessory
    }
  }
}

/// The part of Today's list between the bars and the footer. A scroll publishes only `stopSlotClear`.
@Observable @MainActor
final class ListClearance {
  private(set) var stopSlotClear = false
  @ObservationIgnored private(set) var visible = CGRect.zero
  @ObservationIgnored private var slot: (owner: UUID, frame: CGRect)?

  func show(_ visible: CGRect) {
    self.visible = visible
    update()
  }

  func place(slot frame: CGRect, owner: UUID) {
    slot = (owner, frame)
    update()
  }

  /// The list drops the slot far down. A slot that replaced this one stays.
  func removeSlot(owner: UUID) {
    guard slot?.owner == owner else { return }
    slot = nil
    update()
  }

  func isClear(_ frame: CGRect) -> Bool {
    frame.minY >= visible.minY - 0.5 && frame.maxY <= visible.maxY + 0.5
  }

  /// How far the list has to scroll until the frame is clear.
  func distance(to frame: CGRect) -> CGFloat {
    if frame.minY < visible.minY { return frame.minY - visible.minY }
    return max(0, min(frame.maxY - visible.maxY, frame.minY - visible.minY))
  }

  private func update() {
    let clear = slot.map { isClear($0.frame) } ?? false
    if clear != stopSlotClear { stopSlotClear = clear }
  }
}

extension EnvironmentValues {
  /// Set for the log buttons in Today's list only.
  @Entry var listClearance: ListClearance?
}
