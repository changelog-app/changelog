#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Two phones, one log and a bad connection. Every step is judged by what the two people had
  /// really seen and when, never by the IDs and stamps the code under test keeps for that.
  struct BirthDetailsSequenceTests {
    typealias Step = BirthDetailsWorld.Step

    /// How a sequence starts: what both phones have already been through.
    static let starts: [[Step]] = [
      [.join(0)],
      [.join(0), .set(0, .birthDate), .sync(0), .sync(1)],
      [.join(0), .set(0, .birthDate), .sync(0), .remove(0, .birthDate), .sync(0), .sync(1)],
      [.set(0, .birthDate), .set(0, .sex), .ask(0)],
      [.set(0, .birthDate), .set(0, .sex), .ask(0), .include(0), .join(0)],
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
      var random = Generator(state: 884)
      for number in 0..<2500 {
        let clockAhead = number.isMultiple(of: 2) ? 0 : 5 * 3600.0
        var world = BirthDetailsWorld(clockAhead: clockAhead)
        var steps: [Step] = []
        do {
          while steps.count < 18, let step = world.possible.randomElement(using: &random) {
            steps.append(step)
            try world.take(step)
          }
          try world.settle()
        } catch {
          let (shortest, reason) = shortened(steps, error, clockAhead)
          throw failure(reason, after: shortest, clockAhead)
        }
      }
    }

    private func failure(
      _ error: any Error, after steps: [Step], _ clockAhead: TimeInterval
    ) -> BirthDetailsWorld.Wrong {
      let names = String(describing: steps).replacing(/CoreTests\.BirthDetailsWorld\.\w+/, with: "")
      return .init(description: "\(error) after \(names), clock of 0 ahead by \(clockAhead) s")
    }

    /// Leaves out every step the failure doesn't need.
    private func shortened(
      _ steps: [Step], _ error: any Error, _ clockAhead: TimeInterval
    ) -> ([Step], any Error) {
      var (steps, error) = (steps, error)
      var index = 0
      while index < steps.count {
        var fewer = steps
        fewer.remove(at: index)
        var world = BirthDetailsWorld(clockAhead: clockAhead)
        do {
          for step in fewer where world.possible.contains(step) { try world.take(step) }
          try world.settle()
          index += 1
        } catch let failure {
          (steps, error, index) = (fewer, failure, 0)
        }
      }
      return (steps, error)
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
#endif
