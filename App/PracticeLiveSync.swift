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
  private(set) var saveMessage: String?
  private var session: SyncSession?
  private var membership: CaregiverFlow.LiveMembership?
  private weak var flow: CaregiverFlow?
  @ObservationIgnored private var pass: Task<Void, Never>?
  @ObservationIgnored private var drain: Task<Void, Never>?
  @ObservationIgnored private var listener: Task<Void, Never>?
  @ObservationIgnored private var delayed: Task<Void, Never>?
  @ObservationIgnored private var wake: AsyncStream<Void>.Continuation?
  private let makeTransport: (SyncScope, UUID) -> (any PracticeListeningTransport)?
  @ObservationIgnored private var transport: (any PracticeListeningTransport)?
  private var connectionError: SyncFailure?
  private var subscribed = false

  init(makeTransport: @escaping (SyncScope, UUID) -> (any PracticeListeningTransport)?) {
    self.makeTransport = makeTransport
  }

  var ready: Bool {
    session != nil && membership != nil && membership == flow?.liveMembership
  }

  func start(flow: CaregiverFlow, member: CaregiverFlow.LiveMembership) async {
    await stop()
    guard !Task.isCancelled, member == flow.liveMembership else { return }
    let scope = SyncScope(accountID: member.user, logID: member.log)
    guard let transport = makeTransport(scope, member.join) else { return }
    do {
      let session = try SyncSession.live(
        journal: flow.practiceJournal(for: member), transport: transport, scope: scope,
        caregiverID: member.join)
      self.flow = flow
      self.membership = member
      self.session = session
      self.transport = transport
      let (stream, continuation) = AsyncStream<Void>.makeStream(
        bufferingPolicy: .bufferingNewest(1))
      wake = continuation
      await reload(session)
      guard current(session), !Task.isCancelled else { return }
      pass = Task { await self.process(stream, session: session) }
      listener = Task { await self.listen(transport, session: session) }
      continuation.yield(())
    } catch {
      diagnostics = SyncDiagnostics(lastErrorCode: "local", status: .failed)
    }
  }

  func stop() async {
    let old = session
    session = nil
    membership = nil
    wake?.finish()
    pass?.cancel()
    listener?.cancel()
    delayed?.cancel()
    wake = nil
    transport = nil
    pass = nil
    listener = nil
    delayed = nil
    entries = []
    saveMessage = nil
    diagnostics = nil
    connectionError = nil
    subscribed = false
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

  private func current(_ candidate: SyncSession) -> Bool {
    ready && session === candidate
  }

  func addPracticeEntry() async {
    guard let session, current(session), !SyncPolicy.realDataEnabled else { return }
    let event = CareEvent(kind: .diaper(.wet), by: session.caregiverID)
    do {
      guard case .saved = try await session.appendPractice(event), current(session) else { return }
      saveMessage = "Wet diaper saved on this iPhone."
      await reload(session)
      if current(session) { wake?.yield(()) }
    } catch {
      if current(session) { saveMessage = "Couldn’t verify the practice entry on this iPhone." }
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
        let state = try await session.synchronize()
        if state.sharingEnded {
          guard current(session), let membership, let flow else { return }
          // Ending sharing cancels the pass. Finish the durable cleanup outside it.
          await Task { await flow.finishEndedMembership(membership) }.value
          continue
        }
        await reload(session)
      } catch {
        guard current(session), !Task.isCancelled else { return }
        diagnostics = SyncDiagnostics(lastErrorCode: "local", status: .failed)
      }
      guard current(session), !Task.isCancelled else { return }
      if diagnostics?.lastErrorCode == SyncFailure.unauthorized.rawValue {
        // Confirm on a separate task: ending sharing cancels this pass before local cleanup finishes.
        await Task { [weak flow] in await flow?.refresh() }.value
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
        connectionError = error as? SyncFailure ?? .unavailable
        wake?.yield(())
        await reload(session)
        if current(session) {
          await Task { [weak flow] in await flow?.checkMembership() }.value
        }
      }
      do {
        try await Task.sleep(for: .seconds(delay + Double.random(in: 0...1)))
      } catch { return }
      delay = min(delay * 2, 60)
    }
  }

  private func checkCallback(_ session: SyncSession, scope: SyncScope) throws {
    guard current(session), scope.accountID == membership?.user, scope.logID == membership?.log
    else { throw CancellationError() }
  }

  private func connected(_ session: SyncSession, scope: SyncScope) throws {
    try checkCallback(session, scope: scope)
    subscribed = true
    connectionError = nil
    wake?.yield(())
  }

  private func receive(_ row: SyncRow, scope: SyncScope, session: SyncSession) async throws {
    try checkCallback(session, scope: scope)
    try await session.receive(row, scope: scope)
    guard current(session) else { throw CancellationError() }
    await reload(session)
    if current(session) { wake?.yield(()) }
  }

  private func reload(_ session: SyncSession) async {
    do {
      let events = try await session.liveEvents()
      let report = try await session.diagnostics()
      guard current(session) else { return }
      entries = events
      if connectionError != nil || (!subscribed && report.status == .synced) {
        diagnostics = SyncDiagnostics(
          lastSync: report.lastSync, pendingCount: report.pendingCount, heldCount: report.heldCount,
          integrityConflictCount: report.integrityConflictCount,
          lastErrorCode: connectionError?.rawValue,
          serverMaybePaused: connectionError == .unavailable,
          clockSkewWarning: report.clockSkewWarning,
          status: connectionError == nil ? .waiting : .failed)
      } else {
        diagnostics = report
      }
    } catch {
      if current(session) { diagnostics = SyncDiagnostics(lastErrorCode: "local", status: .failed) }
    }
  }

}
