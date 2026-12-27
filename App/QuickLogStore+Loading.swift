import Core
import Foundation

@MainActor
struct ShortcutEnvironment {
  let journal: Journal
  let defaults: UserDefaults
  let publisher: SnapshotPublisher
  let modeStore: DemoModeStore
  var protectedDataAvailable: @MainActor @Sendable () -> Bool = CareLog.protectedDataAvailable
  var sharing: @MainActor () async -> QuickLogStore? = { nil }
  static var resolveSharing: @MainActor () async -> QuickLogStore? = { nil }

  static var live: Self {
    // Finish publication before the system suspends the intent.
    var publisher = SnapshotPublisher.live
    publisher.reload = SnapshotPublisher.reloadNow
    return Self(
      journal: CareJournal.shared, defaults: .standard, publisher: publisher,
      modeStore: AppDemoMode.store, sharing: resolveSharing)
  }

  static let unlockReply = "Unlock your iPhone once, then try again."
  static let saveFailed = "Couldn't save. Open Changelog to try again."
  static let demoReply = "Demo is on. End it in Changelog to use this shortcut."

  func realAccess() async throws -> DemoModeStore.Access {
    guard let access = try? await modeStore.access(), access.demoID == nil else {
      throw CareIntentError(message: Self.demoReply)
    }
    return access
  }

  func check(_ access: DemoModeStore.Access) async throws {
    guard access.demoID == nil, (try? await modeStore.perform(access, {})) != nil else {
      throw CareIntentError(message: Self.demoReply)
    }
  }

  func withJournal<Value: Sendable>(
    _ access: DemoModeStore.Access,
    _ operation: @escaping @Sendable (isolated Journal) throws -> Value
  ) async throws -> Value {
    guard access.demoID == nil else { throw CareIntentError(message: Self.demoReply) }
    let result: Result<Value, any Error>
    do {
      result = try await modeStore.withJournal(access) { journal in
        Result { try operation(journal) }
      }
    } catch {
      throw CareIntentError(message: Self.demoReply)
    }
    return try result.get()
  }

  var volumeUnit: VolumeUnit {
    defaults.string(forKey: "bottleVolumeUnit").flatMap(VolumeUnit.init(rawValue:)) ?? .milliliters
  }

  func volume(_ amount: Double) -> Volume { Volume(value: amount, unit: volumeUnit) }

  func saveVerified(
    _ kind: CareEvent.Kind, label: String, noun: String, at date: Date = .now,
    access: DemoModeStore.Access
  ) async throws -> String {
    var result = try await commitVerified(kind, at: date, access: access)
    if case .alreadyStopped = result {
      let open = try await withJournal(access) { journal in
        let summary = try? Core.Summary(events: journal.load())
        return if case .pumpStop = kind { summary?.openPump } else { summary?.openNursing }
      }
      result = open == nil ? .notRunning : .feedChanged
    }
    return switch (kind, result) {
    case (_, .saved): "\(label) saved."
    case (_, .needsFirstUnlock): throw CareIntentError(message: Self.unlockReply)
    case (.pumpStart, .alreadyRunning): "Pumping is already running."
    case (.pumpStart, _), (.pump, _): throw CareIntentError(message: Self.saveFailed)
    case (_, .alreadyRunning(let start)):
      "A feed is already running, started \(start.date.formatted(date: .omitted, time: .shortened))."
    case (_, .notRunning): "No feed is running."
    case (_, .feedChanged), (_, .alreadyStopped):
      "The running feed changed. Open Changelog to check."
    case (_, .invalidEntry), (_, .notConfirmed):
      throw CareIntentError(message: "Couldn't save the \(noun). Open Changelog to check.")
    }
  }

  func save(
    _ kind: CareEvent.Kind, label: String, noun: String, at date: Date = .now
  ) async -> String {
    do {
      let access = try await realAccess()
      return try await saveVerified(kind, label: label, noun: noun, at: date, access: access)
    } catch {
      return error.localizedDescription
    }
  }

  func enrolledStore(_ access: DemoModeStore.Access) async throws -> QuickLogStore? {
    try await check(access)
    guard SyncPolicy.realDataEnabled else { return nil }
    let store = await sharing()
    try await check(access)
    guard let store,
      store.journal === journal, store.session == nil, store.localAuthor != nil
    else { return nil }
    return store
  }

