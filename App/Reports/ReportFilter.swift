import Core
import Foundation
import SentryWithoutUIKit

/// The one way out to Sentry. Every report is built again from a list of allowed fields, each with the form its value
/// must have. What isn't on the list, or has another form, doesn't leave the iPhone: ADR 0029.
struct ReportFilter: Sendable {
  let id: String
  let since: Date

  init(_ consent: ReportFiles.Consent) {
    id = consent.id.uuidString.lowercased()
    since = consent.since
  }

  // MARK: Crashes, hangs and problems

  func event(_ event: Event) -> Event? {
    // What the app times goes out as a `ReportEnvelope`. Sentry has nothing of its own to time.
    guard !(event is Transaction), event.type == nil else { return nil }
    // iOS hands over what it noticed before the yes, too.
    guard let time = event.timestamp, time >= since, let failures = event.exceptions,
      !failures.isEmpty
    else { return nil }
    let clean = Event(level: event.level)
    clean.eventId = event.eventId
    clean.timestamp = time
    clean.platform = "cocoa"
    clean.environment = Self.environment
    clean.releaseName = Self.text(event.releaseName, .release)
    clean.dist = Self.text(event.dist, .digits)
    clean.user = User(userId: id)
    clean.breadcrumbs = event.breadcrumbs?.compactMap(crumb)
    clean.sdk = [
      "name": "sentry.cocoa", "version": Self.text(event.sdk?["version"], .version) ?? "0",
      "settings": ["infer_ip": "never"],
    ]
    clean.context = context(event.context ?? [:])
    if let problem = Self.text(failures.first?.type, .problem) {
      describe(problem, event, in: clean)
      return clean
    }
    let images = event.debugMeta?.compactMap(image) ?? []
    let code = Code(images)
    clean.exceptions = failures.map { failure($0, code) }
    clean.threads = event.threads?.map { thread($0, code) }
    clean.debugMeta = images
    return clean
  }

  /// A step that didn't work, as the app noticed it. Where the code was says nothing: it is reported from elsewhere.
  private func describe(_ problem: String, _ event: Event, in clean: Event) {
    let cause = Self.text(event.exceptions?.first?.value, .cause) ?? ReportCause.other
    let failure = Exception(value: cause, type: problem)
    failure.mechanism = Mechanism(type: "generic")
    failure.mechanism?.handled = true
    clean.exceptions = [failure]
    // One issue for each cause of each problem.
    clean.fingerprint = [problem, cause]
    let names = [
      Self.cause, Self.request, Self.times, ReportField.kind.rawValue, ReportField.change.rawValue,
    ]
    clean.tags = names.reduce(into: [:]) { tags, name in
      tags[name] = Self.said[name].flatMap { Self.text(event.tags?[name], $0) }
    }
  }

  private func context(_ all: [String: [String: Any]]) -> [String: [String: Any]] {
    let allowed: [String: [String: Form]] = [
      "app": ["app_version": .version, "app_build": .digits],
      "os": ["name": .word, "version": .version, "build": .word],
      "device": ["model": .model, "family": .word, "arch": .word],
    ]
    return allowed.reduce(into: [:]) { result, part in
      let values = part.value.compactMapValues { $0 }.reduce(into: [String: Any]()) {
        $0[$1.key] = Self.text(all[part.key]?[$1.key], $1.value)
      }
      if !values.isEmpty { result[part.key] = values }
    }
  }

  /// Its message can quote anything that was in memory. Only iOS's own numbers pass: how long a hang was, which signal.
  private func failure(_ failure: Exception, _ code: Code) -> Exception {
    let clean = Exception(
      value: Self.text(failure.value, .numbers), type: Self.text(failure.type, .failure) ?? "Other")
    clean.threadId = failure.threadId
    clean.stacktrace = failure.stacktrace.map { stack($0, code) }
    if let mechanism = failure.mechanism {
      let kind = Mechanism(type: Self.text(mechanism.type, .word) ?? "other")
      kind.handled = mechanism.handled
      kind.synthetic = mechanism.synthetic
      clean.mechanism = kind
    }
    return clean
  }

  private func thread(_ thread: SentryThread, _ code: Code) -> SentryThread {
    let clean = SentryThread(threadId: thread.threadId)
    clean.crashed = thread.crashed
    clean.current = thread.current
    clean.isMain = thread.isMain
    clean.stacktrace = thread.stacktrace.map { stack($0, code) }
    return clean
  }

  /// Without the registers: a short text fits into two of them.
  private func stack(_ stack: SentryStacktrace, _ code: Code) -> SentryStacktrace {
    let frames = stack.frames.compactMap { frame -> Frame? in
      guard let image = Self.text(frame.imageAddress, .address),
        let address = Self.text(frame.instructionAddress, .address),
        code.contains(address, of: image)
      else { return nil }
      let clean = Frame()
      clean.imageAddress = image
      clean.instructionAddress = address
      clean.package = Self.file(frame.package)
      clean.inApp = frame.inApp
      clean.stackStart = frame.stackStart
      clean.parentIndex = frame.parentIndex
      clean.sampleCount = frame.sampleCount
      return clean
    }
    return SentryStacktrace(frames: frames, registers: [:])
  }

  /// Where the loaded binaries are. An address outside is whatever the stack held there, maybe a piece of text.
  private struct Code {
    private var sizes: [UInt64: UInt64] = [:]

    init(_ images: [DebugMeta]) {
      for image in images {
        guard let start = Self.number(image.imageAddress), start > 0 else { continue }
        // iOS's own reports don't say how long a binary is.
        sizes[start] = image.imageSize?.uint64Value ?? 1 << 30
      }
    }

    func contains(_ address: String, of image: String) -> Bool {
      guard let start = Self.number(image), let size = sizes[start],
        let address = Self.number(address)
      else { return false }
      return address >= start && address - start < size
    }

    private static func number(_ address: String?) -> UInt64? {
      address.flatMap { UInt64($0.dropFirst(2), radix: 16) }
    }
  }

  private func image(_ image: DebugMeta) -> DebugMeta? {
    guard let id = Self.text(image.debugID, .uuid) else { return nil }
    let clean = DebugMeta()
    clean.debugID = id
    clean.type = Self.text(image.type, .word)
    clean.imageSize = image.imageSize
    clean.imageAddress = Self.text(image.imageAddress, .address)
    clean.imageVmAddress = Self.text(image.imageVmAddress, .address)
    clean.codeFile = Self.file(image.codeFile)
    return clean
  }
}
