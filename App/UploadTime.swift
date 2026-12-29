import Core
import UIKit

/// Time from iOS to finish an upload after the intent that saved the entry returns.
@MainActor
final class UploadTime {
  /// Takes what to do when the time runs out. Returns what gives the time back.
  typealias Request =
    @MainActor (@escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void

  static let system: Request = { expired in
    let app = UIApplication.shared
    let id = app.beginBackgroundTask(withName: "Shared log upload", expirationHandler: expired)
    // Refused: the upload still tries. Suspended halfway, the entry stays waiting.
    return { if id != .invalid { app.endBackgroundTask(id) } }
  }

  private var giveBack: (@MainActor () -> Void)?
  private var work: Task<Void, Never>?
  private var expired = false

  init(_ request: Request) {
    giveBack = request { self.expire() }
  }

  func run(_ upload: @escaping @MainActor () async -> Void) {
    guard !expired else { return end() }
    work = Task {
      await upload()
      end()
    }
  }

  /// iOS ends an app that keeps the time, so every path gets here.
  func end() {
    giveBack?()
    giveBack = nil
  }

  private func expire() {
    expired = true
    work?.cancel()
    end()
  }
}

extension PracticeLiveSync {
  enum FetchResult { case newData, noData, failed }

  /// A silent push: restore this phone's membership, then catch up and upload. Nil if time ran out
  /// before the pass.
  func wake(flow: CaregiverFlow) async throws -> FetchResult? {
    guard !erasing() else { return .noData }
    try await flow.restoreForPush()
    if flow.liveMembership != nil, Task.isCancelled { return nil }
    return await fetch(flow: flow)
  }

  /// iOS suspends the app seconds after it leaves the screen, often right after a save.
  func leaveScreen() {
    suspend()
    if store?.pendingSyncCount ?? 0 > 0 { localSave() }
  }

  func uploadOffScreen() {
    guard let flow else { return }
    UploadTime(uploadTime).run { _ = await self.fetch(flow: flow) }
  }

  /// The server refused a pass. Is this phone still in the log? On a task of its own: ending sharing
  /// cancels the pass before the cleanup is done. A slow check goes on, but holds up no retry.
  func confirmMembership(_ session: SyncSession) async {
    let (answered, signal) = AsyncStream<Void>.makeStream()
    Task {
      if current(session) { await flow?.refresh() }
      signal.finish()
    }
    let limit = Task {
      try? await Task.sleep(for: confirmLimit)
      signal.finish()
    }
    for await _ in answered {}
    limit.cancel()
  }
}

extension PracticeLiveSync {
  func timerEvents(_ events: [CareEvent], state: SyncStateSnapshot) -> [CareEvent] {
    // The practice journal can retain old enrollments and offline samples.
    // Only confirmed or upload-eligible events belong to this enrollment.
    events.filter { state.pendingIDs.contains($0.id) || state.status(for: $0.id) == .synced }
  }
}

extension QuickLogStore {
  /// An open Timeline shows a shortcut's entry as waiting now, not once the network answers.
  func showSaved(_ snapshot: RestoredSnapshot, author: UUID) {
    let known = Set(events.map(\.id))
    project(snapshot)
    guard syncState != nil else { return }
    // A partner's entry can land on disk between two reads. It isn't waiting.
    let own = snapshot.history.events.filter { $0.by == author && !known.contains($0.id) }
    for id in verifiedLiveIDs(in: own) { recordSyncSave(id, paired: nil) }
  }
}
