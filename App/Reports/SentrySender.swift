import Core
import Foundation
@_spi(Private) @preconcurrency import SentryWithoutUIKit

/// Sentry with everything off that it would do by itself, except noting crashes and reading those iOS noted.
final class SentrySender: ReportSender {
  static let folder = URL.cachesDirectory.appending(path: "Reports")
  /// Sentry's notes about itself. It puts them here wherever its folder is, and never sends them.
  static let log = URL.cachesDirectory.appending(path: "async.log")
  static let traces = [folder, log]

  private let address: String
  private let folder: URL
  private let mainThread: UInt64
  /// One for good. Sentry asks it for more while it closes, and would crash on one that has ended.
  private let session: URLSession
  /// Asking a Sentry that never ran would already set it up.
  @MainActor private var hasRun = false
  /// The yes to work for, nil when off.
  @MainActor private var wanted: UUID?
  @MainActor private var starting: Task<Void, Never>?
  /// Sentry starts on another thread and shares things with its own end that it doesn't lock.
  @MainActor private var isStarting = false
  private let filter = NSLock()
  nonisolated(unsafe) private var current: ReportFilter?

  /// `protocols` let a test answer in place of Sentry's server.
  @MainActor init(address: String, folder: URL = SentrySender.folder, protocols: [AnyClass] = []) {
    self.address = address
    self.folder = folder
    session = URLSession(configuration: Self.network(protocols))
    mainThread = UInt64(pthread_mach_thread_np(pthread_self()))
  }

  /// One start at a time. Off and on again within a moment, the older one could end last and bring back the deleted ID.
  @MainActor func start(_ consent: ReportFiles.Consent) async {
    wanted = consent.id
    let start = Task { [last = starting] in
      await last?.value
      if wanted == consent.id { await run(consent) }
    }
    starting = start
    await start.value
  }

  @MainActor private func run(_ consent: ReportFiles.Consent) async {
    let new = ReportFilter(consent)
    if hasRun { SentrySDK.close() }
    hasRun = true
    filter.withLock { current = new }
    ReportGate.isOpen = true
    let (address, session) = (address, session)
    // A folder for each yes: Sentry remembers the ID it read in one for as long as the app runs.
    let home = folder.appending(path: new.id)
    // It reads and writes files first. Only its last part needs the main thread, and queues there by itself.
    isStarting = true
    await Task.detached(priority: .utility) {
      Self.keepID(new.id, in: home)
      let options = Self.options(address: address, path: home.path, filter: new)
      options.urlSession = session
      SentrySDK.start(options: options)
    }.value
    isStarting = false
    // Switched off in between, maybe on again.
    if wanted != consent.id { end() }
  }

  /// Sentry names whoever a session belongs to after this file, and would make up a second ID.
  private static func keepID(_ id: String, in home: URL) {
    let file = home.appending(path: "INSTALLATION")
    guard !FileManager.default.fileExists(atPath: file.path) else { return }
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try? Data(id.utf8).write(to: file)
  }

  static func network(_ protocols: [AnyClass]) -> URLSessionConfiguration {
    let network = URLSessionConfiguration.ephemeral
    network.protocolClasses = [ReportGate.self] + protocols + (network.protocolClasses ?? [])
    network.urlCache = nil
    network.httpCookieStorage = nil
    // Else iOS names the languages of this iPhone in every request.
    network.httpAdditionalHeaders = ["Accept-Language": "*"]
    return network
  }

  @MainActor func stop() {
    ReportGate.isOpen = false
    filter.withLock { current = nil }
    wanted = nil
    // The gate stops only what hasn't begun.
    if hasRun { session.getAllTasks { for task in $0 { task.cancel() } } }
    // Else `run` does it once Sentry is up.
    if !isStarting { end() }
  }

  /// Closes Sentry and deletes what it kept.
  @MainActor private func end() {
    if hasRun { SentrySDK.close() }
    let traces = [folder, Self.log]
    guard traces.contains(where: { (try? LocalErase.isAbsent($0)) != true }) else { return }
    let remove = { @Sendable in for url in traces { try? LocalErase.remove(url) } }
    remove()
    // A last write can still be on its way in Sentry's own queue.
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
      if !ReportGate.isOpen { remove() }
    }
  }
}

extension SentrySender {
  /// A session is the time on the screen. Sentry counts from them how many went without a crash.
  func screen(_ isOpen: Bool) {
    guard ReportGate.isOpen else { return }
    if isOpen {
      SentrySDK.startSession()
    } else {
      SentrySDK.endSession()
      // Else logs and numbers wait five seconds, and iOS may have stopped the app by then.
      SentrySDK.flush(timeout: 0)
    }
  }

