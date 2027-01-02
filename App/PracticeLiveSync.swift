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
  /// Up to a second more, so phones that lost the server together don't return together.
  @ObservationIgnored var pause: @MainActor (Double) async throws -> Void = {
    try await Task.sleep(for: .seconds($0 + Double.random(in: 0...1)))
  }
  @ObservationIgnored var confirmLimit = Duration.seconds(10)
  @ObservationIgnored var prepareJournal: @MainActor (Journal) async throws -> Void = {
    try await CareJournal.prepareForEdits($0)
  }
  private let makeTransport: (CaregiverFlow, SyncScope) -> (any PracticeListeningTransport)?
  @ObservationIgnored private var transport: (any PracticeListeningTransport)?
  private var subscribed = false
  typealias KnownPublisher = (KnownWidget, CaregiverFlow.LiveMembership) throws -> Bool
  private let publishKnown: KnownPublisher

  init(
    publishKnown: @escaping KnownPublisher = { _, _ in false },
    makeTransport: @escaping (CaregiverFlow, SyncScope) -> (any PracticeListeningTransport)?
  ) {
    self.publishKnown = publishKnown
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
      await showInWidgets(session)
      guard current(session), !Task.isCancelled else { return }
      pass = Task { await self.process(stream, session: session) }
      listener = Task { await self.listen(transport, session: session) }
      continuation.yield(())
    } catch {
      Report.problem(.syncPass, error)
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
    guard let transport = makeTransport(flow, scope) else { return nil }
    let session = try SyncSession.live(
      journal: flow.practiceJournal(for: member), transport: transport, scope: scope,
      caregiverID: member.join)
    self.flow = flow
    if let store {
      guard store.journal === session.journal, store.session == nil else {
        throw SyncSessionError.realDataBlocked
      }
      store.sharing = flow
      store.live = self
    }
    membership = member
    self.session = session
    self.transport = transport
    flow.catchUp = { [weak self] in try await self?.catchUp(session) }
    flow.retrySync = { [weak self] in await self?.retry() }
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

  func current(_ candidate: SyncSession) -> Bool {
    !erasing() && ready && session === candidate
  }
}

extension PracticeLiveSync {
  func localSave() {
    guard ready else { return }
    // Off screen nobody listens: the save finished after the app left.
    if let wake { wake.yield(()) } else { uploadOffScreen() }
  }

  func retry() async {
    guard let session, current(session) else { return }
    delayed?.cancel()
    if !subscribed, let transport {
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
      let began = ContinuousClock.now
      var summaryPending = false
      do {
        let result = try await pass(session)
        if result.sharingEnded {
          await finishEndedMembership(session)
          continue
        }
        summaryPending = result.summaryPending
        if current(session), !Task.isCancelled, !result.catchUpFailed {
          await showInWidgets(session)
          if current(session), flow?.membershipFailure != nil {
            await Task { if current(session) { await flow?.checkMembership() } }.value
          }
        }
      } catch {
        guard current(session), !Task.isCancelled else { return }
        Report.problem(.syncPass, error)
        sharingHistory.recordLocalFailure()
      }
      guard current(session), !Task.isCancelled else { return }
      if diagnostics?.lastErrorCode == SyncFailure.unauthorized.rawValue {
        await confirmMembership(session)
        guard current(session), !Task.isCancelled else { return }
      }
      let error = diagnostics?.lastErrorCode
      let failed = error != nil || summaryPending
      let failure = error.flatMap(SyncFailure.init(rawValue:))
      if failure == .limitReached {
        sleep(60, session: session)
      } else if failure?.needsSomeone == true {
        // Asking again changes nothing. A scan, an update, Retry or opening the app does.
      } else if failed || !subscribed {
        // Nobody rings without a live connection. Look for the others' entries anyway.
        let look = max(0, 10 - (ContinuousClock.now - began) / .seconds(1))
        let seconds = subscribed ? delay : failed ? min(delay, look) : look
        sleep(seconds, session: session)
      }
      delay = failed ? min(delay * 2, 60) : 1
    }
  }

  private func sleep(_ seconds: Double, session: SyncSession) {
    delayed = Task {
      do { try await pause(seconds) } catch { return }
      if current(session), !Task.isCancelled { wake?.yield(()) }
    }
  }

  /// Loads what is new and sends nothing.
  private func catchUp(_ session: SyncSession) async throws {
    guard current(session) else { throw SyncFailure.unavailable }
    let result = try await session.synchronize(readsOnly: true)
    guard current(session), !result.catchUpFailed || result.sharingEnded else {
      throw SyncFailure.unavailable
    }
    await reload(session)
  }

