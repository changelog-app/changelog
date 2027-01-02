import Foundation
import Testing

@testable import Core

/// Reports say that something was saved and when, never what. So no kind may look different in them.
struct ReportKindTests {
  private static let base = Date(timeIntervalSince1970: 1_780_000_000)

  private struct Look: Equatable {
    let steps: [String]
    init(_ times: StepTimes) {
      let all = times.result().steps
      steps = all.map { step in
        let sizes = step.sizes.map { "\($0.key.rawValue) \($0.key.rounded($0.value))" }.sorted()
        return "\(step.parent ?? -1) \(step.name.rawValue) \(sizes)"
      }
    }
  }

  private func look(
    after first: [CareEvent.Kind] = [.bottle(amount: nil)],
    _ save: @Sendable (isolated Journal, [CareEvent]) throws -> Void
  ) async throws -> Look {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let journal = Journal(url: root.appending(path: "events.jsonl"))
    let events = first.enumerated().map {
      CareEvent(date: Self.base + Double($0.offset) * 7_200, kind: $0.element)
    }
    for event in events { try await journal.append(event) }
    let times = StepTimes(.saveFromDrawer)
    try await StepTimes.$place.withValue(.init(times: times, step: nil)) {
      try await Self.run(journal, events, save)
    }
    return Look(times)
  }

  private static func run(
    _ journal: isolated Journal, _ events: [CareEvent],
    _ save: @Sendable (isolated Journal, [CareEvent]) throws -> Void
  ) throws {
    try save(journal, events)
    _ = journal.timeline(of: try journal.load())
  }

  @Test func everyKindIsSavedInTheSameSteps() async throws {
    let now = Self.base + 86_400
    let plain = try await look { journal, _ in
      try journal.append(CareEvent(date: now, kind: .diaper(.wet)))
    }
    #expect(plain.steps.contains { $0.contains("write entry") })
    let others: [CareEvent.Kind] = [
      .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula),
      .pump(amount: Volume(value: 90, unit: .milliliters), duration: 900),
      .growth(GrowthMeasurement(weight: Weight(value: 4, unit: .kilograms))),
      .note(String(repeating: "🍼", count: NoteText.maxLength)),
    ]
    for kind in others {
      let other = try await look { journal, _ in
        try journal.append(CareEvent(date: now, kind: kind))
      }
      #expect(other == plain, "\(kind)")
    }
    let stop = try await look(after: [.nursingStart(side: .left)]) { journal, events in
      try journal.append(CareEvent(date: now, kind: .nursingStop(startID: events[0].id)))
    }
    #expect(stop == plain)
    // Two lines in one write, which puts the whole file there again.
    let past = try await look { journal, _ in
      let start = CareEvent(date: now - 900, kind: .nursingStart(side: .right))
      try journal.appendPastFeed(
        start: start, stop: CareEvent(date: now, kind: .nursingStop(startID: start.id)))
    }
    #expect(past == plain)
  }

  /// A save without an upload can only be a running timer, and one on Trends a measurement.
  @Test func whatWouldTellItsKindIsUnsaid() {
    let start = CareEvent(date: Self.base, kind: .nursingStart(side: .left))
    let change = CareEvent(
      date: Self.base + 60, kind: .nursingSwitch(startID: start.id, side: .right))
    let stop = CareEvent(date: Self.base + 600, kind: .nursingStop(startID: start.id))
    let undone = CareEvent(date: Self.base + 660, kind: .stopUndone(stopID: stop.id))
    let removed = CareEvent(
      date: Self.base + 120, kind: .correction(entryID: start.id, replacement: nil))
    let diaper = CareEvent(date: Self.base + 30, kind: .diaper(.wet))
    let growth = CareEvent(
      date: Self.base, kind: .growth(.init(weight: Weight(value: 4, unit: .kilograms))))
    let gone = CareEvent(
      date: Self.base + 60, kind: .correction(entryID: growth.id, replacement: nil))
    let isUnsaid = { (events: [CareEvent]) in Timeline(events: events).isUnsaid(events.last!) }
    #expect(isUnsaid([start]))
    #expect(isUnsaid([start, change]))
    #expect(isUnsaid([start, removed]))
    #expect(isUnsaid([start, change, stop, undone]))
    #expect(isUnsaid([growth]))
    #expect(isUnsaid([growth, gone]))
    #expect(!isUnsaid([start, diaper]))
    #expect(!isUnsaid([start, change, stop]))
  }
}