  func commitVerified(
    _ kind: CareEvent.Kind, at date: Date = .now, access: DemoModeStore.Access,
    confirming action: QuickLogConfirmation.Action? = nil
  ) async throws -> CommitResult {
    let store = try await enrolledStore(access)
    let author = store?.localAuthor
    let publisher = action.map(publisher.confirming) ?? publisher
    let result: CommitResult
    do {
      result = try await withJournal(access) { journal in
        if case .bottle(let amount, let milk) = kind {
          return try CareLog.saveBottleVerified(
            (amount, milk), at: date, journal: journal, publisher: publisher, author: author)
        }
        return try CareLog.commitVerified(
          CareEvent(date: date, kind: kind, by: author), journal: journal, publisher: publisher)
      }
    } catch let error as CareIntentError {
      throw error
    } catch {
      return CareLog.needsFirstUnlock(error, protectedDataAvailable: protectedDataAvailable())
        ? .needsFirstUnlock : .notConfirmed
    }
    if case .saved = result { try await finishSave(store, access: access) }
    return result
  }

  func finishSave(_ store: QuickLogStore?, access: DemoModeStore.Access) async throws {
    // Ask now: iOS grants the time a moment later, and may suspend the app once the intent returns.
    let time = store?.live.map { UploadTime($0.uploadTime) }
    var uploading = false
    defer { if !uploading { time?.end() } }
    await publisher.finishPublication()
    try await check(access)
    guard let time, let store, let flow = store.sharing, let live = store.live,
      let member = flow.liveMembership, !member.practice
    else { return }
    let history = try await withJournal(access) { try? $0.loadWithNewerEntries() }
    if let history, flow.liveMembership == member {
      store.showSaved(history, author: member.join)
    }
    uploading = true
    time.run {
      guard (try? await check(access)) != nil, flow.liveMembership == member else { return }
      _ = await live.fetch(flow: flow)
    }
  }
}

extension QuickLogStore {
  func resetLiveState() {
    live = nil
    syncState = nil
    verifiedForSync.removeAll()
    recentSyncSaves.removeAll()
    catchUpFailed = false
  }

  var verifiedLiveIDs: Set<UUID> { verifiedLiveIDs(in: events) }

  func verifiedLiveIDs(in snapshot: [CareEvent]) -> Set<UUID> {
    var ids = Set(snapshot.map(\.id))
    for failure in failures {
      ids.remove(failure.id)
      if let stop = pastFeedStops[failure.id] { ids.remove(stop.id) }
    }
    return ids
  }

  func restoreRealTimers(author: UUID) async {
    guard session == nil, localAuthor == author, journal === CareJournal.shared else { return }
    await Self.restoreRealTimers(journal: journal, publisher: publisher, author: author)
  }

  private static func restoreRealTimers(
    journal: isolated Journal, publisher: SnapshotPublisher, author: UUID
  ) {
    guard !Task.isCancelled, let events = try? journal.load() else { return }
    publisher.publishTimers(events, realAuthor: author)
  }

  func applyLive(_ history: JournalRead, state: SyncStateSnapshot) async {
    let merged = history.events
    newerNotice.entries = history.newerEntries
    syncState = state
    catchUpFailed = state.catchUpFailed
    verifiedForSync.subtract(merged.map(\.id))
    pruneSyncSaves(state)
    let previous = events
    guard previous != merged || !publisher.shows(history),
      await Self.publishMerge(merged, over: previous, journal: journal, publisher: publisher),
      events == previous
    else { return }
    project(history)
  }

  private static func publishMerge(
    _ merged: [CareEvent], over previous: [CareEvent], journal: isolated Journal,
    publisher: SnapshotPublisher
  ) -> Bool {
    // An intervening shortcut already published a newer snapshot on this actor.
    guard let read = try? journal.loadWithNewerEntries(), read.events == merged
    else { return false }
    publisher.publish(merged, newerEntries: read.newerEntries)
    if journal === CareJournal.shared {
      // A partner deleted the feed that runs here: it goes on as a new entry, so it needs a new
      // activity. Every other start that arrives is already stopped.
      let known = Set(previous.map(\.id))
      let moved = merged.last { event in
        switch event.kind {
        case .nursingStart, .pumpStart: !known.contains(event.id)
        default: false
        }
      }
      publisher.publishTimers(merged, localWrite: moved, merged: true)
    }
    return true
  }
}

