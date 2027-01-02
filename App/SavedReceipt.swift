import Core
import Foundation

/// What every page says about something just logged, fixed when its save confirms.
struct SavedReceipt: Equatable {
  let event: CareEvent
  /// How long ago it was. A pump: how long ago it started.
  let minutes: Int
  /// Set for a past feed, whose `event` is its start.
  let end: Date?

  /// Nil for changes to earlier entries: those offer Undo through `activeUndo`.
  init?(_ event: CareEvent, end: Date? = nil, radialMinutes: Int? = nil, now: Date) {
    switch event.kind {
    case .bottle, .diaper, .nursingStart, .nursingSwitch, .nursingStop, .pump, .growth, .note: break
    default: return nil
    }
    self.event = event
    self.end = end
    let age = (now.timeIntervalSince(end ?? event.shownDate) / 60).rounded()
    let shown = (1...Double(LogTimeOffset.maximumMinutes)).contains(age) ? Int(age) : 0
    // A pump's ring says when it ended.
    minutes = if case .pump = event.kind { shown } else { radialMinutes ?? shown }
  }

  var title: String {
    switch event.kind {
    case .bottle(_, let milk?): "Bottle saved, \(milk.displayName.lowercased())"
    case .nursingStart where end == nil: "Feed started"
    case .nursingSwitch(_, let side): "Switched to \(side.rawValue)"
    case .pump(let amount?, _): "Pump saved, \(volume(amount))"
    default: event.savedTitle
    }
  }

  func detail(entry: TimelineEntry?, spoken: Bool = false) -> String {
    let time = (end ?? event.shownDate).formatted(date: .omitted, time: .shortened)
    switch event.kind {
    case .bottle(let amount, _): return amount.map { "\(volume($0)) at \(time)" } ?? "At \(time)"
    case .nursingStart(let side) where end == nil:
      if side == .both { return "Both sides, at \(time)" }
      return side.map { "\($0.rawValue.capitalized) side, at \(time)" } ?? "At \(time)"
    case .pump: return "Started \(time)"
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
    guard minutes > 0 else { return "\(title)." }
    let ago = "\(DurationText.spoken(minutes: minutes)) ago."
    if case .pump = event.kind { return "\(title), started \(ago)" }
    return "\(title), \(ago)"
  }

  var entryID: UUID {
    switch event.kind {
    case .nursingStop(let startID), .nursingSwitch(let startID, _): startID
    default: event.id
    }
  }

  /// Else Undo only takes one step of a feed back.
  var undoRemovesEntry: Bool { entryID == event.id }

  private func volume(_ amount: Volume) -> String {
    "\(amount.value.formatted()) \(amount.unit.displayName)"
  }
}

extension QuickLogStore {
  func entry(for receipt: SavedReceipt) -> TimelineEntry? {
    entries.first { $0.id == receipt.entryID }
  }

  /// A switch only while it is the newest change of its running feed, so that Undo takes back nothing else.
  func canTakeBack(_ receipt: SavedReceipt) -> Bool {
    guard case .nursingSwitch(let feed, _) = receipt.event.kind else { return true }
    guard summary?.openNursing?.id == feed,
      timeline.nursingSwitches(for: feed).last?.id == receipt.event.id
    else { return false }
    return observedIDs[feed]?.last == receipt.event.id
  }

  func undo(_ receipt: SavedReceipt) async -> Bool {
    switch receipt.event.kind {
    case .nursingStop: return await save(.stopUndone(stopID: receipt.event.id))
    case .nursingSwitch(let feed, _): return await undoSwitch(receipt, of: feed)
    default: break
    }
    guard let entry = entry(for: receipt) else { return false }
    return await correct(entry.id, replacement: nil, expecting: entry.value)
  }

  /// Back at the same moment: Core leaves out the empty stretch between, so sides and times are as before.
  /// Only within 10 s of the switch before, the border to that side moves by those seconds.
  private func undoSwitch(_ receipt: SavedReceipt, of feed: UUID) async -> Bool {
    guard canTakeBack(receipt), let current = entry(for: receipt),
      let before = Timeline(events: events.filter { $0.id != receipt.event.id }).entries
        .first(where: { $0.id == feed })?.value,
      case .nursing(_, _, let side) = before
    else { return false }
    guard let side else {
      return await correct(feed, replacement: before, expecting: current.value)
    }
    return await save(
      CareEvent(date: receipt.event.date, kind: .nursingSwitch(startID: feed, side: side)))
  }
}
