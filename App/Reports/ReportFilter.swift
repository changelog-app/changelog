import Core
import Foundation
import SentryWithoutUIKit

/// The one way out to Sentry. Every report is built again from a list of allowed fields, each with the form its value
/// must have. What isn't on the list, or has another form, doesn't leave the iPhone: ADR 0029.
struct ReportFilter: Sendable {
  let id: String
  let since: Date
  let logSize: ReportDay.LogSize
  let calendar: Calendar

  init(
    _ consent: ReportFiles.Consent, logSize: ReportDay.LogSize,
    calendar: Calendar = .autoupdatingCurrent
  ) {
    id = consent.id.uuidString.lowercased()
    since = consent.since
    self.logSize = logSize
    self.calendar = calendar
  }

  // MARK: Crashes and hangs

  func event(_ event: Event) -> Event? {
    // iOS hands over what it noticed before the yes, too.
    guard let time = event.timestamp, time >= since, let failures = event.exceptions,
      !failures.isEmpty
    else { return nil }
    let clean = Event(level: event.level)
    clean.eventId = event.eventId
    // The day on this iPhone. Where that begins before UTC's, the day before: Sentry replaces a time still to come with
    // the second it got the report.
    clean.timestamp = min(ReportDay.date(of: time, calendar: calendar), Self.day(time))
    clean.platform = "cocoa"
    clean.environment = Self.environment
    clean.releaseName = Self.text(event.releaseName, .release)
    clean.dist = Self.text(event.dist, .digits)
    clean.user = User(userId: id)
    clean.tags = ["log_size": logSize.rawValue]
    clean.sdk = [
      "name": "sentry.cocoa", "version": Self.text(event.sdk?["version"], .version) ?? "0",
      "settings": ["infer_ip": "never"],
    ]
    clean.context = context(event.context ?? [:])
    let images = event.debugMeta?.compactMap(image) ?? []
    let code = Code(images)
    clean.exceptions = failures.map { failure($0, code) }
    clean.threads = event.threads?.map { thread($0, code) }
    clean.debugMeta = images
    return clean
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

  // MARK: Speed and features

  static let used = "app.used"
  static let speed = "app.speed."

  /// What a day says about itself. Sentry fills in the app that runs now, maybe a newer one.
  enum Noted {
    static let app = "day.app"
    static let system = "day.system"
    static let logSize = "day.log_size"
    static let all = ["sentry.release": app, "os.version": system, "log_size": logSize]
  }

  func metric(_ metric: SentryMetric) -> SentryMetric? {
    let speeds = ReportDay.Speed.allCases.map { Self.speed + $0.rawValue }
    guard metric.name == Self.used || speeds.contains(metric.name) else { return nil }
    var clean = metric
    clean.timestamp = Self.day(metric.timestamp)
    clean.spanId = nil
    clean.attributes = Self.attributes.reduce(into: [:]) { result, attribute in
      let source = Noted.all[attribute.key] ?? attribute.key
      guard case .string(let value) = metric.attributes[source] else { return }
      result[attribute.key] = Self.text(value, attribute.value).map { .string($0) }
    }
    clean.attributes["user.id"] = .string(id)
    clean.attributes["sentry.environment"] = .string(Self.environment)
    return clean
  }

  private static let attributes: [String: Form] = [
    "feature": .oneOf(ReportDay.Feature.allCases.map(\.rawValue)), "of_day": .oneOf(OfDay.all),
    "log_size": .oneOf(ReportDay.LogSize.allCases.map(\.rawValue)),
    "sentry.release": .release, "sentry.sdk.name": .oneOf(["sentry.cocoa"]),
    "sentry.sdk.version": .version, "os.name": .word, "os.version": .version,
    "device.model": .model, "device.family": .word,
  ]

  enum OfDay {
    static let usual = "usual"
    static let slowest = "slowest"
    static let all = [usual, slowest]
  }

  // MARK: Forms

  static let environment = "production"

  enum Form {
    case release, version, digits, word, model, address, uuid, failure, numbers, file
    case oneOf([String])

    fileprivate func fits(_ text: String) -> Bool {
      switch self {
      case .oneOf(let values): values.contains(text)
      case .release:
        text.wholeMatch(of: /com\.kivarsha\.changelog@[0-9.]{1,12}\+[0-9]{1,10}/) != nil
      case .version: text.wholeMatch(of: /[0-9]{1,4}(\.[0-9]{1,4}){0,3}/) != nil
      case .digits: text.wholeMatch(of: /[0-9]{1,10}/) != nil
      case .word:
        Self.words.contains(text) || text.wholeMatch(of: /[0-9]{2}[A-Z][0-9]{1,5}[a-z]?/) != nil
      case .model: text.wholeMatch(of: /(iPhone|iPad)[0-9]{1,3},[0-9]{1,3}|simulator/) != nil
      case .address: text.wholeMatch(of: /0x[0-9a-f]{1,16}/) != nil
      case .uuid: UUID(uuidString: text) != nil
      case .failure:
        text.wholeMatch(
          of:
            /EXC_[A-Z_]{1,30}|SIG[A-Z]{2,6}|MX[A-Za-z]{1,40}|NS[A-Za-z]{1,40}Exception|C\+\+ Exception/
        ) != nil
      case .numbers:
        text.wholeMatch(of: /MXHangDiagnostic hangDuration:[0-9.,]{1,12} ?[a-z]{1,4}\.?/) != nil
          || text.wholeMatch(
            of:
              /MachException Type:(nil|[0-9]{1,6}) Code:(nil|-?[0-9]{1,12}) Signal:(nil|[0-9]{1,3})/
          ) != nil
      // A system library or ours. Nobody's text ends up as the name of a loaded file.
      case .file: text.wholeMatch(of: /[A-Za-z0-9_.+\-]{1,80}/) != nil
      }
    }

    private static let words: Set<String> = [
      "iOS", "iPhone", "iPad", "arm64", "arm64e", "x86_64", "macho", "mach", "signal",
      "nsexception",
      "cpp_exception", "MXCrashDiagnostic", "mx_hang_diagnostic",
    ]
  }

  static func text(_ value: Any?, _ form: Form) -> String? {
    guard let text = value as? String, form.fits(text) else { return nil }
    return text
  }

  /// The path holds the ID of this installation's folder.
  private static func file(_ path: String?) -> String? {
    text(path?.split(separator: "/").last.map(String.init), .file)
  }

  static func day(_ time: Date) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar.startOfDay(for: time)
  }
}
