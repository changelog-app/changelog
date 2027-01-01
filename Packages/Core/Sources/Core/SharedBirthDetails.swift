import Foundation

/// A change made in a shared log, until the log has decided about it.
public struct WaitingDetail<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
  public let change: BirthDetail<Value>
  /// The change this phone showed before, and all that one had replaced here unsent. The log lets
  /// the change replace any of them, whatever the clocks say.
  public let seen: [UUID]
  /// Set by "include": counts only while the log's row is still the one the question was about.
  public let agreedRevision: Int64?

  public init(change: BirthDetail<Value>, seen: [UUID] = [], agreedRevision: Int64? = nil) {
    self.change = change
    self.seen = seen
    self.agreedRevision = agreedRevision
  }

  fileprivate func holds(for row: BirthDetailsRow) -> Bool {
    agreedRevision.map { $0 == row.revision } ?? true
  }

  fileprivate init?(
    _ change: BirthDetail<Value>?, after waiting: Self?, or stored: BirthDetail<Value>?,
    agreedRevision: Int64?
  ) {
    guard let change else { return nil }
    let seen = waiting.map { $0.seen + [$0.change.id] } ?? stored.map { [$0.id] } ?? []
    self.init(change: change, seen: seen, agreedRevision: agreedRevision)
  }
}

/// What to send, one change per field at most. Bound to its log by the caller's scope.
public struct WaitingBirthDetails: Codable, Equatable, Sendable {
  public var birthDate: WaitingDetail<BirthDate>?
  public var sex: WaitingDetail<BabySex>?

  public init(
    birthDate: WaitingDetail<BirthDate>? = nil, sex: WaitingDetail<BabySex>? = nil
  ) {
    self.birthDate = birthDate
    self.sex = sex
  }

  var isEmpty: Bool { birthDate == nil && sex == nil }
  var ids: [UUID] { [birthDate?.change.id, sex?.change.id].compactMap(\.self) }
}

/// One phone's stretch in one log. Nothing else may read or send its details.
struct BirthDetailsEnrollment: Codable, Equatable, Sendable {
  let accountID: UUID
  let logID: UUID
  let id: UUID
}

struct SharedBirthDetails: Codable, Equatable, Sendable {
  let enrollment: BirthDetailsEnrollment
  /// What the log's uploads come to so far.
  var row = BirthDetailsRow()
  /// Only a newer change here, or the log's decision about this very change, ends the wait.
  var waiting = WaitingBirthDetails()
  /// The changes this phone has decided about. Nil: none yet.
  private(set) var decided: Set<UUID>?

  var details: BirthDetails {
    BirthDetails(
      birthDate: waiting.birthDate?.change ?? row.details.birthDate,
      sex: waiting.sex?.change ?? row.details.sex)
  }

  mutating func change(_ change: BirthDetailChange, agreedRevision: Int64? = nil, now: Date) {
    var details = details
    details.apply(change, now: now)
    switch change {
    case .birthDate:
      waiting.birthDate = .init(
        details.birthDate, after: waiting.birthDate, or: row.details.birthDate,
        agreedRevision: agreedRevision)
    case .sex:
      waiting.sex = .init(
        details.sex, after: waiting.sex, or: row.details.sex, agreedRevision: agreedRevision)
    }
  }

  /// Takes a line of the log. Reading one again changes nothing.
  /// - Parameter uploadedAt: The server's time of its upload.
  mutating func apply(_ line: BirthDetailsLine, uploadedAt: Date) {
    var rules = BirthDetailsServer(row: row, decided: decided ?? [])
    rules.put(line, uploadedAt: uploadedAt)
    row = rules.row
    decided = rules.decided.isEmpty ? nil : rules.decided
    if let id = waiting.birthDate?.change.id, rules.decided.contains(id) { waiting.birthDate = nil }
    if let id = waiting.sex?.change.id, rules.decided.contains(id) { waiting.sex = nil }
  }

  /// This phone has read the log to its end. Before that, a yes could still be in what is unread.
  mutating func reachEnd() { dropExpired() }

  /// Any yes is still about the row the question showed.
  var answerHolds: Bool {
    waiting.birthDate?.holds(for: row) != false && waiting.sex?.holds(for: row) != false
  }

  /// A yes covers one row. With another one the log has these values by now, or keeps its own.
  private mutating func dropExpired() {
    if waiting.birthDate?.holds(for: row) == false { waiting.birthDate = nil }
    if waiting.sex?.holds(for: row) == false { waiting.sex = nil }
  }

  /// A yes said the log had none. With a part of it unread, nobody knows. Changes made while sharing
  /// stay.
  fileprivate mutating func dropAnswer() {
    if waiting.birthDate?.agreedRevision != nil { waiting.birthDate = nil }
    if waiting.sex?.agreedRevision != nil { waiting.sex = nil }
  }

