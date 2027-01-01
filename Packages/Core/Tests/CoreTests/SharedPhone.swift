#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  /// A phone in a shared log.
  struct SharedPhone {
    let url: URL
    let journal: Journal
    let live: SyncSession
    let join = UUID()
    let scope: SyncScope
    private let clock: Date

    init(
      at url: URL, store: RealStore, logID: UUID, clock: Date = noon,
      before: (Journal) async throws -> Void = { _ in }
    ) async throws {
      (self.url, self.clock) = (url, clock)
      journal = Journal(url: url, now: { clock })
      scope = SyncScope(accountID: UUID(), logID: logID)
      live = try .live(journal: journal, transport: store, scope: scope, caregiverID: join)
      try await before(journal)
      let summary = try await journal.joinSummary()
      try await journal.finishJoin(
        logID: logID, joinID: join, choice: .add, summary: summary,
        arrived: store.arrived, scope: scope)
    }

    /// The app after a restart: only what is on disk.
    func restarted(_ store: RealStore) throws -> (journal: Journal, live: SyncSession) {
      let journal = Journal(url: url, now: { [clock] in clock })
      return try (
        journal,
        .live(journal: journal, transport: store, scope: scope, caregiverID: join)
      )
    }

    func receipt() async throws -> JoinReceipt {
      try #require(try await journal.joinReceipt(logID: scope.logID, joinID: join, scope: scope))
    }

    @discardableResult
    func log(_ minutes: Double, _ kind: CareEvent.Kind) async throws -> UUID {
      let event = CareEvent(date: noon + minutes * 60, kind: kind, by: join)
      #expect(try await journal.append(event) == .saved)
      return event.id
    }

    /// As versions with a pumping timer wrote it.
    func logOld(_ minutes: Double, _ kind: CareEvent.Kind) async throws -> UUID {
      let event = CareEvent(date: noon + minutes * 60, kind: kind, by: join)
      try await journal.appendUnchecked(event)
      return event.id
    }

    /// The sync record as an older build left it.
    func rewriteState(_ change: (inout [String: Any]) -> Void) throws {
      try rewrite("live-log-", change)
    }

    private func rewrite(_ prefix: String, _ change: (inout [String: Any]) -> Void) throws {
      let folder = url.deletingLastPathComponent()
      let name = try #require(
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
          .first { $0.hasPrefix(prefix) })
      let file = folder.appendingPathComponent(name)
      var state = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
      change(&state)
      try JSONSerialization.data(withJSONObject: state).write(to: file)
    }

    func snapshot(_ preference: EstimatePreference) async throws -> WidgetSnapshot {
      WidgetSnapshot(
        summary: Summary(events: try await journal.load()), generatedAt: noon,
        preference: preference, calendar: .current, volumeUnit: .fluidOunces)
    }

    /// What the app leaves for its widget: written with each snapshot, and after a sync.
    func saved(
      _ preference: EstimatePreference
    ) async throws -> (phone: PhoneWidgetState, known: (upload: UUID?, shared: UUID?)?) {
      let events = try await journal.load()
      let phone = PhoneWidgetState(
        summary: Summary(events: events), revision: events.revision, estimate: preference,
        volumeUnit: .fluidOunces)
      return (phone, try await live.knownWidget())
    }
  }

  extension WidgetSnapshot {
    /// What the widget of a phone with its app closed shows now.
    static func closed(
      _ left: (phone: PhoneWidgetState, known: (upload: UUID?, shared: UUID?)?),
      _ store: RealStore, local: Self?
    ) async throws -> Self {
      try #require(
        showing(
          await store.widget(), known: left.known?.upload, shared: left.known?.shared,
          local: local, phone: left.phone))
    }
  }

  /// All a widget draws. `recent` only stands in for missing marks.
  struct DrawnWidget: Equatable {
    let running: Date?
    let side: Side?
    let lastFeed: WidgetSnapshot.LastFeed?
    let times: [Date?]
    let diaper: DiaperKind?
    let marks: [WidgetSnapshot.Mark]
    let estimate: Date?
    /// Now, and while the app stays closed.
    let totals: [WidgetSnapshot.Totals?]
    let unit: VolumeUnit?

    init(_ snapshot: WidgetSnapshot) {
      running = snapshot.runningFeedStart
      side = snapshot.runningFeedSide
      lastFeed = snapshot.lastFeed
      times = [snapshot.lastFeedStart, snapshot.lastDiaper]
      diaper = snapshot.lastDiaperKind
      marks = snapshot.visibleMarks(now: noon)
      estimate = snapshot.nextFeedAround
      totals = [0, 60, 300, 600, 719].map { snapshot.totals(now: noon + $0 * 60) }
      unit = snapshot.volumeUnit
    }
  }
#endif
