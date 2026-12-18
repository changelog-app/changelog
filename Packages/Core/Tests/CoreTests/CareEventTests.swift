import Foundation
import Testing

@testable import Core

@Test func loadsPreMilkJSONLinesWithoutInventingMilk() async throws {
  try await withJournalFile { url in
    let legacy = """
      {"id":"00000000-0000-0000-0000-000000000001","date":10,\
      "kind":{"bottle":{"amount":{"value":90,"unit":"milliliters"}}}}
      {"id":"00000000-0000-0000-0000-000000000002","date":20,"kind":{"nursingStart":{"side":"left"}}}
      {"id":"00000000-0000-0000-0000-000000000003","date":30,"kind":{"diaper":{"_0":"wet"}}}

      """
    let journal = Journal(url: url)
    _ = try await journal.load()
    try Data(legacy.utf8).write(to: url)
    let summary = try await Summary(events: journal.load())
    #expect(summary.lastBottle?.kind == .bottle(amount: Volume(value: 90, unit: .milliliters)))
    #expect(summary.lastMilkType == nil)
    #expect(summary.openSide == .left)
    #expect(summary.lastDiaper?.kind == .diaper(.wet))
    for milk in MilkType.allCases {
      try await journal.append(CareEvent(kind: .bottle(amount: nil, milk: milk)))
      #expect(try await Summary(events: Journal(url: url).load()).lastMilkType == milk)
    }
    try await journal.append(CareEvent(kind: .bottle(amount: nil)))
    #expect(try await Summary(events: Journal(url: url).load()).lastMilkType == nil)
  }
}

@Test func careEventCodingPreservesDetails() throws {
  let start = CareEvent(kind: .nursingStart(side: .both))
  let events =
    [
      start, CareEvent(kind: .nursingStop(startID: start.id)),
      CareEvent(kind: .nursingStart(side: nil)),
      CareEvent(kind: .bottle(amount: nil)), CareEvent(kind: .diaper(.mixed)),
    ] + VolumeUnit.allCases.map { CareEvent(kind: .bottle(amount: Volume(value: 2.5, unit: $0))) }

  let data = try JSONEncoder().encode(events)
  #expect(try JSONDecoder().decode([CareEvent].self, from: data) == events)
}

@Test func unrelatedStopCannotCloseOpenNursing() {
  let start = CareEvent(kind: .nursingStart(side: .left))
  let summary = Summary(events: [start, CareEvent(kind: .nursingStop(startID: UUID()))])
  #expect(summary.openNursing == start)
  #expect(summary.lastNursing == nil)
}

@Test func growthCanonicalizesWithoutDisplayRounding() throws {
  let weight = Weight(value: 10, unit: .pounds)
  let length = Length(value: 20, unit: .inches)
  let head = Length(value: 38.1, unit: .centimeters)
  let measurement = GrowthMeasurement(weight: weight, length: length, headCircumference: head)
  #expect(weight.unit == .grams)
  #expect(weight.value == 10 * 453.59237)
  #expect(length.unit == .centimeters)
  #expect(length.value == 20 * 2.54)
  let precise = Weight(value: 4.200123456789, unit: .kilograms)
  #expect(precise.value == 4.200123456789 * 1000)
  #expect(abs(weight.value(in: .kilograms) - 4.5359237) < 1e-10)
  #expect(abs(Weight(value: 4.5359237, unit: .kilograms).value(in: .pounds) - 10) < 1e-10)
  #expect(abs(length.value(in: .centimeters) - 50.8) < 1e-10)
  #expect(abs(head.value(in: .inches) - 15) < 1e-10)
  let event = CareEvent(kind: .growth(measurement))
  let decoded = try JSONDecoder().decode(CareEvent.self, from: JSONEncoder().encode(event))
  #expect(decoded.kind == .growth(measurement))
}