  /// A new question starts over, what the log has decided stays.
  fileprivate func asked(seeing row: BirthDetailsRow) -> Self {
    var details = Self(enrollment: enrollment, row: row)
    details.decided = decided
    return details
  }
}

/// Everything one phone knows about birth date and sex, and the rules for it. One file beside the
/// journal, not a journal entry: older versions would count that as unreadable and refuse their
/// backups.
///
/// The phone keeps each change until the log has decided, and sends it again if no answer came.
/// The log decides about each change once, see `BirthDetailsServer`.
struct StoredBirthDetails: Codable, Equatable, Sendable {
  /// This phone's own values: shown while it shares no log, untouched and never sent while it does.
  var own = BirthDetails()
  private(set) var shared: SharedBirthDetails?
  /// Versions before encrypted logs drop it when they save.
  var mark: Int?

  func shown(in enrollment: BirthDetailsEnrollment?) -> BirthDetails {
    guard let enrollment else { return own }
    return shared(in: enrollment)?.details ?? BirthDetails()
  }

  func waiting(in enrollment: BirthDetailsEnrollment) -> WaitingBirthDetails? {
    shared(in: enrollment).flatMap { $0.waiting.isEmpty ? nil : $0.waiting }
  }

  mutating func change(
    _ change: BirthDetailChange, in enrollment: BirthDetailsEnrollment?, now: Date
  ) {
    guard let enrollment else { return own.apply(change, now: now) }
    var details = shared(in: enrollment) ?? SharedBirthDetails(enrollment: enrollment)
    details.change(change, now: now)
    shared = details
  }

  /// A line the log holds, see `SharedBirthDetails.apply`.
  mutating func apply(
    _ line: BirthDetailsLine, uploadedAt: Date, in enrollment: BirthDetailsEnrollment
  ) {
    var details = shared(in: enrollment) ?? SharedBirthDetails(enrollment: enrollment)
    details.apply(line, uploadedAt: uploadedAt)
    shared = details
  }

  /// This phone has read all of the log.
  mutating func reachEnd(in enrollment: BirthDetailsEnrollment) {
    guard var details = shared(in: enrollment) else { return }
    details.reachEnd()
    shared = details
  }

  /// This phone couldn't read all of the log.
  mutating func dropAnswer(in enrollment: BirthDetailsEnrollment) {
    guard var details = shared(in: enrollment) else { return }
    details.dropAnswer()
    shared = details
  }

  // MARK: Joining and leaving

  /// Keeps a yes. It waits like any change, and nothing leaves before joining has finished.
  /// - Returns: False if the yes wasn't about these values, or the log has some already.
  mutating func include(
    _ values: BirthDetailValues, seeing row: BirthDetailsRow, in enrollment: BirthDetailsEnrollment,
    now: Date
  ) -> Bool {
    guard own.values == values, !values.isEmpty, row.details.values.isEmpty else { return false }
    var details = (shared(in: enrollment) ?? SharedBirthDetails(enrollment: enrollment))
      .asked(seeing: row)
    if let date = values.birthDate {
      details.change(.birthDate(date), agreedRevision: row.revision, now: now)
    }
    if let sex = values.sex { details.change(.sex(sex), agreedRevision: row.revision, now: now) }
    shared = details
    return true
  }

  /// Before joining has finished: no yes, or one about the values saved here now and the log's row as
  /// it is now.
  func answerHolds(in enrollment: BirthDetailsEnrollment) -> Bool {
    guard let shared = shared(in: enrollment), !shared.waiting.isEmpty else { return true }
    return shared.details.values == own.values && shared.answerHolds
  }

  /// What the log's uploads come to, also while joining hasn't finished. Shown nowhere then.
  func row(in enrollment: BirthDetailsEnrollment) -> BirthDetailsRow {
    shared(in: enrollment)?.row ?? BirthDetailsRow()
  }

  /// The log is read from its start again.
  mutating func forgetLog(_ enrollment: BirthDetailsEnrollment, keepingOwn: Bool) {
    guard let details = shared(in: enrollment)?.details else { return }
    if !keepingOwn, !details.isUntouched { own = details }
    shared = nil
  }

  /// Before joining has finished: no yes, or not any more.
  mutating func skip(in enrollment: BirthDetailsEnrollment) {
    guard let details = shared(in: enrollment) else { return }
    shared = details.decided == nil ? nil : details.asked(seeing: details.row)
  }

  /// The shared details stay like the entries and replace this phone's own as a set. A log that
  /// never had any leaves them alone.
  mutating func stop(_ enrollment: BirthDetailsEnrollment, joined: Bool) {
    guard let details = shared(in: enrollment)?.details else { return }
    if joined, !details.isUntouched { own = details }
    shared = nil
  }

  private func shared(in enrollment: BirthDetailsEnrollment) -> SharedBirthDetails? {
    shared.flatMap { $0.enrollment == enrollment ? $0 : nil }
  }
}
