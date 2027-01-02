import Foundation

/// Times one thing the app does and the steps in it. It only notes times and sizes: what becomes of them is decided
/// after the iPhone has shown the result.
public final class StepTimes: @unchecked Sendable {
  public struct Step: Equatable, Sendable {
    public let name: ReportStep
    /// The step it is a part of, by its place in the list.
    public let parent: Int?
    /// Seconds after the whole began.
    public let start: Double
    public internal(set) var end: Double?
    public let isMain: Bool
    public internal(set) var sizes: [ReportSize: Int] = [:]
  }

  /// Where a task is: in which step of which whole.
  public struct Place: Sendable {
    let times: StepTimes
    let step: Int?
  }

  @TaskLocal static var place: Place?
  /// What the person waits for now. Steps of every task without a place of its own count for it.
  nonisolated(unsafe) private static var front: StepTimes?
  private static let frontLock = NSLock()

  /// A loop must not fill the memory.
  static let limit = 300

  public let id = UUID()
  public let trace: ReportTrace
  public let began: ContinuousClock.Instant
  public let date: Date
  private let lock = NSLock()
  private var steps: [Step] = []
  private var sizes: [ReportSize: Int] = [:]
  private var words: [ReportField: ReportWord] = [:]
  /// Something off the main thread was asked for and hasn't begun.
  private var asked: (name: ReportStep, at: ContinuousClock.Instant)?

  public init(_ trace: ReportTrace, at start: ContinuousClock.Instant = .now) {
    self.trace = trace
    began = start
    date = Date() - Self.seconds(from: start, to: .now)
  }

  static func seconds(
    from start: ContinuousClock.Instant, to end: ContinuousClock.Instant
  ) -> Double {
    start.duration(to: end) / .seconds(1)
  }

  // MARK: In front

  public func comeToFront() { Self.frontLock.withLock { Self.front = self } }

  /// Only its own place: something newer may be there already.
  public func leaveFront() {
    Self.frontLock.withLock { if Self.front === self { Self.front = nil } }
  }

  static var here: Place? {
    place ?? frontLock.withLock { front }.map { Place(times: $0, step: nil) }
  }

  // MARK: Noting

  func begin(
    _ name: ReportStep, in parent: Int?, at start: ContinuousClock.Instant = .now
  ) -> Int? {
    let step = Step(
      name: name, parent: parent, start: Self.seconds(from: began, to: start),
      isMain: Thread.isMainThread)
    return lock.withLock {
      guard steps.count < Self.limit - 1 else { return nil }
      if let asked, !step.isMain {
        let since = Self.seconds(from: began, to: asked.at)
        if since < step.start {
          steps.append(
            Step(name: asked.name, parent: nil, start: since, end: step.start, isMain: false))
        }
        self.asked = nil
      }
      steps.append(step)
      return steps.count - 1
    }
  }

  /// The next step off the main thread ends this wait.
  func ask(_ name: ReportStep) { lock.withLock { asked = (name, .now) } }

  /// Back on the main thread, after the last step off it.
  func comeBack() {
    let now = Self.seconds(from: began, to: .now)
    lock.withLock {
      asked = nil
      guard let last = steps.filter({ !$0.isMain }).compactMap(\.end).max(), last < now else {
        return
      }
      steps.append(Step(name: .waitForMain, parent: nil, start: last, end: now, isMain: true))
    }
  }

  func end(_ step: Int?) {
    guard let step else { return }
    let end = Self.seconds(from: began, to: .now)
    lock.withLock { steps[step].end = end }
  }

  func add(_ size: ReportSize, _ value: Int, to step: Int?) {
    lock.withLock {
      if let step {
        steps[step].sizes[size, default: 0] += value
      } else {
        sizes[size, default: 0] += value
      }
    }
  }

  public func set(_ field: ReportField, _ word: ReportWord) {
    lock.withLock { words[field] = word }
  }

  /// A step that is over already.
  public func add(_ name: ReportStep, from start: ContinuousClock.Instant) {
    end(begin(name, in: nil, at: start))
  }

  /// One that iOS measured.
  func add(_ name: ReportStep, in parent: Int?, from start: Date, to end: Date) {
    let step = Step(
      name: name, parent: parent, start: max(0, start.timeIntervalSince(date)),
      end: max(0, end.timeIntervalSince(date)), isMain: false)
    lock.withLock { if steps.count < Self.limit, start < end { steps.append(step) } }
  }

  /// As it is now. A step that still runs ends here.
  public func result() -> ReportTiming {
    let end = Self.seconds(from: began, to: .now)
    return lock.withLock {
      ReportTiming(
        id: id, trace: trace, start: date, seconds: end,
        steps: steps.map {
          var step = $0
          step.end = min(step.end ?? end, end)
          return step
        }, sizes: sizes, words: words)
    }
  }
}

/// One thing the app did, with how long it and its steps took.
public struct ReportTiming: Equatable, Sendable {
  public let id: UUID
  public let trace: ReportTrace
  public let start: Date
  public let seconds: Double
  public let steps: [StepTimes.Step]
  public var sizes: [ReportSize: Int]
  public var words: [ReportField: ReportWord]

  /// Steps of other tasks don't know what they are a part of. The shortest one around them on the same side of the main
  /// thread is it.
  public func nested() -> ReportTiming {
    func end(_ step: StepTimes.Step) -> Double { step.end ?? step.start }
    let nested = steps.enumerated().map { place, step -> StepTimes.Step in
      guard step.parent == nil else { return step }
      let around = steps.indices.filter { other in
        let outer = steps[other]
        guard other != place, outer.isMain == step.isMain, outer.start <= step.start,
          end(outer) >= end(step)
        else { return false }
        // Two that cover the same time: the earlier one holds the other.
        return end(outer) - outer.start > end(step) - step.start || other < place
      }
      let inner = around.min { end(steps[$0]) - steps[$0].start < end(steps[$1]) - steps[$1].start }
      return StepTimes.Step(
        name: step.name, parent: inner, start: step.start, end: step.end, isMain: step.isMain,
        sizes: step.sizes)
    }
    return ReportTiming(
      id: id, trace: trace, start: start, seconds: seconds, steps: nested, sizes: sizes,
      words: words)
  }

  /// Milliseconds that no step covers, so that a gap shows.
  public var uncovered: Int {
    var (covered, reached) = (0.0, 0.0)
    let whole = steps.filter { $0.parent == nil }.map { ($0.start, $0.end ?? $0.start) }
    for (start, end) in whole.sorted(by: { $0.0 < $1.0 }) where end > reached {
      covered += end - max(start, reached)
      reached = end
    }
    return max(0, Int(((seconds - covered) * 1000).rounded()))
  }
}
