#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  /// A phone in a shared log, its clock at noon.
  struct SharedPhone {
    let url: URL
    let journal: Journal
    let live: SyncSession
    let join = UUID()

    init(at url: URL, store: RealStore, logID: UUID) async throws {
      self.url = url
      journal = Journal(url: url, now: { noon })
      let scope = SyncScope(accountID: UUID(), logID: logID, practice: false)
      live = try .live(journal: journal, transport: store, scope: scope, caregiverID: join)
      let summary = try await journal.joinSummary()
      try await journal.finishJoin(
        logID: logID, joinID: join, choice: .add, summary: summary, lines: [], scope: scope)
    }

    @discardableResult
    func log(_ minutes: Double, _ kind: CareEvent.Kind) async throws -> UUID {
      let event = CareEvent(date: noon + minutes * 60, kind: kind, by: join)
      #expect(try await journal.append(event) == .saved)
      return event.id
    }

    /// The sync record as an older build left it.
    func rewriteState(_ change: (inout [String: Any]) -> Void) throws {
      let folder = url.deletingLastPathComponent()
      let name = try #require(
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
          .first { $0.hasPrefix("live-real-") })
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
    ) async throws -> (phone: PhoneWidgetState, known: (times: WidgetSnapshot, shared: UUID?)?) {
      let events = try await journal.load()
      let phone = PhoneWidgetState(
        summary: Summary(events: events), revision: events.revision, estimate: preference,
        volumeUnit: .fluidOunces)
      return (phone, try await live.knownWidget())
    }
  }

  /// All a widget draws. `recent` only stands in for missing marks.
  struct DrawnWidget: Equatable {
    let running: [Date?]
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
      running = [snapshot.runningFeedStart, snapshot.runningPumpStart]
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
