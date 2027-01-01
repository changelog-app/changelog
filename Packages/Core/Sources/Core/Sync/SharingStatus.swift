import Foundation

extension JoinSummary {
  public func historyTitle(calendar: Calendar = .current, locale: Locale = .current) -> String {
    guard let first = firstDay, let last = lastDay else { return "No entries" }
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
      .month(.abbreviated).day()
    let dateStyle =
      calendar.isDate(first, equalTo: last, toGranularity: .year) ? style : style.year()
    let range =
      first == last
      ? first.formatted(dateStyle)
      : "\(first.formatted(dateStyle)) to \(last.formatted(dateStyle))"
    let entries = count == 1 ? "entry" : "entries"
    return "\(count) \(entries) · \(range)"
  }
}

public struct SharingStatus: Equatable, Sendable {
  public enum Phase: Sendable {
    case opening, checkFailed, notEnrolled, redeemedUnresolved, active, ended
  }

  public enum Retry: Sendable { case membership, roster, pass }
  public enum ReportState: String, Sendable { case off, waiting, failed, synced }

  public struct Member: Sendable {
    public let displayName: String
    public let isSelf: Bool
    public let isOwner: Bool

    public init(displayName: String, isSelf: Bool, isOwner: Bool) {
      self.displayName = displayName
      self.isSelf = isSelf
      self.isOwner = isOwner
    }
  }

  public let phase: Phase
  public let relationship: String?
  public let health: String
  public let lastSuccess: String?
  public let details: [String]
  public let retry: Retry?
  public let reportState: ReportState
  public let showsOfflineIcon: Bool

  public var showsProblem: Bool {
    switch phase {
    case .checkFailed, .redeemedUnresolved: true
    case .active: !health.isEmpty || !details.isEmpty
    default: false
    }
  }

  public var value: String {
    [relationship, health].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
  }

  public init(
    phase: Phase, roster: [Member]?, diagnostics: SyncDiagnostics?,
    failure: SyncFailure? = nil, passFailure: SyncFailure? = nil,
    knownEnrollment: Bool = false, historyKnown: Bool = true, now: Date = Date()
  ) {
    self.phase = phase
    let report = phase == .active ? diagnostics : nil
    let summary = Self.summary(phase, roster, report, phase == .active ? failure : nil)
    reportState = summary.state
    let enrolled = phase == .active || (phase == .checkFailed && knownEnrollment)
    let history = enrolled ? diagnostics : nil
    let outage = failure ?? passFailure
    showsOfflineIcon = enrolled && (outage == .offline || outage == .unavailable)
    let error = outage?.rawValue ?? report?.lastErrorCode
    let displayHealth: String
    if phase == .checkFailed {
      relationship = enrolled ? "Shared log" : nil
      displayHealth =
        enrolled ? (failure == .offline ? "Offline" : "Couldn’t sync") : "Couldn’t check sharing"
    } else {
      relationship = summary.relationship
      if phase == .active, let error {
        displayHealth = error == SyncFailure.offline.rawValue ? "Offline" : "Couldn’t sync"
      } else {
        displayHealth = summary.health
      }
    }
    health = displayHealth
    details =
      history.map {
        Self.details($0, showCount: historyKnown && (!displayHealth.isEmpty || $0.clockSkewWarning))
      } ?? []
    let activeProblem = phase == .active && (!health.isEmpty || !details.isEmpty)
    // Another pass can't settle a conflict.
    retry = summary.retry ?? (activeProblem && health != Self.conflict ? .pass : nil)
    if let history, historyKnown {
      lastSuccess =
        history.lastSync.map {
          let today = Calendar.current.isDate($0, inSameDayAs: now)
          return $0.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
        } ?? "Never"
    } else {
      lastSuccess = nil
    }
  }

  private static let conflict = "Sync conflict"

  private struct Summary {
    let relationship: String?
    let health: String
    let state: ReportState
    let retry: Retry?

    init(
      _ relationship: String?, _ health: String, _ state: ReportState = .waiting,
      retry: Retry? = nil
    ) {
      self.relationship = relationship
      self.health = health
      self.state = state
      self.retry = retry
    }
  }

  private static func summary(
    _ phase: Phase, _ roster: [Member]?, _ report: SyncDiagnostics?, _ failure: SyncFailure?
  ) -> Summary {
    switch phase {
    case .ended: return Summary("Sharing ended", "", .off)
    case .opening, .checkFailed:
      return Summary(nil, "Checking sharing…", retry: phase == .checkFailed ? .membership : nil)
    case .notEnrolled: return Summary("This iPhone only", "", .off)
    case .redeemedUnresolved:
      return Summary(relationship(roster, offline: false) ?? "Shared log", "Finish setup")
    case .active: break
    }

    let errorCode = failure?.rawValue ?? report?.lastErrorCode
    let offline = errorCode == SyncFailure.offline.rawValue
    guard let relationship = relationship(roster, offline: offline) else {
      return Summary("Shared log", offline ? "Offline" : "Checking caregivers…", retry: .roster)
    }
    if offline { return Summary(relationship, "Offline", retry: .pass) }
    if report?.status == .failed || errorCode != nil {
      return Summary(relationship, "Couldn’t sync", .failed, retry: .pass)
    }
    guard let report, report.lastSync != nil else {
      return Summary(relationship, "Waiting to sync")
    }
    if report.pendingCount > 0 { return Summary(relationship, "Waiting to sync") }
    if report.integrityConflictCount > 0 { return Summary(relationship, conflict, .failed) }
    if report.heldCount > 0 { return Summary(relationship, "Entries on hold") }
    guard report.status == .synced else { return Summary(relationship, "Waiting to sync") }
    return Summary(relationship, "", .synced)
  }

  private static func relationship(_ roster: [Member]?, offline: Bool) -> String? {
    guard let roster, let current = roster.first(where: \.isSelf) else { return nil }
    if roster.count == 1 && current.isOwner { return "Just you" }
    guard let other = roster.first(where: { !$0.isSelf }) else { return nil }
    let name = other.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return nil }
    return offline ? "Last shared with \(name)" : "Shared with \(name)"
  }

  private static func waiting(_ count: Int) -> String {
    count == 1 ? "1 entry waiting" : "\(count) entries waiting"
  }

  private static func details(_ report: SyncDiagnostics, showCount: Bool) -> [String] {
    var lines: [String] = []
    let count = report.pendingCount
    if showCount {
      lines.append(waiting(count))
    }
    let conflicts = report.integrityConflictCount
    if conflicts > 0 {
      let label = conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts"
      lines.append("\(label) · This iPhone kept its copy.")
    }
    if report.unreadableCount > 0 {
      let saves = report.unreadableCount == 1 ? "1 save" : "\(report.unreadableCount) saves"
      lines.append("\(saves) from the shared log can’t be read on this iPhone.")
    }
    let held = report.heldCount
    if held > 0 { lines.append(held == 1 ? "1 entry on hold" : "\(held) entries on hold") }
    if report.clockSkewWarning {
      lines.append("This iPhone’s clock may be off. Check Date & Time in Settings.")
    }
    return lines
  }
}
