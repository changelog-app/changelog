import Foundation

extension QuickLogStore {
  /// Any open timer is out, not only the ones shown as running.
  func canDeleteFromTimeline(_ id: UUID) -> Bool {
    guard phase == .ready, let summary else { return false }
    return !summary.openSessions.contains { $0.id == id }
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
