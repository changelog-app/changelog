import Core
import Foundation
import Observation

protocol PracticeListeningTransport: LiveSyncTransport {
  func listen(
    onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
    onInsert: @escaping @Sendable (SyncScope, SyncRow) async throws -> Void
  ) async throws
}

@MainActor @Observable
final class PracticeLiveSync {
  private(set) var diagnostics: SyncDiagnostics?
  private(set) var entries: [CareEvent] = []
  private var session: SyncSession?
  private var membership: CaregiverFlow.LiveMembership?
  private weak var flow: CaregiverFlow?
  weak var store: QuickLogStore?
  @ObservationIgnored private var pass: Task<Void, Never>?
  @ObservationIgnored private var drain: Task<Void, Never>?
  @ObservationIgnored private var listener: Task<Void, Never>?
  @ObservationIgnored private var delayed: Task<Void, Never>?
  @ObservationIgnored private var wake: AsyncStream<Void>.Continuation?
  private let makeTransport: (SyncScope, UUID) -> (any PracticeListeningTransport)?
  @ObservationIgnored private var transport: (any PracticeListeningTransport)?
  private var connectionError: SyncFailure?
  private var subscribed = false
  typealias Publisher = ([CareEvent], CaregiverFlow.LiveMembership, Bool) throws -> Bool
  private let publish: Publisher
  typealias KnownPublisher = (WidgetSnapshot, CaregiverFlow.LiveMembership) throws -> Bool
  private let publishKnown: KnownPublisher
  typealias TimerProjection = ([CareEvent], CaregiverFlow.LiveMembership, UUID?) -> Void
  private let reconcileTimers: TimerProjection
  typealias TimerResult = @MainActor (CareEvent, [CareEvent]) async -> FeedTimers.StartResult?
  private let timerResult: TimerResult

  init(
    publish: @escaping Publisher = { _, _, _ in false },
    publishKnown: @escaping KnownPublisher = { _, _ in false },
    reconcileTimers: @escaping TimerProjection = { _, _, _ in },
    timerResult: @escaping TimerResult = { _, _ in nil },
    makeTransport: @escaping (SyncScope, UUID) -> (any PracticeListeningTransport)?
  ) {
    self.publish = publish
    self.publishKnown = publishKnown
    self.reconcileTimers = reconcileTimers
    self.timerResult = timerResult
    self.makeTransport = makeTransport
  }

  var ready: Bool {
    session != nil && membership != nil && membership == flow?.liveMembership
  }

  func diagnostics(for flow: CaregiverFlow) -> SyncDiagnostics? {
    isReady(for: flow) ? diagnostics : nil
  }

  func isReady(for flow: CaregiverFlow) -> Bool {
    self.flow === flow && ready
  }

  func start(flow: CaregiverFlow, member: CaregiverFlow.LiveMembership) async {
    do {
      guard let session = try await connect(flow, member), current(session), !Task.isCancelled,
        let transport
      else { return }
      suspend()
      let (stream, continuation) = AsyncStream<Void>.makeStream(
        bufferingPolicy: .bufferingNewest(1))
      wake = continuation
      await reload(session)
      _ = try? await publishWidget(session)
      guard current(session), !Task.isCancelled else { return }
      pass = Task { await self.process(stream, session: session) }
      listener = Task { await self.listen(transport, session: session) }
      continuation.yield(())
    } catch {
      diagnostics = SyncDiagnostics(lastErrorCode: "local", status: .failed)
    }
  }

  private typealias Member = CaregiverFlow.LiveMembership

  private func connect(_ flow: CaregiverFlow, _ member: Member) async throws -> SyncSession? {
    guard !Task.isCancelled, member == flow.liveMembership else { return nil }
    if let session, self.flow === flow, membership == member { return session }
    if session != nil || drain != nil {
      await stop()
      guard !Task.isCancelled, member == flow.liveMembership, drain == nil else { return nil }
      if let session { return self.flow === flow && membership == member ? session : nil }
    }
    let scope = member.scope
    guard let transport = makeTransport(scope, member.join) else { return nil }
    let session = try SyncSession.live(
      journal: flow.practiceJournal(for: member), transport: transport, scope: scope,
      caregiverID: member.join)
    self.flow = flow
    if !member.practice, let store {
      guard store.journal === session.journal, store.session == nil else {
        throw SyncSessionError.realDataBlocked
      }
      store.sharing = flow
      store.live = self
    }
    membership = member
    self.session = session
    self.transport = transport
    return session
  }

