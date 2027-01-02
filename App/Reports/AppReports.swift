import Core
import Foundation
import Observation

/// Crash and usage reports: asked once, off until a yes, off again at any time. Until a yes there is no file, no ID, no
/// request, and Sentry doesn't start. ADR 0029.
@MainActor @Observable
final class AppReports {
  enum Answer { case open, agreed, declined }

  struct Phone {
    /// Nil in a build without Sentry's address: nobody is asked and nothing is sent.
    var sender: (any ReportSender)?
    var files: ReportFiles
    /// What Sentry itself writes. None of it is there as long as nobody said yes.
    var traces: [URL]
    var sampler = ReportProfiler.Sampler.none
    var now: () -> Date = { .now }
    /// The first picture of the app matters more.
    var pause = Duration.seconds(1)
  }

  /// Nil until something needs it, and while the iPhone can't read it before its first unlock.
  private(set) var answer: Answer?
  @ObservationIgnored let outbox: ReportOutbox
  @ObservationIgnored private let phone: Phone
  @ObservationIgnored private let profiler: ReportProfiler
  @ObservationIgnored private var consent: ReportFiles.Consent?
  @ObservationIgnored private var running: [ReportTrace: StepTimes] = [:]
  @ObservationIgnored private var scrolling: StepTimes?
  @ObservationIgnored private var tap: (trace: ReportTrace, at: ContinuousClock.Instant)?
  @ObservationIgnored private var handed: ContinuousClock.Instant?
  @ObservationIgnored private var start: Task<Void, Never>?
  @ObservationIgnored private var isOpen = false
  @ObservationIgnored private var hasOpened = false
  @ObservationIgnored private var wasOnScreen = false
  @ObservationIgnored private var isAway = false
  @ObservationIgnored private let disk = DispatchQueue(label: "reports.files", qos: .utility)

  init(phone: Phone) {
    self.phone = phone
    profiler = ReportProfiler(phone.sampler, now: phone.now)
    outbox = ReportOutbox(isShut: phone.sender == nil, profiler: profiler)
  }

  var isAvailable: Bool { phone.sender != nil }
  /// Whether the question is still open.
  var asks: Bool { read() == .open }
  /// Until the answer is read, times are noted. A no throws them away.
  private var listens: Bool { isAvailable && (answer == nil || answer == .agreed) }

  /// Nobody is asked while a feed runs, something else is open, or a backup or account action isn't done.
  static func isQuiet(_ summary: Summary?, isBusy: Bool, hasSheet: Bool) -> Bool {
    guard let summary else { return false }
    return summary.openNursing == nil && !isBusy && !hasSheet
  }

  /// Not from a view's body: the first call changes `answer`.
  @discardableResult
  func read() -> Answer? {
    if let answer { return answer }
    guard isAvailable else { return nil }
    do {
      consent = try phone.files.consent()
      answer = try consent != nil ? .agreed : phone.files.isDeclined() ? .declined : .open
    } catch { return nil }
    guard consent == nil else { return answer }
    outbox.shut()
    dropAll()
    // A yes to an older question, or a switch-off that hadn't deleted everything when the app ended.
    disk.async { [files = phone.files, traces = phone.traces] in
      try? files.eraseYes()
      for url in traces { try? LocalErase.remove(url) }
    }
    return answer
  }

  // MARK: The answer

  func answer(_ share: Bool) {
    guard isAvailable, !share || answer != .agreed else { return }
    forget()
    if share {
      let consent = ReportFiles.Consent(since: phone.now())
      if (try? phone.files.agree(consent)) != nil {
        self.consent = consent
        answer = .agreed
        outbox.wait()
        return
      }
      // A yes that can't be kept is none.
    }
    try? phone.files.decline()
    answer = .declined
  }

  /// Erase this iPhone: as new, with the question open again. Also in a build that can't send: an earlier one could.
  func erase() throws {
    forget()
    try phone.files.erase()
    for url in phone.traces { try LocalErase.remove(url) }
    answer = nil
  }

  /// Sending stops first. Then goes what waits, here and in Sentry's folder, and the ID.
  private func forget() {
    dropAll()
    phone.sender?.stop()
    outbox.shut()
    (start, consent, isOpen) = (nil, nil, false)
    // After what `read` still deletes.
    disk.sync { try? phone.files.eraseYes() }
  }

  // MARK: On the screen

  /// The app is on the screen with the log, now or again. Starts after a yes.
  /// - Returns: Whether it was news.
  @discardableResult
  func opened(_ features: () -> [ReportFeature]) async -> Bool {
    try? await Task.sleep(for: phone.pause)
    guard !Task.isCancelled, read() == .agreed else { return false }
    await startSending()
    // Left while Sentry started: the next opening is the first one.
    guard !isOpen, !Task.isCancelled, answer == .agreed else { return false }
    isOpen = true
    outbox.opened(hasOpened ? .warm : .cold, at: phone.now())
    hasOpened = true
    for feature in features() { use(feature) }
    return true
  }