  func send(_ said: ReportSaid, times: Int) {
    guard ReportGate.isOpen else { return }
    switch said.item {
    case .used(let feature):
      SentrySDK.metrics.count(
        ReportFilter.used, value: 1,
        options: .init(attributes: ["feature": feature.rawValue], timestamp: said.time))
    case .timed(let timing): send(timing, said.profile)
    case .problem(let problem, let cause, let request, let words):
      var fields = [ReportFilter.problem: problem.rawValue, ReportFilter.cause: cause.text]
      fields[ReportFilter.request] = request?.rawValue
      for (field, word) in words { fields[field.rawValue] = word.rawValue }
      note(.problem, fields, at: said.time, isFailure: !cause.isEveryday)
      if times > 0 { report(problem, cause, fields, times, at: said.time) }
    case .note(let note, let fields):
      let fields = fields.map { ($0.key.rawValue, $0.value.rawValue) }
      self.note(note, Dictionary(uniqueKeysWithValues: fields), at: said.time)
    case .answered(let request):
      note(.answered, [ReportFilter.request: request.rawValue], at: said.time)
    case .began, .dropped: break
    }
  }

  private func note(
    _ note: ReportNote, _ fields: [String: String], at time: Date, isFailure: Bool = false
  ) {
    let crumb = Breadcrumb(level: isFailure ? .error : .info, category: note.rawValue)
    crumb.timestamp = time
    for (name, text) in fields { crumb.setData(value: text, key: name) }
    SentrySDK.addBreadcrumb(crumb)
    var all: [String: Any] = fields
    all[ReportFilter.time] = time.timeIntervalSince1970
    if isFailure {
      SentrySDK.logger.error(note.rawValue, attributes: all)
    } else {
      SentrySDK.logger.info(note.rawValue, attributes: all)
    }
  }

  private func report(
    _ problem: ReportProblem, _ cause: ReportCause, _ fields: [String: String], _ times: Int,
    at time: Date
  ) {
    let event = Event(level: .error)
    event.timestamp = time
    event.exceptions = [Exception(value: cause.text, type: problem.rawValue)]
    event.tags = fields.merging([ReportFilter.times: String(min(times, 99_999))]) { $1 }
    SentrySDK.capture(event: event)
  }

  private func send(_ timing: ReportTiming, _ profile: ReportProfile?) {
    let isScroll = timing.trace == .scroll
    let value = isScroll ? Double(timing.sizes[.lateMilliseconds] ?? 0) : timing.seconds * 1000
    SentrySDK.metrics.distribution(
      timing.trace.metric, value: value.rounded(),
      options: .init(
        unit: isScroll ? ReportFilter.late : .millisecond,
        timestamp: timing.start + timing.seconds))
    guard let user = filter.withLock({ current?.id }) else { return }
    let envelope = ReportEnvelope(
      timing: timing, user: user, sdk: Self.version, mainThread: mainThread)
    let images = ReportImages(profile?.addresses ?? [])
    let clean = profile?.inside(images.contain)
    guard let data = try? envelope.data(clean, in: images.all),
      let ready = SentrySDK.internal.envelope.deserialize(from: data)
    else { return }
    SentrySDK.internal.envelope.capture(ready)
  }

  /// Of Sentry's library: `Packages/SentryBinary` pins it.
  static let version = "9.38.0"
}

/// The loaded binaries some addresses are in.
struct ReportImages {
  private(set) var all: [ReportEnvelope.Image] = []
  private var ranges: [Range<UInt64>] = []

  init(_ addresses: [UInt64]) {
    guard !addresses.isEmpty else { return }
    for image in SentrySDK.internal.debug.images(forAddresses: addresses) {
      guard let id = ReportFilter.text(image.debugID, .uuid),
        let address = ReportFilter.text(image.imageAddress, .address),
        let start = UInt64(address.dropFirst(2), radix: 16),
        let size = image.imageSize?.uint64Value,
        !ranges.contains(where: { $0.lowerBound == start })
      else { continue }
      ranges.append(start..<start + size)
      all.append(
        .init(
          debugID: id, address: address, size: size, file: ReportFilter.file(image.codeFile)))
    }
  }

  func contain(_ address: String) -> Bool {
    guard let address = UInt64(address.dropFirst(2), radix: 16) else { return false }
    return ranges.contains { $0.contains(address) }
  }
}
