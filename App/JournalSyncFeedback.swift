import Core
import Foundation

extension QuickLogStore {
  func recordSyncSave(_ id: UUID, paired: UUID?, now: Date = .now) {
    for id in [id, paired].compactMap(\.self) {
      verifiedForSync.insert(id)
      recentSyncSaves[id] = now
    }
  }

  func pruneSyncSaves(_ state: SyncStateSnapshot) {
    recentSyncSaves = recentSyncSaves.filter { state.status(for: $0.key) != .synced }
  }

  func unsentEntry(_ id: UUID) -> (pending: Bool, savedAt: Date?) {
    guard syncEnabled, timeline.session(id).map({ $0.end != nil }) ?? true else {
      return (false, nil)
    }
    let related = observedIDs[id] ?? []
    let pending = pendingForDisplay.intersection(related)
    return (!pending.isEmpty, pending.compactMap { recentSyncSaves[$0] }.max())
  }
}

struct RowSync {
  let author: String

  init(author: String) { self.author = author }

  @MainActor init?(_ id: UUID, in store: QuickLogStore, ended: Bool = false) {
    guard let author = ended ? store.endedAttribution(for: id) : store.attribution(for: id) else {
      return nil
    }
    self.author = author
  }

  func subtitle(after prefix: String = "", separator: String = " ") -> String {
    (prefix.isEmpty ? "" : prefix + separator) + "by \(author)."
  }
}

func alreadyStoppedMessage(by author: String, at date: Date) -> String {
  "Already stopped by \(author) at \(date.formatted(date: .omitted, time: .shortened))"
}
