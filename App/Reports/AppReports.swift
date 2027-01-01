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
    /// Sentry's own folder. Empty as long as nobody said yes.
    var cache: URL
    var defaults = UserDefaults.standard
    var now: () -> Date = { .now }
    var calendar: () -> Calendar = { .current }
    /// The first picture of the app matters more.
    var pause = Duration.seconds(1)
  }

  /// A no may travel in a backup: whoever said no isn't asked again on the next iPhone.
  static let declinedKey = "reportsDeclined"

  /// Nil until something needs it, and while the iPhone can't read it before its first unlock.
  private(set) var answer: Answer?
  @ObservationIgnored private let phone: Phone
  @ObservationIgnored private var consent: ReportFiles.Consent?
  @ObservationIgnored private var days: [ReportDay]?
  @ObservationIgnored private var running: [ReportDay.Speed: ContinuousClock.Instant] = [:]
  @ObservationIgnored private var start: Task<Void, Never>?
  @ObservationIgnored private let disk = DispatchQueue(label: "reports", qos: .utility)

  init(phone: Phone) { self.phone = phone }

  var isAvailable: Bool { phone.sender != nil }
  /// Whether the question is still open.
  var asks: Bool { read() == .open }
  private var isOn: Bool { read() == .agreed }

  /// Not from a view's body: the first call changes `answer`.
  @discardableResult
  func read() -> Answer? {
    if let answer { return answer }
    guard isAvailable else { return nil }
    do { consent = try phone.files.consent() } catch { return nil }
    answer =
      consent != nil ? .agreed : phone.defaults.bool(forKey: Self.declinedKey) ? .declined : .open
    // The app can end before a switch-off has deleted everything.
    if consent == nil { disk.async { [cache = phone.cache] in try? LocalErase.remove(cache) } }
    return answer
  }

  // MARK: The answer

  func answer(_ share: Bool) {
    guard isAvailable, !share || answer != .agreed else { return }
    forget()
    if share {
      let consent = ReportFiles.Consent(since: phone.now())
      if (try? phone.files.agree(consent)) != nil {
        phone.defaults.removeObject(forKey: Self.declinedKey)
        self.consent = consent
        answer = .agreed
        return
      }
      // A yes that can't be kept is none.
      try? phone.files.erase()
    }
    phone.defaults.set(true, forKey: Self.declinedKey)
    answer = .declined
  }

  /// Erase this iPhone: as new, with the question open again. Also in a build that can't send: an earlier one could.
  func erase() throws {
    forget()
    try disk.sync {
      try phone.files.erase()
      try LocalErase.remove(phone.cache)
    }
    phone.defaults.removeObject(forKey: Self.declinedKey)
    answer = nil
  }

  /// Sending stops first. Then goes what waits, here and in Sentry's folder, and the ID.
  private func forget() {
    phone.sender?.stop()
    start = nil
    consent = nil
    days = nil
    running = [:]
    disk.sync { try? phone.files.erase() }
  }

  // MARK: One day

  /// Today is on screen, now or again. Starts after a yes, and sends the days before this one.
  func opened(_ state: () -> (entries: Int, on: [ReportDay.Feature])) async {
    guard isOn else { return }
    try? await Task.sleep(for: phone.pause)
    guard !Task.isCancelled, let consent, let sender = phone.sender else { return }
    let (entries, features) = state()
    let logSize = ReportDay.LogSize(entries: entries)
    change { day in
      var isNew = day.logSize != logSize
      day.logSize = logSize
      for feature in features where day.use(feature) { isNew = true }
      return isNew
    }
    if start == nil {
      start = Task { await sender.start(consent, logSize: logSize) }
    }
    await start?.value
    guard self.consent == consent else {
      // Switched off in between. On again is the next call's.
      if self.consent == nil { sender.stop() }
      return
    }
    let today = ReportDay.date(of: phone.now(), calendar: phone.calendar())
    let all = loaded()
    let over = all.filter { $0.date < today }
    guard !over.isEmpty else { return }
    sender.send(over)
    days = all.filter { $0.date >= today }
    save()
  }

  /// Once a day, never which entry or when.
  func use(_ feature: ReportDay.Feature) {
    guard isOn else { return }
    change { $0.use(feature) }
  }

  private func loaded() -> [ReportDay] {
    if let days { return days }
    let read = phone.files.days()
    days = read
    return read
  }

  private func change(_ edit: (inout ReportDay) -> Bool) {
    var all = loaded()
    let today = ReportDay(phone.now(), calendar: phone.calendar())
    var day = all.last?.date == today.date ? all.removeLast() : today
    guard edit(&day) else { return }
    days = all + [day]
    save()
  }

  private func save() {
    guard let days else { return }
    disk.async { [files = phone.files] in try? files.save(days) }
  }

  /// Tests wait for the file.
  func saved() { disk.sync {} }

  // MARK: Speed

  func begin(_ speed: ReportDay.Speed, at start: ContinuousClock.Instant = .now) {
    guard isOn else { return }
    // One save at a time. One that never showed must not count with the next.
    if speed == .ringSave || speed == .drawerSave { drop(.ringSave, .drawerSave) }
    running[speed] = start
  }

  /// The next picture shows it.
  func end(_ speed: ReportDay.Speed) {
    guard let start = running.removeValue(forKey: speed) else { return }
    NextPicture.run { [weak self] in self?.add(speed, milliseconds: start.duration(to: .now)) }
  }

  func drop(_ speeds: ReportDay.Speed...) {
    for speed in speeds { running[speed] = nil }
  }

  /// The app left the screen: what runs now would count the time away.
  func dropAll() { running = [:] }

  /// An entry shows. Counts for the way it was logged, if one of these two was.
  func entryShows() {
    let ways: [(ReportDay.Speed, ReportDay.Feature)] = [(.ringSave, .ring), (.drawerSave, .drawer)]
    for (speed, feature) in ways where running[speed] != nil {
      use(feature)
      end(speed)
    }
  }

  private func add(_ speed: ReportDay.Speed, milliseconds time: Duration) {
    add(speed, time / .milliseconds(1))
  }

  func add(_ speed: ReportDay.Speed, _ value: Double) {
    guard isOn else { return }
    change {
      $0.add(speed, value)
      return true
    }
  }
}
