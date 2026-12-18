import Core
import Foundation
import Observation

@MainActor @Observable
final class PracticeLiveSync {
  private(set) var diagnostics: SyncDiagnostics?
  private(set) var entries: [CareEvent] = []
  private(set) var saveMessage: String?
  private var session: SyncSession?
  private var membership: CaregiverFlow.LiveMembership?
  private weak var flow: CaregiverFlow?
  @ObservationIgnored private var pass: Task<Void, Never>?
  @ObservationIgnored private var listener: Task<Void, Never>?
  @ObservationIgnored private var delayed: Task<Void, Never>?
  @ObservationIgnored private var wake: AsyncStream<Void>.Continuation?
  @ObservationIgnored private var transport: SupabaseSyncTransport?
  private var connectionError: SyncFailure?
  private var subscribed = false

  var ready: Bool {
    session != nil && membership != nil && membership == flow?.liveMembership
  }

  func start(flow: CaregiverFlow, member: CaregiverFlow.LiveMembership) async {
    await stop()
    guard !Task.isCancelled, member == flow.liveMembership else { return }
    #if DEBUG && targetEnvironment(simulator)
      guard !QAHooks.enabled else { return }
    #endif
    guard let client = SyncClient.shared else { return }
    do {
      let scope = SyncScope(accountID: member.user, logID: member.log)
      let transport = SupabaseSyncTransport(client: client, scope: scope, caregiverID: member.join)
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
    await old?.invalidate()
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
        try await session.synchronize()
        await reload(session)
      } catch {
        guard current(session), !Task.isCancelled else { return }
        diagnostics = SyncDiagnostics(lastErrorCode: "local", status: .failed)
      }
      guard current(session), !Task.isCancelled else { return }
      if diagnostics?.lastErrorCode == SyncFailure.unauthorized.rawValue {
        await flow?.refresh()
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

  private func listen(_ transport: SupabaseSyncTransport, session: SyncSession) async {
    var delay = 1.0
    while current(session), !Task.isCancelled {
      do {
        try await transport.listen(
          onSubscribed: { _ in try await self.connected(session) },
          onInsert: { scope, row in try await self.receive(row, scope: scope, session: session) })
      } catch {
        guard current(session), !Task.isCancelled else { return }
        subscribed = false
        connectionError = error as? SyncFailure ?? .unavailable
        wake?.yield(())
        await reload(session)
      }
      do {
        try await Task.sleep(for: .seconds(delay + Double.random(in: 0...1)))
      } catch { return }
      delay = min(delay * 2, 60)
    }
  }

  private func connected(_ session: SyncSession) throws {
    guard current(session) else { throw CancellationError() }
    subscribed = true
    connectionError = nil
    wake?.yield(())
  }

  private func receive(_ row: SyncRow, scope: SyncScope, session: SyncSession) async throws {
    guard current(session) else { throw CancellationError() }
    try await session.receive(row, scope: scope)
    guard current(session) else { throw CancellationError() }
    await reload(session)
    wake?.yield(())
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

  func observeAccounts(flow: CaregiverFlow) async {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled { return }
    #endif
    guard let client = SyncClient.shared else { return }
    var previous = flow.currentUser
    for await _ in client.auth.authStateChanges {
      guard !Task.isCancelled else { return }
      if previous != flow.currentUser {
        previous = flow.currentUser
        await stop()
        await flow.refresh()
      }
    }
  }
}
