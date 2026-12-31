import Foundation
import Testing

@testable import Core

/// What a widget shows after asking about an encrypted log (ADR 0028, "Widgets").
struct WidgetSnapshotLogTests {
  private static let noon = Date(timeIntervalSince1970: 1_767_614_400)
  private let known = UUID()
  private let newer = UUID()
  private let mine = [CareEvent(date: noon - 7200, kind: .diaper(.wet))]
  private let theirs = [CareEvent(date: noon - 600, kind: .diaper(.dirty))]

  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }

  private func snapshot(_ events: [CareEvent]) -> WidgetSnapshot {
    WidgetSnapshot(
      summary: Summary(events: events), generatedAt: Self.noon, preference: .off,
      calendar: calendar)
  }

  private func answer(_ upload: UUID?, box: Bool = true) -> LogWidgetAnswer {
    LogWidgetAnswer(
      upload: upload, uploadedAt: upload == nil ? nil : Self.noon,
      content: box
        ? WidgetContent(events: mine + theirs, now: Self.noon, calendar: calendar) : nil)
  }

  /// - Parameter unsent: Something here that the log didn't have at the last catch-up.
  private func shown(
    _ answer: LogWidgetAnswer?, events: [CareEvent]? = nil, unsent: Bool = false,
    lost: Bool = false
  ) -> WidgetSnapshot? {
    let events = events ?? mine
    let phone = PhoneWidgetState(
      summary: Summary(events: events), revision: events.revision, estimate: .off,
      volumeUnit: .milliliters)
    return .showing(
      answer, known: known, shared: unsent ? nil : events.revision,
      local: lost ? nil : snapshot(events), phone: phone)
  }

  /// What this phone knows, without totals.
  private var hidden: WidgetSnapshot {
    var snapshot = snapshot(mine)
    snapshot.countsFrom = nil
    return snapshot
  }

  @Test func noAnswerShowsThisPhone() {
    #expect(shown(nil) == snapshot(mine))
    #expect(shown(answer(nil, box: false)) == snapshot(mine))
  }

  @Test func theSameUploadShowsThisPhone() {
    #expect(shown(answer(known)) == snapshot(mine))
  }

  @Test func aNewerUploadWithABoxShowsTheBox() throws {
    let snapshot = try #require(shown(answer(newer)))
    #expect(snapshot.lastDiaper == theirs[0].date)
    #expect(snapshot.lastDiaperKind == .dirty)
    #expect(snapshot.generatedAt == Self.noon)
    #expect(snapshot.countsFrom != nil)
  }

  @Test func aNewerUploadWithoutABoxHidesTotals() {
    #expect(shown(answer(newer, box: false)) == hidden)
    #expect(hidden != snapshot(mine))
  }

  @Test func somethingUnsentHereKeepsThisPhone() {
    #expect(shown(answer(newer), unsent: true) == hidden)
    #expect(shown(answer(known), unsent: true) == snapshot(mine))
  }

  @Test func aTimerRunningHereStays() throws {
    let start = CareEvent(date: Self.noon - 300, kind: .nursingStart(side: .left))
    let snapshot = try #require(shown(answer(newer), events: mine + [start]))
    #expect(snapshot.runningFeedStart == start.date)
    #expect(snapshot.runningFeedSide == .left)
    #expect(snapshot.lastDiaper == theirs[0].date)
  }

  @Test func aBoxStandsInForALostSnapshot() {
    #expect(shown(answer(known), lost: true)?.lastDiaper == theirs[0].date)
    #expect(shown(answer(newer, box: false), lost: true) == nil)
  }
}
