import Core
import Foundation
@preconcurrency import SentryWithoutUIKit

/// Looks a hundred times a second which functions run while something is timed. Sentry takes that for free only until
/// its trial ends, so from then on nothing looks anymore (ADR 0029). One time in five nothing looks either: the
/// difference is what looking costs.
final class ReportProfiler: @unchecked Sendable {
  /// January 15, 2027, midnight UTC.
  static let end = Date(timeIntervalSince1970: 1_799_971_200)

  /// Sentry's sampler, or a test's.
  struct Sampler: Sendable {
    var start: @Sendable (UUID) -> UInt64
    var collect: @Sendable (UUID, _ start: UInt64, _ end: UInt64) -> [String: Any]?
    var discard: @Sendable (UUID) -> Void

    static let sentry = Sampler(
      start: { SentrySDK.internal.profiling.start(for: SentryId(uuid: $0)) },
      collect: {
        SentrySDK.internal.profiling.collect(between: $1, and: $2, for: SentryId(uuid: $0))
      }, discard: { SentrySDK.internal.profiling.discard(for: SentryId(uuid: $0)) })

    static let none = Sampler(start: { _ in 0 }, collect: { _, _, _ in nil }, discard: { _ in })
  }

  private let sampler: Sampler
  private let now: () -> Date
  private let toss: () -> Bool
  private let lock = NSLock()
  private var running: [UUID: UInt64] = [:]

  init(
    _ sampler: Sampler = .none, now: @escaping () -> Date = { .now },
    toss: @escaping () -> Bool = { Int.random(in: 0..<5) > 0 }
  ) {
    (self.sampler, self.now, self.toss) = (sampler, now, toss)
  }

  func start(_ id: UUID) {
    guard now() < Self.end, toss() else { return }
    let start = sampler.start(id)
    lock.withLock { running[id] = start }
  }

  func collect(_ timing: ReportTiming) -> ReportProfile? {
    guard let start = lock.withLock({ running.removeValue(forKey: timing.id) }) else { return nil }
    return sampler.collect(timing.id, start, clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
      .flatMap(ReportProfile.init)
  }

  func discard(_ id: UUID) {
    if lock.withLock({ running.removeValue(forKey: id) }) != nil { sampler.discard(id) }
  }

  func stop() {
    let all = lock.withLock {
      defer { running = [:] }
      return running.keys
    }
    for id in all { sampler.discard(id) }
  }
}

/// What the sampler saw, built again field by field: times, threads and addresses in code. Names of functions come from
/// the app's symbols at Sentry.
struct ReportProfile: Equatable, Sendable {
  struct Sample: Equatable, Sendable {
    let elapsed: String
    let thread: String
    let stack: Int
  }

  struct Thread: Equatable, Sendable {
    let name: String?
    let priority: Int?
  }

  let samples: [Sample]
  private(set) var stacks: [[Int]]
  /// Addresses in code.
  private(set) var frames: [String]
  let threads: [String: Thread]

  var fields: [String: Any] {
    [
      "samples": samples.map {
        [
          "elapsed_since_start_ns": $0.elapsed, "thread_id": $0.thread, "stack_id": $0.stack,
        ] as [String: Any]
      },
      "stacks": stacks, "frames": frames.map { ["instruction_addr": $0] },
      "thread_metadata": threads.mapValues { thread in
        ["name": thread.name as Any?, "priority": thread.priority].compactMapValues(\.self)
      },
    ]
  }

  init?(_ raw: [String: Any]) {
    guard let profile = raw["profile"] as? [String: Any],
      let samples = profile["samples"] as? [[String: Any]],
      let stacks = profile["stacks"] as? [[NSNumber]],
      let frames = profile["frames"] as? [[String: Any]]
    else { return nil }
    self.samples = samples.compactMap { sample in
      guard let elapsed = ReportFilter.text(sample["elapsed_since_start_ns"], .number),
        let thread = ReportFilter.text(sample["thread_id"], .number),
        let stack = (sample["stack_id"] as? NSNumber)?.intValue, stacks.indices.contains(stack)
      else { return nil }
      return Sample(elapsed: elapsed, thread: thread, stack: stack)
    }
    guard self.samples.count > 1 else { return nil }
    self.frames = frames.map { ReportFilter.text($0["instruction_addr"], .address) ?? "0x0" }
    self.stacks = stacks.map { $0.map(\.intValue).filter(frames.indices.contains) }
    let named = profile["thread_metadata"] as? [String: [String: Any]] ?? [:]
    threads = named.reduce(into: [:]) { result, thread in
      guard let id = ReportFilter.text(thread.key, .number) else { return }
      result[id] = Thread(
        name: ReportFilter.text(thread.value["name"], .thread),
        priority: (thread.value["priority"] as? NSNumber)?.intValue)
    }
  }

  var addresses: [UInt64] { frames.compactMap { UInt64($0.dropFirst(2), radix: 16) } }

  /// Without what the stack held outside every loaded binary.
  func inside(_ contains: (String) -> Bool) -> ReportProfile {
    var clean = self
    var places: [Int: Int] = [:]
    clean.frames = []
    for (place, frame) in frames.enumerated() where contains(frame) {
      places[place] = clean.frames.count
      clean.frames.append(frame)
    }
    clean.stacks = stacks.map { $0.compactMap { places[$0] } }
    return clean
  }
}
