import Foundation
import Testing

@testable import Core

struct ReplayEndsTests {
  private let start = Date(timeIntervalSince1970: 1_797_000_000)

  private func id(_ number: Int) -> UUID {
    UUID(uuidString: "00000000-0000-4000-8000-" + String(format: "%012d", number)) ?? UUID()
  }

  private func bottle(_ amount: Double) -> Entry {
    .bottle(date: start, amount: Volume(value: amount, unit: .milliliters))
  }

  private var root: CareEvent {
    CareEvent(
      id: id(0), date: start,
      kind: .bottle(amount: Volume(value: 60, unit: .milliliters)), hlc: HLC(wall: 1, counter: 0))
  }

  private func correction(
    _ number: Int, _ replacement: Entry?, seeing observed: [Int] = []
  ) -> CareEvent {
    CareEvent(
      id: id(number), date: start,
      kind: .correction(
        entryID: id(0), replacement: replacement, observed: observed.map { id($0) }),
      hlc: HLC(wall: Int64(1 + number), counter: 0))
  }

  /// The same result in several orders of arrival.
  private func shown(_ corrections: [CareEvent]) throws -> Entry? {
    var random = SeededGenerator(seed: 934)
    let events = [root] + corrections
    let expected = Timeline(events: events).entries
    #expect(Timeline(events: events.reversed()).entries == expected)
    for _ in 0..<3 {
      #expect(Timeline(events: events.shuffled(using: &random)).entries == expected)
    }
    return expected.first?.value
  }

  private func foldCount(_ corrections: [CareEvent]) throws -> Int? {
    let histories = Timeline.index([root] + corrections).histories
    return EntryReplay(try #require(histories[id(0)]), nowMs: nil).foldCount()
  }

  @Test func correctionsThatListThemselves() throws {
    #expect(try shown([correction(1, nil, seeing: [0, 1])]) == nil)
    #expect(try shown([correction(1, bottle(90), seeing: [0, 1])]) == bottle(60))
    let undo = correction(2, bottle(60), seeing: [0, 1])
    #expect(try shown([correction(1, nil, seeing: [0, 1]), undo]) == bottle(60))
  }

  @Test func deletesThatListEachOtherOrARing() throws {
    #expect(try shown([correction(1, nil, seeing: [2]), correction(2, nil, seeing: [1])]) == nil)
    let ring = (1...5).map { correction($0, nil, seeing: [0, $0 % 5 + 1]) }
    #expect(try shown(ring) == nil)
    #expect(try shown(ring + [correction(6, bottle(60), seeing: Array(0...5))]) == bottle(60))
  }

  @Test func aboveTheLimitTheClockDecides() throws {
    let deletes = (1...40).map { correction($0, nil, seeing: Array(1...40)) }
    #expect(try foldCount(deletes) == nil)
    #expect(try shown(deletes) == nil)
    // By the clock the undo is the last one and saw every delete.
    #expect(try shown(deletes + [correction(41, bottle(60), seeing: [1])]) == bottle(60))
    #expect(try shown(deletes + [correction(41, bottle(75), seeing: [1])]) == nil)
    // Eleven stay below: 2^11 combinations.
    let fewer = (1...11).map { correction($0, nil, seeing: Array(1...11)) }
    #expect(try foldCount(fewer) == 2048)
  }

  @Test func importIDsThatSeeEachOtherEndToo() throws {
    let imported = (1...40).map { number in
      CareEvent(
        id: UUID(uuidString: "00000000-0000-8000-8000-" + String(format: "%012d", number))
          ?? UUID(),
        date: start, kind: .correction(entryID: id(0), replacement: nil),
        hlc: HLC(wall: Int64(1 + number), counter: 0))
    }
    #expect(try foldCount(imported) == nil)
    #expect(try shown(imported) == nil)
  }

  @Test func longChainsWithoutLists() throws {
    let deletes = (1...600).map { correction($0, nil) }
    #expect(try shown(deletes) == nil)
    #expect(try foldCount(deletes) == 601)
    let undone = (1...600).map { correction($0, $0.isMultiple(of: 2) ? bottle(60) : nil) }
    #expect(try shown(undone) == bottle(60))

    let nursing = CareEvent(
      id: id(0), date: start, kind: .nursingStart(side: .left), hlc: HLC(wall: 1, counter: 0))
    let edits = (1...600).map { number in
      correction(
        number,
        .nursing(start: start, end: start.addingTimeInterval(Double(600 + number)), side: .left))
    }
    let split = Timeline(events: [nursing] + edits).entries.first
    #expect(split?.value == Timeline.replacement(edits[599]))
  }

  @Test(arguments: UInt64(0)..<120)
  func writtenHistoriesShowTheSameAsBefore(seed: UInt64) throws {
    var world = TwoPhones(seed: seed)
    world.run(steps: 60)
    let events = world.phones[0].events + world.phones[1].events
    for (_, history) in Timeline.index(events).histories {
      for now in [nil, world.nowMs - 3 * 60_000 - HybridClock.quarantineMs] {
        let current = Timeline.project(history, nowMs: now)
        let earlier = EarlierFold.project(history, nowMs: now)
        #expect(Self.fields(current) == Self.fields(earlier))
      }
      // Far from the limit, so it changes nothing anyone wrote.
      let folds = try #require(EntryReplay(history, nowMs: nil).foldCount())
      #expect(folds <= 256 + history.corrections.count, "\(folds) folds")
    }
  }

  private static func fields(_ record: Timeline.Record) -> [String] {
    [
      "\(record.value)", "\(record.hidden)", "\(String(describing: record.startSide))",
      "\(record.switches.map(\.id))", "\(record.nursingStretches)",
      "\(String(describing: record.stopID))", "\(String(describing: record.beforeStop))",
      "\(String(describing: record.endedBy))", "\(record.clamped)",
    ]
  }
}

struct SeededGenerator: RandomNumberGenerator {
  var seed: UInt64

