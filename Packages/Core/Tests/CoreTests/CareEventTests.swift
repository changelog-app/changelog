import Foundation
import Testing

@testable import Core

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

@Test func growthConversionsPreserveEnteredUnits() throws {
  let weight = Weight(value: 10, unit: .pounds)
  let length = Length(value: 20, unit: .inches)
  let head = Length(value: 38.1, unit: .centimeters)
  let measurement = GrowthMeasurement(weight: weight, length: length, headCircumference: head)
  #expect(abs(weight.value(in: .kilograms) - 4.5359237) < 1e-10)
  #expect(abs(Weight(value: 4.5359237, unit: .kilograms).value(in: .pounds) - 10) < 1e-10)
  #expect(abs(length.value(in: .centimeters) - 50.8) < 1e-10)
  #expect(abs(head.value(in: .inches) - 15) < 1e-10)
  let event = CareEvent(kind: .growth(measurement))
  let decoded = try JSONDecoder().decode(CareEvent.self, from: JSONEncoder().encode(event))
  #expect(decoded.kind == .growth(measurement))
}
