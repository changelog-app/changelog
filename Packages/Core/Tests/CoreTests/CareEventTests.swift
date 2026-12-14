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
