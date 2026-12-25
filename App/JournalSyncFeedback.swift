import Core
import SwiftUI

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
    let related = Timeline.observedIDs(for: id, in: events)
    let pending = pendingForDisplay.intersection(related)
    let saveTimes = pending.compactMap { recentSyncSaves[$0] }
    return (!pending.isEmpty, saveTimes.count == pending.count ? saveTimes.min() : nil)
  }
}

struct RowSync {
  let author: String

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

struct JournalSyncNotice: View {
  let store: QuickLogStore
  let flow: CaregiverFlow?
  @Environment(PracticeLiveSync.self) private var live
  @Environment(\.pebblePalette) private var palette
  @State private var showCaregivers = false

  var body: some View {
    let status = flow?.displayStatus(live: live)
    let failed = status?.reportState == .failed && status?.retry != nil
    let journalFailed =
      store.aggregateSyncStatus == .failed
      || (store.syncEnabled && store.catchUpFailed)
    Group {
      if status?.showsOfflineIcon == true {
        Button {
          showCaregivers = true
        } label: {
          Label("Offline, newer entries may be missing", systemImage: "icloud.slash")
            .labelStyle(.iconOnly)
            .frame(minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("offlineSync")
      } else if failed || journalFailed {
        Button {
          Task {
            if let flow, status?.retry != nil {
              await flow.retrySharing(live: live)
            } else {
              await store.retrySync()
            }
          }
        } label: {
          Label("Couldn’t sync. Tap to retry.", systemImage: "exclamationmark.circle")
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: Pebble.Size.minTapTarget)
        }
        .accessibilityIdentifier("retrySync")
      }
    }
    .buttonStyle(.plain)
    .font(Pebble.TypeStyle.meta)
    .foregroundStyle(palette.textSecondary)
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .navigationDestination(isPresented: $showCaregivers) {
      if let flow { CaregiversScreen(flow: flow) }
    }
  }
}

func alreadyStoppedMessage(by author: String, at date: Date) -> String {
  "Already stopped by \(author) at \(date.formatted(date: .omitted, time: .shortened))"
}
