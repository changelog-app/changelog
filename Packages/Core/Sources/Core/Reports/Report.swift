import Foundation

public enum ReportItem: Equatable, Sendable {
  case used(ReportFeature)
  /// Timing begins. Its result comes later under the same ID, or never.
  case began(UUID, ReportTrace)
  case dropped(UUID)
  case timed(ReportTiming)
  case problem(ReportProblem, ReportCause, ReportRequest?, [ReportField: ReportWord] = [:])
  case note(ReportNote, [ReportField: ReportWord])
  /// The server did what it was asked.
  case answered(ReportRequest)
}

/// What the app says about itself, from any thread. Without a listener nothing happens: in tests, in the widget
/// extension and in a build that can't send reports.
public enum Report {
  public typealias Listener = @Sendable (ReportItem, Date) -> Void

  nonisolated(unsafe) private static var listener: Listener?
  private static let lock = NSLock()

  public static func listen(_ listener: Listener?) { lock.withLock { self.listener = listener } }

  /// Hears instead of it what one task says. For a test, next to others.
  @TaskLocal static var ear: Listener?

  private static var hears: Listener? { ear ?? lock.withLock { listener } }

  public static func say(_ item: ReportItem) { hears?(item, Date()) }

  public static func note(_ note: ReportNote, _ fields: [ReportField: ReportWord] = [:]) {
    say(.note(note, fields))
  }

  // MARK: Problems

  public static func problem(_ problem: ReportProblem) {
    say(.problem(problem, ReportCause(), nil))
  }

  /// - Parameters:
  ///   - request: What the server was asked for.
  ///   - status: What it answered.
  ///   - words: The entry it was about, if there is one.
  public static func problem(
    _ problem: ReportProblem, _ error: any Error, request: ReportRequest? = nil, status: Int? = nil,
    words: [ReportField: ReportWord] = [:]
  ) {
    // Not needed anymore is no failure.
    guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
    say(.problem(problem, ReportCause(error, status: status), request, words))
  }

  /// A Keychain call's answer, if it is one that nobody expects.
  /// - Parameter fine: What this call may answer besides success.
  public static func keychain(_ problem: ReportProblem, _ status: Int32, fine: Int32...) {
    guard status != 0, !fine.contains(status) else { return }
    say(.problem(problem, ReportCause(keychain: status), nil))
  }

  /// For a failure the app goes on without.
  @discardableResult
  public static func attempt<Value>(
    _ problem: ReportProblem, _ work: () throws -> Value
  ) -> Value? {
    do { return try work() } catch {
      self.problem(problem, error)
      return nil
    }
  }

  // MARK: Times

  /// Runs a step of whatever is being timed here. Nothing is: runs it, no more.
  public static func timed<Value>(
    _ name: ReportStep, _ work: () throws -> Value
  ) rethrows -> Value {
    guard let here = StepTimes.here else { return try work() }
    let step = here.times.begin(name, in: here.step)
    defer { here.times.end(step) }
    return try StepTimes.$place.withValue(.init(times: here.times, step: step), operation: work)
  }

  public nonisolated(nonsending) static func timed<Value>(
    _ name: ReportStep, _ work: nonisolated(nonsending) () async throws -> Value
  ) async rethrows -> Value {
    guard let here = StepTimes.here else { return try await work() }
    let step = here.times.begin(name, in: here.step)
    defer { here.times.end(step) }
    return try await StepTimes.$place.withValue(.init(times: here.times, step: step)) {
      try await work()
    }
  }

  /// Times a whole that no one waits for in front of the screen. Returns its work's value.
  public nonisolated(nonsending) static func whole<Value>(
    _ trace: ReportTrace, _ work: nonisolated(nonsending) () async throws -> Value
  ) async rethrows -> Value {
    guard hears != nil else { return try await work() }
    let times = StepTimes(trace)
    say(.began(times.id, trace))
    defer { say(.timed(times.result())) }
    return try await StepTimes.$place.withValue(.init(times: times, step: nil)) { try await work() }
  }

  /// The same for work on a queue.
  public static func whole<Value>(
    _ trace: ReportTrace, _ work: () throws -> Value
  ) rethrows -> Value {
    guard hears != nil else { return try work() }
    let times = StepTimes(trace)
    say(.began(times.id, trace))
    defer { say(.timed(times.result())) }
    return try StepTimes.$place.withValue(.init(times: times, step: nil), operation: work)
  }

  /// How much the step around it handles.
  public static func size(_ size: ReportSize, _ value: @autoclosure () -> Int) {
    guard let here = StepTimes.here else { return }
    here.times.add(size, value(), to: here.step)
  }

  /// Whether something is being timed here.
  public static var isTiming: Bool { StepTimes.here != nil }

  /// A step that iOS measured.
  public static func step(_ name: ReportStep, from start: Date?, to end: Date?) {
    guard let here = StepTimes.here, let start, let end else { return }
    here.times.add(name, in: here.step, from: start, to: end)
  }

  /// A word about the whole.
  public static func word(_ field: ReportField, _ word: ReportWord) {
    StepTimes.here?.times.set(field, word)
  }

  /// A step that began at a moment noted before and ends now.
  public static func waited(_ name: ReportStep, since start: ContinuousClock.Instant) {
    guard let here = StepTimes.here else { return }
    here.times.end(here.times.begin(name, in: here.step, at: start))
  }

  /// Right before the main thread hands work to the journal, and right after it has the result.
  public static func goes(_ name: ReportStep = .waitForJournal) { StepTimes.here?.times.ask(name) }
  public static func isBack() { StepTimes.here?.times.comeBack() }
}
