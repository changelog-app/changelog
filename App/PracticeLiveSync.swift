import Core
import Foundation
import Observation

protocol PracticeListeningTransport: LiveSyncTransport {
  func listen(
    onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
    onInsert: @escaping @Sendable (SyncScope) async throws -> Void
  ) async throws
}

@MainActor @Observable
final class PracticeLiveSync {
  private var sharingHistory = SharingHistory()
  var diagnostics: SyncDiagnostics? { sharingHistory.diagnostics }
  private(set) var entries: [CareEvent] = []
  private var session: SyncSession?
  private var membership: CaregiverFlow.LiveMembership?
  private(set) weak var flow: CaregiverFlow?
  weak var store: QuickLogStore?
  @ObservationIgnored private var pass: Task<Void, Never>?
  @ObservationIgnored private var drain: Task<Void, Never>?
  @ObservationIgnored private var listener: Task<Void, Never>?
  @ObservationIgnored private var delayed: Task<Void, Never>?
  @ObservationIgnored private var wake: AsyncStream<Void>.Continuation?
  @ObservationIgnored var uploadTime: UploadTime.Request = { _ in {} }
  @ObservationIgnored var erasing: @MainActor () -> Bool = { PhoneErase.blocked }
  @ObservationIgnored var prepareJournal: @MainActor (Journal) async throws -> Void = {
    try await CareJournal.prepareForEdits($0)
  }
  private let makeTransport: (SyncScope, UUID) -> (any PracticeListeningTransport)?
  @ObservationIgnored private var transport: (any PracticeListeningTransport)?
  private var connectionError: SyncFailure?
  private var subscribed = false
  typealias Publisher = ([CareEvent], CaregiverFlow.LiveMembership, Bool) throws -> Bool
  private let publish: Publisher
  typealias KnownPublisher = (
    (times: WidgetSnapshot, shared: UUID?), CaregiverFlow.LiveMembership
  ) throws -> Bool
  private let publishKnown: KnownPublisher
  typealias TimerProjection = ([CareEvent], CaregiverFlow.LiveMembership, UUID?) -> Void
  private let reconcileTimers: TimerProjection

  init(
    publish: @escaping Publisher = { _, _, _ in false },
    publishKnown: @escaping KnownPublisher = { _, _ in false },
    reconcileTimers: @escaping TimerProjection = { _, _, _ in },
    makeTransport: @escaping (SyncScope, UUID) -> (any PracticeListeningTransport)?
  ) {
    self.publish = publish
    self.publishKnown = publishKnown
    self.reconcileTimers = reconcileTimers
    self.makeTransport = makeTransport
  }

  var ready: Bool { session != nil && membership != nil && membership == flow?.liveMembership }

  func diagnostics(for flow: CaregiverFlow) -> SyncDiagnostics? {
    isReady(for: flow) ? diagnostics : nil
  }

  func history(for flow: CaregiverFlow, member: CaregiverFlow.LiveMembership) -> SharingHistory? {
    self.flow === flow && membership == member ? sharingHistory : nil
  }

  func isReady(for flow: CaregiverFlow) -> Bool { self.flow === flow && ready }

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
      sharingHistory.recordLocalFailure()
    }
  }

  private typealias Member = CaregiverFlow.LiveMembership
  private func connect(_ flow: CaregiverFlow, _ member: Member) async throws -> SyncSession? {
    guard !erasing(), !Task.isCancelled, member == flow.liveMembership else { return nil }
    if let session, self.flow === flow, membership == member { return session }
    if session != nil || drain != nil {
      await stop()
      guard !erasing(), !Task.isCancelled, member == flow.liveMembership, drain == nil
      else { return nil }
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
    sharingHistory = SharingHistory()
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
    !erasing() && ready && session === candidate
  }

}

extension PracticeLiveSync {
  func localSave() {
    guard ready, membership?.practice == false else { return }
    // Off screen nobody listens: the save finished after the app left.
    if let wake { wake.yield(()) } else { uploadOffScreen() }
  }

