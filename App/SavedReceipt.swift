import Core
import Foundation

/// What Today says about an entry just logged there, fixed when its save confirms.
struct SavedReceipt: Equatable {
  let event: CareEvent
  let minutes: Int
  /// Set for a past feed, whose `event` is its start.
  let end: Date?

  /// Nil for changes to earlier entries and for kinds without Undo and Edit.
  init?(_ event: CareEvent, end: Date? = nil, radialMinutes: Int? = nil, now: Date) {
    switch event.kind {
    case .bottle, .diaper, .nursingStart, .nursingStop, .pump: break
    default: return nil
    }
    self.event = event
    self.end = end
    let age = (now.timeIntervalSince(end ?? event.date) / 60).rounded()
    let shown = (1...Double(LogTimeOffset.maximumMinutes)).contains(age) ? Int(age) : 0
    minutes = radialMinutes ?? shown
  }

  var title: String {
    switch event.kind {
    case .bottle(_, let milk?): "Bottle saved, \(milk.displayName.lowercased())"
    case .nursingStart where end == nil: "Feed started"
    case .pump(let amount?, _): "Pump saved, \(volume(amount))"
    default: event.savedTitle
    }
  }

  func detail(entry: TimelineEntry?, spoken: Bool = false) -> String {
    let time = (end ?? event.date).formatted(date: .omitted, time: .shortened)
    switch event.kind {
    case .bottle(let amount, _): return amount.map { "\(volume($0)) at \(time)" } ?? "At \(time)"
    case .nursingStart(let side) where end == nil:
      if side == .both { return "Both sides, at \(time)" }
      return side.map { "\($0.rawValue.capitalized) side, at \(time)" } ?? "At \(time)"
    case .pump: return "Ended \(time)"
    case .nursingStart, .nursingStop:
      guard let entry else { return "Ended \(time)" }
      let seconds = (end ?? event.date).timeIntervalSince(entry.value.date)
      return "Ended \(time), \(FeedText.pastDuration(seconds: seconds, spoken: spoken))"
    default:
      let age =
        spoken ? DurationText.spoken(minutes: minutes) : DurationText.compact(minutes: minutes)
      return minutes == 0 ? "At \(time)" : "At \(time), \(age) ago"
    }
  }

  var announcement: String {
    minutes == 0 ? "\(title)." : "\(title), \(DurationText.spoken(minutes: minutes)) ago."
  }

  var entryID: UUID {
    if case .nursingStop(let startID) = event.kind { startID } else { event.id }
  }

  private func volume(_ amount: Volume) -> String {
    "\(amount.value.formatted()) \(amount.unit.displayName)"
  }
}

extension QuickLogStore {
  func entry(for receipt: SavedReceipt) -> TimelineEntry? {
    entries.first { $0.id == receipt.entryID }
  }

  func undo(_ receipt: SavedReceipt) async -> Bool {
    if case .nursingStop = receipt.event.kind {
      return await save(.stopUndone(stopID: receipt.event.id))
    }
    guard let entry = entry(for: receipt) else { return false }
    return await correct(entry.id, replacement: nil, expecting: entry.value)
  }
}