  private func listen(_ transport: any PracticeListeningTransport, session: SyncSession) async {
    var delay = 1.0
    var misses = 0
    while current(session), !Task.isCancelled {
      do {
        try await transport.listen(
          onSubscribed: { scope in try await self.connected(session, scope: scope) },
          onInsert: { scope in try await self.ring(session, scope: scope) })
      } catch {
        guard current(session), !Task.isCancelled else { return }
        // A drop can mean a real outage: find out at once. A failed attempt says nothing new.
        if subscribed {
          (delay, misses) = (1, 0)
          wake?.yield(())
        }
        misses += 1
        // An outage shows in the passes. That the server answers them and never rings is news.
        if misses > 2, diagnostics?.lastErrorCode == nil { Report.problem(.listen, error) }
        subscribed = false
      }
      do { try await pause(delay) } catch { return }
      delay = min(delay * 2, 60)
    }
  }

  private func checkCallback(_ session: SyncSession, scope: SyncScope) throws {
    guard current(session), scope == membership?.scope
    else { throw CancellationError() }
  }

  func publishWidget(_ session: SyncSession) async throws {
    // A widget trusts this phone's snapshot up to these times, so the snapshot lands first.
    await store?.publisher.finishPublication()
    let known = try await session.knownWidget()
    guard current(session), let known, let membership else { return }
    if try publishKnown(known, membership) { store?.publisher.reload() }
  }

  private func connected(_ session: SyncSession, scope: SyncScope) throws {
    try checkCallback(session, scope: scope)
    subscribed = true
    wake?.yield(())
  }

  private func ring(_ session: SyncSession, scope: SyncScope) throws {
    try checkCallback(session, scope: scope)
    wake?.yield(())
  }

  @discardableResult
  func reload(_ session: SyncSession, passCompleted: Bool = false) async -> [CareEvent]? {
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
      let state = try await Report.timed(.readSyncState) { try await session.snapshot() }
      guard current(session) else { return nil }
      entries = events
      await store?.applyLive(history, state: state)
      guard current(session), entries == events else { return nil }
      sharingHistory.diagnostics = report
      sharingHistory.known = true
      return events
    } catch {
      if current(session), !Task.isCancelled {
        Report.problem(.readJournal, error)
        sharingHistory.recordLocalFailure(lastRead)
      }
      return nil
    }
  }
}
extension PracticeLiveSync {
  func fetch(flow: CaregiverFlow) async -> FetchResult {
    Report.note(.syncStarted)
    return await Report.whole(.sync) {
      let result = await fetchOnce(flow: flow)
      says(result == .failed ? .failed : nil)
      return result
    }
  }

  private func fetchOnce(flow: CaregiverFlow) async -> FetchResult {
    do {
      guard let member = flow.liveMembership, let session = try await connect(flow, member)
      else { return .noData }
      try await prepareJournal(session.journal)
      let before = try await session.liveEvents()
      guard current(session), !Task.isCancelled else { return .noData }
      // From disk: a silent launch never opened the store. A save still running isn't verified yet.
      let saved = store.map {
        $0.phase == .working ? $0.verifiedLiveIDs : $0.verifiedLiveIDs(in: before)
      }
      let result = try await session.synchronize(
        only: saved ?? [], cancelPassOnCancellation: true)
      guard current(session), !Task.isCancelled else { return .noData }
      if result.sharingEnded {
        await finishEndedMembership(session)
        return .noData
      }
      if result.catchUpFailed {
        let error = try await session.diagnostics().lastErrorCode
        guard current(session), !Task.isCancelled else { return .noData }
        sharingHistory.passFailure = error.flatMap(SyncFailure.init(rawValue:))
        guard error == SyncFailure.unauthorized.rawValue else { return .failed }
        if wake == nil {
          flow.eligibleMembership = nil
        } else {
          // The app is open. Without its membership the loop would stop, too.
          await confirmMembership(session)
          if current(session) { wake?.yield(()) }
        }
        return .failed
      }
      guard let after = await reload(session, passCompleted: true), current(session),
        !Task.isCancelled
      else {
        return .noData
      }
      try await publishWidget(session)
      guard current(session), !Task.isCancelled else { return .noData }
      return before != after ? .newData : .noData
    } catch {
      Report.problem(.syncPass, error)
      return .failed
    }
  }
}