  @discardableResult
  func appendPractice(_ kind: CareEvent.Kind) async -> Bool {
    guard let session, current(session), !SyncPolicy.realDataEnabled else { return false }
    let event = CareEvent(kind: kind, by: session.caregiverID)
    guard case .saved = try? await session.appendPractice(event), current(session) else {
      return false
    }
    _ = try? await publishWidget(session)
    await reload(session, localWrite: event)
    guard current(session) else { return false }
    wake?.yield(())
    return true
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
        await reload(session, passCompleted: true)
        if current(session), !Task.isCancelled, !result.catchUpFailed {
          _ = try? await publishWidget(session)
          if current(session), flow?.membershipFailure != nil {
            await Task { if current(session) { await flow?.checkMembership() } }.value
          }
        }
      } catch {
        guard current(session), !Task.isCancelled else { return }
        sharingHistory.recordLocalFailure()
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
          onInsert: { scope in try await self.ring(session, scope: scope) })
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
      let known = try await session.knownWidget()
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

  private func ring(_ session: SyncSession, scope: SyncScope) throws {
    try checkCallback(session, scope: scope)
    wake?.yield(())
  }

  @discardableResult
  private func reload(
    _ session: SyncSession, localWrite: CareEvent? = nil, passCompleted: Bool = false
  ) async -> [CareEvent]? {
    var lastRead: SyncDiagnostics?
    do {
      let report = try await session.diagnostics()
      guard current(session) else { return nil }
      lastRead = report
      if passCompleted {
        sharingHistory.passFailure = report.lastErrorCode.flatMap(SyncFailure.init(rawValue:))
      }
      // Events first: a save in between is then in the snapshot, never lost from both.
      let history = try await session.liveHistory()
      let events = history.events
      let state = try await session.snapshot()
      guard current(session), let membership else { return nil }
      if !membership.practice {
        let changed = entries != events || diagnostics == nil
        entries = events
        await store?.applyLive(history, state: state)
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
        sharingHistory.diagnostics = SyncDiagnostics(
          lastSync: report.lastSync, pendingCount: report.pendingCount,
          heldCount: report.heldCount,
          integrityConflictCount: report.integrityConflictCount,
          lastErrorCode: connectionError?.rawValue,
          serverMaybePaused: connectionError == .unavailable,
          clockSkewWarning: report.clockSkewWarning,
          status: connectionError == nil ? .waiting : .failed)
      } else {
        sharingHistory.diagnostics = report
      }
      sharingHistory.known = true
      return events
    } catch {
      if current(session) { sharingHistory.recordLocalFailure(lastRead) }
      return nil
    }
  }
}
extension PracticeLiveSync {
  func fetch(flow: CaregiverFlow) async -> FetchResult {
    do {
      guard let member = flow.liveMembership, let session = try await connect(flow, member)
      else { return .noData }
      if !member.practice { try await prepareJournal(session.journal) }
      let before = try await session.liveEvents()
      guard current(session), !Task.isCancelled else { return .noData }
      // From disk: a silent launch never opened the store. A save still running isn't verified yet.
      let saved = store.map {
        $0.phase == .working ? $0.verifiedLiveIDs : $0.verifiedLiveIDs(in: before)
      }
      let result = try await session.synchronize(
        only: member.practice ? [] : saved ?? [], cancelPassOnCancellation: true)
      guard current(session), !Task.isCancelled else { return .noData }
      if result.sharingEnded {
        await finishEndedMembership(session)
        return .noData
      }
      if result.catchUpFailed {
        let error = try await session.diagnostics().lastErrorCode
        guard current(session), !Task.isCancelled else { return .noData }
        sharingHistory.passFailure = error.flatMap(SyncFailure.init(rawValue:))
        if error == SyncFailure.unauthorized.rawValue { flow.eligibleMembership = nil }
        return .failed
      }
      guard let after = await reload(session, passCompleted: true), current(session),
        !Task.isCancelled
      else {
        return .noData
      }
      let changed = try await publishWidget(session)
      guard current(session), !Task.isCancelled else { return .noData }
      return changed || before != after ? .newData : .noData
    } catch { return .failed }
  }
}
