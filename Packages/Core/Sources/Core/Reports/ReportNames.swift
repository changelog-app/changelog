import Foundation

// Everything a crash or usage report can name. What isn't here doesn't leave the iPhone: `ReportFilter` drops it
// (ADR 0029). Never a name that tells what was logged: no kind of entry, no drawer by its name, nothing about the Live
// Activity, which only a feed has.

/// Counted each time.
public enum ReportFeature: String, CaseIterable, Sendable {
  case trends, growth, ring, drawer, plus, widget, siri, sharing, estimate, backup
}

/// What is timed, from a tap or a start until the iPhone shows the result.
public enum ReportTrace: String, CaseIterable, Sendable {
  case openApp = "open app"
  /// From the background, until the log was read again.
  case comeBack = "come back"
  case openDrawer = "open drawer"
  case saveFromRing = "save from ring"
  case saveFromDrawer = "save from drawer"
  case openTrends = "open Trends"
  case scroll
  case sync
  case updateWidgets = "update widgets"

  public var metric: String {
    "app.speed." + rawValue.lowercased().replacingOccurrences(of: " ", with: "_")
  }
}

/// Each says what happens in it. Steps can hold steps.
public enum ReportStep: String, CaseIterable, Sendable {
  // The start
  case startProcess = "start process"
  case setUpApp = "set up app"
  case checkIntroduction = "check introduction"
  case openWindow = "open window"
  case layOut = "lay out first page"
  case setUpSharing = "set up sharing"
  case restoreSharing = "restore sharing"
  case readKey = "read key"
  // The journal
  case waitForJournal = "wait for journal"
  /// Back from it, until the main thread has time.
  case waitForMain = "wait for main thread"
  case prepareJournal = "prepare journal"
  case readJournal = "read journal"
  case decodeJournal = "decode journal"
  case checkEntry = "check entry"
  case writeEntry = "write entry"
  case readBack = "read back"
  case markForSync = "mark for sync"
  case foldJournal = "fold journal"
  case summarizeJournal = "summarize journal"
  case readDetails = "read details"
  // The screens
  case showEntries = "show entries"
  case groupDays = "group days"
  case groupTrends = "group Trends"
  case calculateTrends = "calculate Trends"
  case prepareDrawer = "prepare drawer"
  case updateScreens = "update screens"
  case draw
  // Widgets
  case handToWidgets = "hand to widgets"
  case buildWidgetData = "build widget data"
  case writeWidgetData = "write widget data"
  case askForReload = "ask widgets to reload"
  // Sharing
  case scheduleUpload = "schedule upload"
  case waitForPass = "wait for earlier pass"
  case checkMembership = "check membership"
  case checkKey = "check key"
  case download
  case askServer = "ask server"
  case connect
  /// The server's work and the way there and back.
  case waitForAnswer = "wait for answer"
  case receive = "receive answer"
  case decrypt
  case merge
  case findUnsent = "find unsent"
  case encrypt
  case upload
  case sendWidgetData = "send widget data"
  case saveSyncState = "save sync state"
  case readSyncState = "read sync state"
}

/// How much a step handled. Never what.
public enum ReportSize: String, CaseIterable, Sendable {
  case bytes, lines, entries, days, uploads
  case bytesSent = "bytes_sent"
  case bytesReceived = "bytes_received"
  /// How late the pictures of a second came while scrolling.
  case lateMilliseconds = "late_ms_per_s"
  /// What no step covers.
  case uncoveredMilliseconds = "uncovered_ms"

  /// Two digits. Whatever one entry can cause is the same lowest step: a line's length would tell a feed from a diaper,
  /// two lines at once a feed with its end, and a larger upload a long note. What is small is never why it was slow.
  public func rounded(_ value: Int) -> Int {
    guard value > 0 else { return 0 }
    let lowest =
      switch self {
      // 500 of the longest emoji fill an upload of 66 KB.
      case .bytes, .bytesSent, .bytesReceived: 100_000
      case .lines, .entries, .days, .uploads: 10
      case .lateMilliseconds, .uncoveredMilliseconds: 1
      }
    guard value > lowest else { return lowest }
    var step = 1
    while value / step >= 100 { step *= 10 }
    if lowest == 10 { step = max(step, 10) }
    return (value + step / 2) / step * step
  }
}

/// What didn't work.
public enum ReportProblem: String, CaseIterable, Sendable {
  case openJournal = "open journal"
  case upgradeJournal = "upgrade journal"
  case readJournal = "read journal"
  case saveEntry = "save entry"
  case mergeEntries = "merge entries"
  case saveSyncState = "save sync state"

  case readKey = "read key"
  case saveKey = "save key"
  case copyKeyToICloud = "copy key to iCloud"
  case readWidgetKey = "read widget key"
  case saveWidgetKey = "save widget key"
  case deleteKeys = "delete keys"