  func left() {
    isAway = true
    dropAll()
    guard isOpen else { return }
    isOpen = false
    outbox.add(.note(.left, [:]), phone.now())
    outbox.left()
  }

  /// The first time, or again. Something over the app, like a call, isn't coming back.
  func comesToScreen(isLate: Bool) {
    wasOnScreen = true
    if isLate { drop(.openApp) }
    if isAway, hasOpened || isLate { begin(.comeBack) }
    isAway = false
  }

  /// Also without a screen, or with one that never opens: what went wrong then has to get out, too.
  func startSending() async {
    guard read() == .agreed, let consent, let sender = phone.sender else { return }
    if start == nil {
      start = Task { [outbox, files = phone.files] in
        await sender.start(consent)
        if self.consent == consent { outbox.open(sender, files) }
      }
    }
    await start?.value
    // Switched off in between. On again is the next call's.
    if self.consent == nil { sender.stop() }
  }

  /// Before iOS stops the app again. Without a screen nothing else would start it.
  func sendsFromBackground() async {
    guard !isOpen else { return }
    await startSending()
    outbox.left()
  }

  func use(_ feature: ReportFeature) { say(.used(feature)) }

  private func say(_ item: ReportItem) { if listens { outbox.add(item, phone.now()) } }

  // MARK: Times

  @discardableResult
  func begin(_ trace: ReportTrace, at start: ContinuousClock.Instant = .now) -> StepTimes? {
    guard listens else { return nil }
    drop(trace)
    let times = StepTimes(trace, at: start)
    running[trace] = times
    times.comeToFront()
    handed = nil
    say(.began(times.id, trace))
    giveUp(on: trace, times)
    return times
  }

  /// A drawer that never opens must not wait for the next one, nor a start in the background for its screen. One with a
  /// screen counts however long it takes.
  private func giveUp(on trace: ReportTrace, _ times: StepTimes) {
    let seconds = [ReportTrace.openApp: 8, .openDrawer: 10][trace] ?? 30
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard let self, running[trace] === times, trace != .openApp || !wasOnScreen else { return }
      drop(trace)
    }
  }

  /// A start can only be looked at from its first moment, so this one reads the yes long before anything else does, off
  /// the main thread.
  func profileStart(_ times: StepTimes) {
    guard phone.now() < ReportProfiler.end else { return }
    DispatchQueue.global(qos: .userInitiated).async { [profiler, files = phone.files] in
      guard (try? files.consent()) != nil else { return }
      profiler.start(times.id)
    }
  }

  /// A tap that should save something. Counts only if the store then saves.
  func tapped(_ trace: ReportTrace) { tap = (trace, .now) }

  /// - Parameter words: The entry's.
  func saves(_ words: [ReportField: ReportWord]) {
    defer { tap = nil }
    guard let tap, tap.at.duration(to: .now) < .seconds(2) else { return }
    // One save at a time. One that never showed must not count with the next.
    drop(.saveFromRing, .saveFromDrawer)
    let times = begin(tap.trace, at: tap.at)
    for (field, word) in words { times?.set(field, word) }
  }

  /// The screens have what they need, and draw it next.
  func handsOver() { if !running.isEmpty { handed = .now } }

  /// The next picture shows it.
  func end(_ trace: ReportTrace, _ words: [ReportField: ReportWord] = [:]) {
    guard let times = running.removeValue(forKey: trace) else { return }
    for (field, word) in words { times.set(field, word) }
    if let handed { times.add(.updateScreens, from: handed) }
    handed = nil
    let now = ContinuousClock.now
    NextPicture.run { [weak self] in
      times.add(.draw, from: now)
      times.leaveFront()
      self?.say(.timed(times.result()))
    }
  }

  func drop(_ traces: ReportTrace...) { for trace in traces { drop(trace) } }

  private func drop(_ trace: ReportTrace) {
    guard let times = running.removeValue(forKey: trace) else { return }
    times.leaveFront()
    outbox.add(.dropped(times.id), phone.now())
  }

  /// The app left the screen: what runs now would count the time away. Not its start, which has no screen yet.
  func dropAll() {
    for trace in running.keys where trace != .openApp || wasOnScreen { drop(trace) }
    (tap, handed) = (nil, nil)
    scrolled(nil)
  }

  /// An entry shows. Counts for the way it was logged, if one of these two was.
  func entryShows() {
    let ways: [(ReportTrace, ReportFeature)] = [(.saveFromRing, .ring), (.saveFromDrawer, .drawer)]
    for (trace, feature) in ways where running[trace] != nil {
      use(feature)
      end(trace)
    }
  }

  func scrolls() {
    guard listens else { return }
    let times = StepTimes(.scroll)
    scrolling = times
    say(.began(times.id, .scroll))
  }

  /// - Parameter late: Milliseconds a second. Nil: too short to say, or the app left.
  func scrolled(_ late: Int?) {
    guard let times = scrolling else { return }
    scrolling = nil
    guard let late else { return outbox.add(.dropped(times.id), phone.now()) }
    var timing = times.result()
    timing.sizes[.lateMilliseconds] = late
    say(.timed(timing))
  }
}