  func suspend() {
    wake?.finish()
    pass?.cancel()
    listener?.cancel()
    delayed?.cancel()
    wake = nil
    pass = nil
    listener = nil
    delayed = nil
    subscribed = false
    connectionError = nil
  }

  func stop() async {
    let old = session
    if store?.live === self { store?.resetLiveState() }
    session = nil
    membership = nil
    transport = nil
    suspend()
    entries = []
    diagnostics = nil
    // Scene, account and erase can all stop the same pass. Every caller needs its disk barrier.
    if let old {
      let previous = drain
      drain = Task {
        await previous?.value
        await old.invalidate()
      }
    }
    if let current = drain {
      await current.value
      if drain == current { drain = nil }
    }
  }

  private func finishEndedMembership(_ session: SyncSession) async {
    // Ending sharing cancels the foreground pass. Finish durable cleanup outside it.
    await Task {
      guard current(session), let membership, let flow else { return }
      await flow.finishEndedMembership(membership)
    }.value
  }

  private func current(_ candidate: SyncSession) -> Bool {
    ready && session === candidate
  }

}

extension PracticeLiveSync {
  func localSave() {
    guard ready, membership?.practice == false else { return }
    wake?.yield(())
  }

  func appendPractice(_ kind: CareEvent.Kind) async -> String? {
    guard let session, current(session), !SyncPolicy.realDataEnabled else { return nil }
    let event = CareEvent(kind: kind, by: session.caregiverID)
    do {
      guard case .saved = try await session.appendPractice(event), current(session) else {
        return nil
      }
      _ = try? await publishWidget(session)
      await reload(session, localWrite: event)
      guard current(session) else { return nil }
      wake?.yield(())
      return Self.practiceSaveMessage(for: kind, timer: await timerResult(event, entries))
    } catch {
      return current(session) ? "Couldn’t verify the practice entry on this iPhone." : nil
    }
  }

  func retry() async {
    guard let session, current(session) else { return }
    delayed?.cancel()
    if connectionError != nil, let transport {
      listener?.cancel()
      listener = Task { await self.listen(transport, session: session) }
    }

    wake?.yield(())
  }

  private func process(_ stream: AsyncStream<Void>, session: SyncSession) async {
    var delay = 1.0
    for await _ in stream {
      guard current(session), !Task.isCancelled else { return }
      delayed?.cancel()
      do {
        let verified = membership?.practice == false ? store?.verifiedLiveIDs : nil
        let result = try await session.synchronize(only: verified)
        if result.sharingEnded {
          await finishEndedMembership(session)
          continue
        }
        await reload(session)
        if current(session), !Task.isCancelled, !result.catchUpFailed {
          _ = try? await publishWidget(session)
          if current(session), flow?.membershipFailure?.offline == true {
            await Task { if current(session) { await flow?.checkMembership() } }.value
          }
        }
      } catch {
        guard current(session), !Task.isCancelled else { return }
        diagnostics = SyncDiagnostics(lastErrorCode: "local", status: .failed)
      }
      guard current(session), !Task.isCancelled else { return }
      if diagnostics?.lastErrorCode == SyncFailure.unauthorized.rawValue {
        // Confirm on a separate task: ending sharing cancels this pass before local cleanup finishes.
        await Task { if current(session) { await flow?.refresh() } }.value
        continue
      }
      if diagnostics?.lastErrorCode != nil && connectionError == nil {
        let seconds = delay + Double.random(in: 0...1)
        delayed = Task {
          do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
          if current(session) { wake?.yield(()) }
        }
        delay = min(delay * 2, 60)
      } else {
        delay = 1
      }
    }
  }

  private func listen(_ transport: any PracticeListeningTransport, session: SyncSession) async {
    var delay = 1.0
    while current(session), !Task.isCancelled {
      do {
        try await transport.listen(
          onSubscribed: { scope in try await self.connected(session, scope: scope) },
          onInsert: { scope, row in try await self.receive(row, scope: scope, session: session) })
      } catch {
        guard current(session), !Task.isCancelled else { return }
        subscribed = false
        connectionError = SyncFailure.classify(error)
        wake?.yield(())
        await reload(session)
        await Task { if current(session) { await flow?.checkMembership() } }.value
      }
      do {
        try await Task.sleep(for: .seconds(delay + Double.random(in: 0...1)))
      } catch { return }
      delay = min(delay * 2, 60)
    }
  }

  private func checkCallback(_ session: SyncSession, scope: SyncScope) throws {
    guard current(session), scope == membership?.scope
    else { throw CancellationError() }
  }

