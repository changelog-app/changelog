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
  /// Until the list shows, it counts as clear: the first screen has room for the buttons.
  private(set) var stopSlotClear = true
  @ObservationIgnored private(set) var visible = CGRect.zero
  @ObservationIgnored private var slot: (owner: UUID, frame: CGRect)?
  @ObservationIgnored private var atTop = true
  /// The lowest edge of the list so far, without message and accessory.
  @ObservationIgnored private var lowestEdge: CGFloat = 0
  @ObservationIgnored private var settling: Task<Void, Never>?
  /// Longer than the free space above the buttons takes to follow a message.
  private static let settleTime: Duration = .milliseconds(500)

  func show(_ visible: CGRect) {
    self.visible = visible
    lowestEdge = max(lowestEdge, visible.maxY)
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

  /// Back at the top the accessory itself covers the slot: take Stop back if it fits without it.
  func scroll(atTop: Bool) {
    self.atTop = atTop
    if atTop, !stopSlotClear, let frame = slot?.frame {
      stopSlotClear = frame.minY >= visible.minY - 0.5 && frame.maxY <= lowestEdge + 0.5
    }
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

  /// At the top the slot moves out from under a new message by itself. Without the wait, Stop would hop to the
  /// accessory and back, and all buttons with it.
  private func update() {
    settling?.cancel()
    guard atTop, stopSlotClear, !slotIsClear else { return publish() }
    settling = Task { [weak self] in
      try? await Task.sleep(for: Self.settleTime)
      if !Task.isCancelled { self?.publish() }
    }
  }

  private var slotIsClear: Bool {
    // At the top the slot is there as soon as the log is.
    slot.map { isClear($0.frame) } ?? atTop
  }

  private func publish() {
    let clear = slotIsClear
    if clear != stopSlotClear { stopSlotClear = clear }
  }
}

extension EnvironmentValues {
  /// Set for the log buttons in Today's list only.
  @Entry var listClearance: ListClearance?
}