  mutating func next() -> UInt64 {
    seed &+= 0x9E37_79B9_7F4A_7C15
    var value = seed
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

/// Two phones that log, edit, delete and undo one entry, and hear from each other now and then.
private struct TwoPhones {
  struct Phone {
    let caregiver = UUID()
    var events: [CareEvent]
    var clock = HybridClock()

    var entry: UUID { events[0].id }
  }

  private var random: SeededGenerator
  private(set) var phones: [Phone]
  private(set) var nowMs: Int64 = 1_797_000_000_000
  private let writesLists: Bool

  init(seed: UInt64) {
    random = SeededGenerator(seed: seed)
    writesLists = seed % 5 != 0
    let volume = Volume(value: 90, unit: .milliliters)
    let kinds: [CareEvent.Kind] = [
      .nursingStart(side: .left), .bottle(amount: volume), .pumpStart,
      .pump(amount: volume, duration: 600),
    ]
    let root = CareEvent(
      date: Date(timeIntervalSince1970: Double(nowMs) / 1000), kind: kinds[Int(seed % 4)],
      hlc: HLC(wall: nowMs, counter: 0))
    phones = [Phone(events: [root]), Phone(events: [root])]
  }

  mutating func run(steps: Int) {
    for _ in 0..<steps {
      nowMs += Int64.random(in: 0...60_000, using: &random)
      let index = Int.random(in: 0...1, using: &random)
      if Int.random(in: 0..<4, using: &random) == 0 { hear(index) } else { write(index) }
    }
  }

  private mutating func hear(_ index: Int) {
    let known = Set(phones[index].events.map(\.id))
    for event in phones[1 - index].events where !known.contains(event.id) {
      phones[index].clock.receive(event.hlc, nowMs: nowMs)
      phones[index].events.append(event)
    }
  }

  private mutating func write(_ index: Int) {
    let phone = phones[index]
    guard let kind = kind(for: phone) else { return }
    let stamp = phones[index].clock.tick(nowMs: nowMs)
    phones[index].events.append(
      CareEvent(
        date: Date(timeIntervalSince1970: Double(nowMs) / 1000), kind: kind, by: phone.caregiver,
        hlc: stamp))
  }

  private mutating func kind(for phone: Phone) -> CareEvent.Kind? {
    let timeline = Timeline(events: phone.events)
    guard let target = timeline.correctionTarget(phone.entry) else { return nil }
    let seen = writesLists ? Timeline.observedIDs(for: phone.entry, in: phone.events) : []
    func correct(_ value: Entry?, _ observed: [UUID]) -> CareEvent.Kind {
      .correction(entryID: phone.entry, replacement: value, observed: observed)
    }
    // Undo of a delete restores what it removed.
    if target.hidden { return correct(target.value, seen) }
    let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
    switch Int.random(in: 0..<6, using: &random) {
    case 0, 1: return correct(nil, seen)
    case 2 where writesLists:
      // Undo of the last edit leaves that one out.
      guard
        let edit = phone.events.last(where: { Timeline.replacement($0) != nil }),
        let earlier = Timeline(events: phone.events.filter { $0.id != edit.id })
          .correctionTarget(phone.entry), !earlier.hidden
      else { return nil }
      return correct(earlier.value, seen.filter { $0 != edit.id })
    case 3 where target.value.isRunning:
      if case .pumping = target.value { return .pumpStop(startID: phone.entry) }
      return .nursingStop(startID: phone.entry)
    case 4:
      switch target.value {
      case .nursing(_, nil, _):
        return .nursingSwitch(
          startID: phone.entry, side: Bool.random(using: &random) ? .left : .right)
      case .pump:
        return timeline.pumpAmountTarget(for: phone.entry).map {
          .pumpAmount(stopID: $0, amount: Volume(value: Double(seen.count), unit: .milliliters))
        }
      default: return correct(edited(target.value, now), seen)
      }
    default: return correct(edited(target.value, now), seen)
    }
  }

  private mutating func edited(_ value: Entry, _ now: Date) -> Entry {
    let minutes = Double(Int.random(in: 1...9, using: &random))
    switch value {
    case .nursing(let start, let end, let side):
      let finished = end.map { max(start, $0).addingTimeInterval(minutes) }
      let reopened = Int.random(in: 0..<4, using: &random) == 0
      return .nursing(
        start: start.addingTimeInterval(-minutes), end: reopened ? nil : finished, side: side)
    case .bottle(let date, _, _):
      return .bottle(date: date, amount: Volume(value: minutes * 10, unit: .milliliters))
    case .pumping(let start): return .pumping(start: start.addingTimeInterval(-minutes))
    case .pump(let end, let amount, let duration):
      return .pump(end: end.addingTimeInterval(-minutes), amount: amount, duration: duration)
    default: return value
    }
  }
}
