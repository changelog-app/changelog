import Foundation
import Testing

@testable import Core

/// Birth date and sex in an encrypted log: two phones that never hear a decision from anyone.
struct BirthDetailsSequenceTests {
  typealias Step = BirthDetailsWorld.Step

  static let starts: [[Step]] = [
    [.join(0)],
    [.join(0), .set(0, .birthDate), .send(0), .readAll(1)],
    [.join(0), .set(0, .birthDate), .send(0), .remove(0, .birthDate), .send(0)],
    [.set(0, .birthDate), .set(0, .sex), .ask(0)],
    [.set(0, .birthDate), .set(0, .sex), .ask(0), .include(0), .join(0)],
    [.set(1, .sex), .lose(1), .set(0, .birthDate), .set(0, .sex), .ask(0), .include(0), .join(0)],
  ]

  @Test(arguments: starts, [0, 5 * 3600.0])
  func everyShortSequence(start: [Step], clockAhead: TimeInterval) throws {
    var world = BirthDetailsWorld(clockAhead: clockAhead)
    for step in start { try world.take(step) }
    try follow(world, after: start, clockAhead, depth: 3)
  }

  private func follow(
    _ world: BirthDetailsWorld, after steps: [Step], _ clockAhead: TimeInterval, depth: Int
  ) throws {
    for step in world.possible {
      var next = world
      let steps = steps + [step]
      do {
        try next.take(step)
        var end = next
        try end.settle()
      } catch {
        throw failure(error, after: steps, clockAhead)
      }
      if depth > 1 { try follow(next, after: steps, clockAhead, depth: depth - 1) }
    }
  }

  @Test func longSeededSequences() throws {
    var random = Generator(state: 942)
    for number in 0..<1500 {
      let clockAhead = number.isMultiple(of: 2) ? 0 : 5 * 3600.0
      var world = BirthDetailsWorld(clockAhead: clockAhead)
      var steps: [Step] = []
      do {
        while steps.count < 20, let step = world.possible.randomElement(using: &random) {
          steps.append(step)
          try world.take(step)
        }
        try world.settle()
      } catch {
        throw failure(error, after: steps, clockAhead)
      }
    }
  }

  @Test func manyChangesMadeOfflineFitOneLine() throws {
    var world = BirthDetailsWorld(clockAhead: 0)
    for step in [Step.join(0), .set(0, .birthDate), .set(0, .sex), .send(0), .readAll(1)] {
      try world.take(step)
    }
    for _ in 0..<75 {
      try world.take(.set(0, .birthDate))
      try world.take(.set(0, .sex))
    }
    try world.take(.relaunch(0))
    try world.settle()
  }

  private func failure(
    _ error: any Error, after steps: [Step], _ clockAhead: TimeInterval
  ) -> BirthDetailsWorld.Wrong {
    let names = String(describing: steps).replacing(/CoreTests\.BirthDetailsWorld\.\w+/, with: "")
    return .init(description: "\(error) after \(names), clock of 0 ahead by \(clockAhead) s")
  }

  private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var value = state
      value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
      value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
      return value ^ (value >> 31)
    }
  }
}
