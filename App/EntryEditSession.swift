import Core
import Foundation
import Observation

/// One entry open in its drawer. It ends once: closing saves what changed, Delete removes the entry.
@MainActor
@Observable
final class EntryEditSession: Identifiable {
  let id = UUID()
  let store: QuickLogStore
  var draft: EntryDraft
  private let amountTarget: UUID?
  private let eraseGeneration: UUID
  @ObservationIgnored private var finished = false

  init(store: QuickLogStore, entry: TimelineEntry, growthUnits: GrowthUnits? = nil) {
    self.store = store
    draft = EntryDraft(entry, growthUnits: growthUnits ?? SettingsPreferences().growthUnits)
    amountTarget = store.pumpAmountTarget(for: entry.id)
    eraseGeneration = store.eraseGeneration
  }

  var issue: EntryDraft.Issue? { store.issue(in: draft) }

  func close() async {
    guard await finish() else { return }
    await store.save(draft, addingAmountTo: amountTarget)
  }

  func delete() async {
    guard await finish() else { return }
    await store.change(draft.original, to: nil)
  }

  /// The one who ends it goes on, once the store can take a change. Nobody does after this iPhone was erased.
  private func finish() async -> Bool {
    guard !finished else { return false }
    finished = true
    while store.phase == .working || store.phase == .unloaded {
      await withCheckedContinuation { next in
        withObservationTracking {
          _ = store.phase
        } onChange: {
          next.resume()
        }
      }
      await Task.yield()
    }
    return store.eraseGeneration == eraseGeneration
  }
}

/// What a screen has to remember to end each session after its drawer has gone, however it went.
struct EntryEditHost {
  private var open: EntryEditSession?

  /// Another entry opened: the drawer of the one before won't report that it closed.
  @MainActor mutating func shows(_ session: EntryEditSession?) {
    guard let session, session !== open else { return }
    close()
    open = session
  }

  @MainActor mutating func dismissed(showing session: EntryEditSession?) {
    if session == nil || session !== open { close() }
  }

  @MainActor private mutating func close() {
    guard let open else { return }
    self.open = nil
    Task { await open.close() }
  }
}
