import Core
import Foundation

extension QuickLogStore {
  /// Any open timer is out, not only the ones shown as running.
  func canDeleteFromTimeline(_ id: UUID) -> Bool {
    guard phase == .ready, let summary else { return false }
    return !summary.openSessions.contains { $0.id == id }
  }

  func canChangeAmount(_ entry: TimelineEntry) -> Bool {
    guard let amount = entry.value.recordedAmount, amount.value.isFinite, amount.value > 0 else {
      return false
    }
    return canDeleteFromTimeline(entry.id)
  }
}

extension Entry {
  var recordedAmount: Volume? {
    switch self {
    case .bottle(_, let amount, _), .pump(_, let amount, _): amount
    default: nil
    }
  }

  func replacingAmount(_ amount: Volume) -> Entry {
    switch self {
    case .bottle(let date, _, let milk): .bottle(date: date, amount: amount, milk: milk)
    case .pump(let end, _, let duration): .pump(end: end, amount: amount, duration: duration)
    default: self
    }
  }
}

enum RemovalFocus: Equatable {
  case entry(UUID)
  case undo

  /// `shown`: rows top to bottom, before the removal.
  static func after(removing id: UUID, from shown: [UUID]) -> Self {
    guard let index = shown.firstIndex(of: id) else { return .undo }
    if index + 1 < shown.count { return .entry(shown[index + 1]) }
    return index > 0 ? .entry(shown[index - 1]) : .undo
  }
}
