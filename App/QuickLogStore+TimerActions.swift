import Core
import Foundation

struct SavedBannerPresentation {
  var shownCount: Int?

  func taskID(savedCount: Int, active: Bool) -> Int? {
    // Keep the original dismissal running while inactive. Defer new saves until activation.
    active ? savedCount : shownCount
  }
}

enum FeedTimerAction {
  case stop, switchSide

  enum Outcome: Equatable { case ignored, openToday, saved }

  func matches(_ event: CareEvent, sessionID: UUID) -> Bool {
    switch (self, event.kind) {
    case (.stop, .nursingStop(let id)), (.stop, .pumpStop(let id)),
      (.switchSide, .nursingSwitch(let id, _)):
      id == sessionID
    default: false
    }
  }
}

extension ShortcutEnvironment {
  /// Same route as a Quick log save. A cold launch learns its shared log before the save, else the
  /// save has no author and can't sync.
  func timerAction(
    _ action: FeedTimerAction, attributes: FeedTimerAttributes, local: QuickLogStore,
    enabled: () -> Bool, switched: () async -> Void
  ) async -> FeedTimerAction.Outcome {
    let access: DemoModeStore.Access
    let shared: QuickLogStore?
    do {
      access = try await realAccess()
      shared = try await enrolledStore(access)
    } catch { return .ignored }
    let outcome = await (shared ?? local).performTimerAction(
      action, attributes: attributes, enabled: enabled, switched: switched)
    if outcome == .saved {
      try? await finishSave(shared, access: access)
      // An unfinished erase pauses publishing, so the stopped card needs explicit cleanup.
      if action == .stop, FeedTimers.system.eraseBlocked() {
        await FeedTimers.endUnmatched(in: local.journal)
      }
    }
    return outcome
  }
}

extension QuickLogStore {
  private static var switching = Set<UUID>()

  func performTimerAction(
    _ action: FeedTimerAction, attributes: FeedTimerAttributes,
    enabled: () -> Bool, switched: () async -> Void
  ) async -> FeedTimerAction.Outcome {
    guard enabled(), let id = UUID(uuidString: attributes.sessionID) else { return .ignored }
    guard UUID(uuidString: attributes.byID) == id, session == nil else { return .openToday }
    guard phase != .working, !Task.isCancelled else { return .ignored }
    if action == .switchSide, !Self.switching.insert(id).inserted { return .ignored }
    defer { if action == .switchSide { Self.switching.remove(id) } }

    // Retry replays and validates on the journal actor. Refreshing first could
    // confirm a failed read-back and then switch a second time.
    var pending = failures.first { action.matches($0, sessionID: id) }
    if let event = pending {
      guard await retry(event.id) else { return .ignored }
      // That switch was saved after all, then the app switched again. This tap asks for a new one.
      if action == .switchSide, timeline.nursingSwitches(for: id).last?.id != event.id {
        pending = nil
      }
    }
    if pending == nil {
      await refresh()
      guard phase == .ready, enabled(), !Task.isCancelled,
        let timer = timeline.session(id), timer.end == nil
      else { return .ignored }
      let kind: CareEvent.Kind
      switch action {
      case .stop:
        kind = timer.kind == .nursing ? .nursingStop(startID: id) : .pumpStop(startID: id)
      case .switchSide:
        guard timer.kind == .nursing else { return .ignored }
        let next = FeedText.sideAction(current: timer.side?.rawValue)
        guard next != .set else { return .openToday }
        kind = .nursingSwitch(startID: id, side: next == .switchLeft ? .left : .right)
      }
      guard await save(kind) else { return .ignored }
    }
    if action == .switchSide, !Task.isCancelled { await switched() }
    return .saved
  }
}