extension QuickLogStore {
  var localAuthor: UUID? {
    if let session { return session.caregiverID }
    guard SyncPolicy.realDataEnabled, let member = sharing?.liveMembership, !member.practice else {
      return nil
    }
    return member.join
  }

  var syncEnabled: Bool { localAuthor != nil }

  private func name(for author: UUID?) -> String? {
    if let session { return session.attribution(for: author) }
    guard let localAuthor, let author else { return nil }
    let display = sharing?.roster?.first { $0.joinID == author }?.displayName
    return Attribution.name(
      for: author, caregiverID: localAuthor, names: display.map { [author: $0] } ?? [:])
  }

  func attribution(for entryID: UUID) -> String? {
    name(for: events.first { $0.id == entryID }?.by)
  }

  func endedAttribution(for entryID: UUID) -> String? {
    name(for: timeline.session(entryID)?.endedBy)
  }

  func closedSessionBanner(_ result: CommitResult) -> Banner? {
    guard case .alreadyStopped(let author, let end) = result else { return nil }
    return name(for: author).map { .alreadyStopped(by: $0, at: end) }
  }

  func retrySync() async {
    if session == nil {
      if syncEnabled { await live?.retry() }
      return
    }
    queueSync()
    await syncTask?.value
  }

  func queueSync() {
    guard let session else {
      if syncEnabled { live?.localSave() }
      return
    }
    // Freeze eligibility before yielding. A later append may land but fail its read-back.
    let eligible = verifiedForSync
    let previous = syncTask
    syncTask = Task {
      await previous?.value
      do {
        let state = try await session.synchronize(only: eligible)
        syncState = state
        verifiedForSync = verifiedForSync.filter { state.status(for: $0) != .synced }
        pruneSyncSaves(state)
        catchUpFailed = state.catchUpFailed
        project(try await session.journal.loadWithNewerEntries())
      } catch {
        catchUpFailed = true
      }
    }
  }
}

extension QuickLogStore {
  func discard(_ id: UUID) async {
    guard phase != .working, let event = failures.first(where: { $0.id == id }) else { return }
    phase = .working
    let pairedStop = pastFeedStops[id]
    if pairedStop == nil { forget(id) }
    guard await load(recovering: [event], publish: true) else {
      clearSummary()
      return
    }
    if pairedStop != nil { forget(id) }
    if events.contains(event) {
      show(.alreadySaved, id: id)
      if syncEnabled {
        recordSyncSave(id, paired: pairedStop?.id)
        queueSync()
      }
    } else if resultID == id || banner == .unreadable {
      show(nil)
    }
    phase = .ready
  }

  func refresh() async {
    guard phase != .working else {
      if summary != nil { await retrySync() }
      return
    }
    let pending = failures
    phase = .working
    do {
      if let accountFiles, pending.isEmpty, try accountFiles.realJournalAbsent {
        // A foreground/relaunch after erase is not an edit. Leave the journal and widget absent.
        if journal === CareJournal.shared { await FeedTimers.clear(practice: false) }
        project(([], .none))
        show(nil)
        phase = .ready
        return
      }
      try await CareJournal.prepareForEdits(journal)
      try await session?.prepare()
    } catch {
      unavailable()
      return
    }
    guard await load(recovering: pending, publish: true) else {
      return
    }
    if let session {
      do {
        syncState = try await session.snapshot()
        verifiedForSync = syncState?.pendingIDs ?? []
      } catch {
        verifiedForSync = Set(events.map(\.id))
        catchUpFailed = true
      }
      verifiedForSync.subtract(pending.map(\.id))
      verifiedForSync.subtract(pending.compactMap { pastFeedStops[$0.id]?.id })
    }
    if banner == .unreadable { show(nil) }
    for event in pending where failures.contains(event) && events.contains(event) {
      confirm(event)
    }
    phase = .ready
    await retrySync()
  }

  func load(
    recovering pending: [CareEvent] = [], publish: Bool = false, scope: RemovalScope? = nil
  ) async -> Bool {
    do {
      let history = try await Self.scopedSnapshot(
        journal: journal, pending: pending, publisher: publish ? publisher : nil,
        pairedStops: pastFeedStops, removalWrite: removalWrite(scope))
      guard isCurrent(scope) else { return false }
      project(history)
      return true
    } catch {
      // Keep the last known summary (including the timer) behind disabled controls.
      if isCurrent(scope) { unavailable() }
      return false
    }
  }
}