  case askServer = "ask server"
  case syncPass = "sync"
  case listen = "listen for entries"
  case finishInBackground = "finish sync in background"

  case signIn = "sign in"
  case signOut = "sign out"
  case deleteAccount = "delete account"
  case checkSharing = "check sharing"
  case startSharing = "start or join log"
  case loadSharedLog = "load shared log"
  case makeInvite = "make invite"
  case takeKey = "take key from code"
  case updateSharing = "update sharing"
  case endSharing = "end sharing"
  case restoreSharing = "restore sharing"
  case openCamera = "open camera"

  case getPushAddress = "get push address"
  case registerPush = "register for push"
  case updateWidgets = "update widgets"

  case makeBackup = "make backup"
  case readBackup = "read backup"
  case restoreBackup = "restore backup"
  case shareBackup = "share backup"
  case importEntries = "import entries"

  case decideIntroduction = "decide introduction"
  case saveIntroduction = "save introduction"
  case clearOldSession = "clear old session"
  case erasePhone = "erase iPhone"
  case finishErase = "finish erase"
}

/// What a request asked the server for.
public enum ReportRequest: String, CaseIterable, Sendable {
  case startLog = "start_log"
  case lookAtInvite = "look_at_invite"
  case joinLog = "join_log"
  case returnToLog = "return_to_log"
  case myLogs = "my_logs"
  case myLog = "my_log_by_nonce"
  case logStatus = "log_status"
  case logPeople = "log_people"
  case createInvite = "create_invite"
  case addUpload = "add_upload"
  case putWidgetBox = "put_widget_box"
  case registerDevice = "register_push_device"
  case registerWidgetKey = "register_widget_key"
  case severalDevices = "members_on_several_devices"
  case uploads, logs, members, devices, other

  /// From the last part of an address. Nothing else of it, and nothing that isn't here.
  public init(_ url: URL?) {
    self = (url?.lastPathComponent).flatMap(Self.init(rawValue:)) ?? .other
  }
}

/// Something that happened and explains what came after it.
public enum ReportNote: String, CaseIterable, Sendable {
  case opened = "app opened"
  case left = "app left"
  case woken = "woken by push"
  case page
  case drawerOpened = "drawer opened"
  case drawerClosed = "drawer closed"
  case saved
  case notSaved = "not saved"
  case syncStarted = "sync started"
  case syncEnded = "sync ended"
  case answered = "server answered"
  case sharing
  case permissions
  case problem
}

public enum ReportField: String, CaseIterable, Sendable {
  /// Of a start
  case start
  case lastOpened = "last_opened"
  case lowPower = "low_power"
  case heat
  /// Whether iOS looked at the running code meanwhile, which slows it a little.
  case profiled
  case page, result, sharing, camera
  case backgroundRefresh = "background_refresh"
  case liveActivities = "live_activities"
}

public enum ReportWord: String, CaseIterable, Sendable {
  case yes
  case not = "no"
  case cold, warm
  case under5Minutes = "under 5 min"
  case under1Hour = "under 1 hour"
  case under1Day = "under 1 day"
  case longer, never
  case nominal, fair, serious, critical
  case today, trends, settings, introduction
  case allowed, denied, restricted
  case notAsked = "not asked"
  // How a pass or a step of sharing ended
  case done, failed, canceled, ended, offline, unavailable, authentication, unauthorized
  case invalidResponse = "invalid answer"
  case limitReached = "limit reached"
  case keyMissing = "key missing"
  case keyNotReadable = "key not readable"
  case needsUpdate = "needs update"
  // Steps of sharing
  case signIn = "sign in"
  case check, start, load, invite, key, update, end

  /// A step of sharing that worked. Nil: not one of them.
  public init?(sharing step: ReportProblem) {
    switch step {
    case .signIn: self = .signIn
    case .checkSharing: self = .check
    case .startSharing: self = .start
    case .loadSharedLog: self = .load
    case .makeInvite: self = .invite
    case .takeKey: self = .key
    case .updateSharing: self = .update
    case .endSharing: self = .end
    default: return nil
    }
  }

  /// How a pass ended, by the code the engine keeps.
  public init(pass code: String?) {
    self =
      switch code.map(SyncFailure.init(rawValue:)) {
      case nil: .done
      case .some(nil): .failed
      case .offline: .offline
      case .unavailable: .unavailable
      case .authentication: .authentication
      case .unauthorized: .unauthorized
      case .invalidResponse: .invalidResponse
      case .limitReached: .limitReached
      case .keyMissing: .keyMissing
      case .keyNotReadable: .keyNotReadable
      case .needsUpdate: .needsUpdate
      }
  }
}
