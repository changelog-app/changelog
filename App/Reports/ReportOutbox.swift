import Core
import Foundation

/// Takes what the app says about itself from any thread and hands it on in order, off the main thread. Until the
/// answer is known it waits in memory, and a no throws it away.
final class ReportOutbox: @unchecked Sendable {
  private enum State {
    case waiting([ReportSaid])
    case open(any ReportSender, ReportFiles)
    case shut
  }

  static let most = 300

  private let queue = DispatchQueue(label: "reports", qos: .utility)
  private let lock = NSLock()
  private var isShut: Bool
  // The rest belongs to the queue.
  private var state: State
  private let profiler: ReportProfiler
  private var memory = ReportFiles.Memory()
  private var lastOpened = ReportWord.never
  private var traces = ReportPace(aMinute: 6, anHour: 60)
  private var notes = ReportPace(aMinute: 20, anHour: 200)
  private var counts = ReportPace(aMinute: 30, anHour: 600)
  /// The last save that nobody may hear of.
  private var hushed = Date.distantPast
  private var hidesPass = false
  private var drawers = 0
  private var isOnTrends = false

  init(isShut: Bool, profiler: ReportProfiler = ReportProfiler()) {
    self.isShut = isShut
    self.profiler = profiler
    state = isShut ? .shut : .waiting([])
  }

  func add(_ item: ReportItem, _ time: Date) {
    guard !lock.withLock({ isShut }) else { return }
    queue.async { [self] in take(ReportSaid(item: item, time: time)) }
  }

  // MARK: The answer

  /// Waits for one. What comes until then isn't lost.
  func wait() {
    lock.withLock { isShut = false }
    queue.sync { state = .waiting([]) }
  }

  func open(_ sender: any ReportSender, _ files: ReportFiles) {
    queue.async { [self] in
      guard case .waiting(let said) = state else { return }
      memory = files.memory()
      state = .open(sender, files)
      for said in said { hand(said, to: sender, files) }
    }
  }

  /// Returns once nothing is on its way anymore.
  func shut() {
    lock.withLock { isShut = true }
    queue.sync {
      state = .shut
      memory = ReportFiles.Memory()
      profiler.stop()
    }
  }

  /// Tests wait for everything said before.
  func settle() { queue.sync {} }

  // MARK: The screen

  func opened(_ start: ReportWord, at time: Date) {
    queue.async { [self] in
      guard case .open(let sender, let files) = state else { return }
      lastOpened = Self.since(memory.opened, until: time)
      memory.opened = time
      try? files.save(memory)
      sender.screen(true)
      let fields = [ReportField.start: start, .lastOpened: lastOpened].merging(Self.condition) {
        $1
      }
      hand(ReportSaid(item: .note(.opened, fields), time: time), to: sender, files)
    }
  }

  func left() {
    queue.async { [self] in
      guard case .open(let sender, _) = state else { return }
      sender.screen(false)
    }
  }

  // MARK: One at a time

  private func take(_ said: ReportSaid) {
    var said = said
    look(at: said)
    if isHushed(said) {
      if case .timed(let timing) = said.item { profiler.discard(timing.id) }
      return
    }
    switch said.item {
    case .hush:
      hushed = said.time
      return
    case .began(let id, let trace):
      if case .open = state, drawers == 0 { profiler.start(id, trace) }
      return
    case .dropped(let id): return profiler.discard(id)
    case .timed(var timing):
      timing = timing.nested()
      timing.words.merge(Self.condition) { $1 }
      said.profile = profiler.collect(timing)
      timing.words[.profiled] = said.profile == nil ? .not : .yes
      said.item = .timed(timing)
    default: break
    }
    switch state {
    case .waiting(let others) where others.count < Self.most: state = .waiting(others + [said])
    case .open(let sender, let files): hand(said, to: sender, files)
    default: break
    }
  }

  private func look(at said: ReportSaid) {
    switch said.item {
    case .note(.page, let fields): isOnTrends = fields[.page] == .trends
    case .note(.drawerOpened, _):
      drawers += 1
      profiler.stop()
    case .note(.drawerClosed, _): drawers = max(0, drawers - 1)
    default: break
    }
  }

  /// Long enough for the pass a save starts, also from the Lock Screen.
  private static let hush = 10.0

  /// What a save does, next to one that nobody may hear of. It looks like a drawer that was closed again. On Trends the
  /// drawer, too: it can only be the one for measurements.
  private func isHushed(_ said: ReportSaid) -> Bool {
    if isOnTrends {
      switch said.item {
      case .note(.drawerOpened, _), .note(.drawerClosed, _), .note(.notSaved, _), .used(.plus):
        return true
      case .timed(let timing) where timing.trace == .openDrawer: return true
      default: break
      }
    }
    let isNear = said.time >= hushed && said.time < hushed + Self.hush
    switch said.item {
    case .note(.saved, _), .used(.ring), .used(.drawer): return isNear
    case .note(.syncStarted, _):
      hidesPass = isNear
      return isNear
    case .note(.syncEnded, _): return hidesPass
    case .timed(let timing):
      guard [.saveFromRing, .saveFromDrawer, .sync, .updateWidgets].contains(timing.trace)
      else { return false }
      return said.time >= hushed && timing.start < hushed + Self.hush
    default: return false
    }
  }

  private func hand(_ said: ReportSaid, to sender: any ReportSender, _ files: ReportFiles) {
    // Switched off while this waited in the queue.
    guard !lock.withLock({ isShut }) else { return }
    var said = said
    switch said.item {
    case .used(let feature):
      guard counts.take(feature.rawValue, at: said.time) else { return }
    case .timed(var timing):
      guard traces.take(timing.trace.rawValue, at: said.time) else { return }
      if timing.trace == .openApp || timing.trace == .comeBack {
        // A slow one ends after `opened` has already noted this time.
        let isNoted = memory.opened.map { $0 >= timing.start } ?? false
        timing.words[.lastOpened] =
          isNoted ? lastOpened : Self.since(memory.opened, until: timing.start)
      }
      said.item = .timed(timing)
    case .problem(let problem, let cause, _):
      // What is everyday is only noted, each time.
      guard notes.take(problem.rawValue, at: said.time) else { return }
      guard !cause.isEveryday else { return sender.send(said, times: 0) }
      let times = memory.limits.take("\(problem.rawValue) \(cause.text)", at: said.time)
      try? files.save(memory)
      return sender.send(said, times: times ?? 0)
    case .note(let note, _):
      guard notes.take(note.rawValue, at: said.time) else { return }
    case .answered(let request):
      guard Self.isRare(request), notes.take(request.rawValue, at: said.time) else { return }
    case .began, .dropped, .hush: return
    }
    sender.send(said, times: 1)
  }

  /// What each pass asks is in its times.
  private static func isRare(_ request: ReportRequest) -> Bool {
    ![.uploads, .addUpload, .putWidgetBox, .myLog, .logStatus, .logPeople, .other].contains(request)
  }

  private static var condition: [ReportField: ReportWord] {
    let phone = ProcessInfo.processInfo
    let heat: ReportWord =
      switch phone.thermalState {
      case .fair: .fair
      case .serious: .serious
      case .critical: .critical
      default: .nominal
      }
    return [.lowPower: phone.isLowPowerModeEnabled ? .yes : .not, .heat: heat]
  }

  static func since(_ last: Date?, until now: Date) -> ReportWord {
    guard let last else { return .never }
    return switch now.timeIntervalSince(last) {
    case ..<300: .under5Minutes
    case ..<3600: .under1Hour
    case ..<86_400: .under1Day
    default: .longer
    }
  }
}