  private func publishWidget(_ session: SyncSession) async throws -> Bool {
    guard membership?.practice == true else {
      // A widget trusts this phone's snapshot up to these times, so the snapshot lands first.
      await store?.publisher.finishPublication()
      let known = try await session.knownTimes()
      guard current(session), let known, let membership else { return false }
      if try publishKnown(known, membership) { store?.publisher.reload() }
      return false
    }
    let state = try await session.practiceWidgetState()
    guard current(session), !Task.isCancelled, let membership else { return false }
    return try publish(state.events, membership, state.hasPendingUploads)
  }

  private func connected(_ session: SyncSession, scope: SyncScope) throws {
    try checkCallback(session, scope: scope)
    subscribed = true
    connectionError = nil
    wake?.yield(())
  }

  private func receive(_ row: SyncRow, scope: SyncScope, session: SyncSession) async throws {
    try checkCallback(session, scope: scope)
    // Rows arrive one at a time. A real pass reads whole requests, so no session looks half-done.
    guard scope.practice else {
      wake?.yield(())
      return
    }
    try await session.receive(row, scope: scope)
    guard current(session) else { throw CancellationError() }
    await reload(session)
    if current(session) { wake?.yield(()) }
  }

  @discardableResult
  private func reload(_ session: SyncSession, localWrite: CareEvent? = nil) async -> [CareEvent]? {
    do {
      let report = try await session.diagnostics()
      let state = try await session.snapshot()
      let events = try await session.liveEvents()
      guard current(session), let membership else { return nil }
      if !membership.practice {
        let changed = entries != events || diagnostics == nil
        entries = events
        await store?.applyLive(events, state: state)
        guard current(session), entries == events else { return nil }
        if changed { reconcileTimers(timerEvents(events, state: state), membership, nil) }
      } else {
        entries = events
        let scoped = timerEvents(events, state: state)
        let start = localWrite.flatMap { event in
          scoped.contains(event)
            ? FeedTimerPlan.Projection.localStart(after: event, in: scoped) : nil
        }
        reconcileTimers(scoped, membership, start)
      }
      let awaitingListener = !subscribed && report.status == .synced
      if report.lastErrorCode == nil && (connectionError != nil || awaitingListener) {
        diagnostics = SyncDiagnostics(
          lastSync: report.lastSync, pendingCount: report.pendingCount,
          localOnlyCount: report.localOnlyCount, heldCount: report.heldCount,
          integrityConflictCount: report.integrityConflictCount,
          lastErrorCode: connectionError?.rawValue,
          serverMaybePaused: connectionError == .unavailable,
          clockSkewWarning: report.clockSkewWarning,
          status: connectionError == nil ? .waiting : .failed)
      } else {
        diagnostics = report
      }
      return events
    } catch {
      if current(session) { diagnostics = SyncDiagnostics(lastErrorCode: "local", status: .failed) }
      return nil
    }
  }

  private func timerEvents(_ events: [CareEvent], state: SyncStateSnapshot) -> [CareEvent] {
    // The practice journal can retain old enrollments and offline samples.
    // Only confirmed or upload-eligible events belong to this enrollment.
    events.filter { state.pendingIDs.contains($0.id) || state.status(for: $0.id) == .synced }
  }

}

extension PracticeLiveSync {
  enum FetchResult { case newData, noData, failed }

  func fetch(flow: CaregiverFlow, upload: Bool = false) async -> FetchResult {
    do {
      guard let member = flow.liveMembership, let session = try await connect(flow, member) else {
        return .noData
      }
      let before = try await session.liveEvents()
      let result = try await withTaskCancellationHandler {
        try await session.synchronize(
          only: upload && !member.practice ? store?.verifiedLiveIDs : [])
      } onCancel: {
        Task { @MainActor in
          if self.session === session, self.listener == nil { await self.stop() }
        }
      }
      guard current(session), !Task.isCancelled else { return .noData }
      if result.sharingEnded {
        await finishEndedMembership(session)
        return .noData
      }
      if result.catchUpFailed {
        let error = try await session.diagnostics().lastErrorCode
        guard current(session), !Task.isCancelled else { return .noData }
        if error == SyncFailure.unauthorized.rawValue { flow.eligibleMembership = nil }
        return .failed
      }
      guard let after = await reload(session), current(session), !Task.isCancelled else {
        return .noData
      }
      let changed = try await publishWidget(session)
      guard current(session), !Task.isCancelled else { return .noData }
      return changed || before != after ? .newData : .noData
    } catch { return .failed }
  }
}
