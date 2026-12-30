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
}

/// One phone's stretch in one log. Nothing else may read or send its details.
struct BirthDetailsEnrollment: Codable, Equatable, Sendable {
  let accountID: UUID
  let logID: UUID
  let id: UUID
}

struct SharedBirthDetails: Codable, Equatable, Sendable {
  let enrollment: BirthDetailsEnrollment
  /// The log's last answer. Only a newer answer replaces it.
  var row = BirthDetailsRow()
  /// Only a newer change here, or the log's decision about this very change, ends the wait.
  var waiting = WaitingBirthDetails()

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

  /// - Parameter sent: The changes this answers. A change made meanwhile keeps waiting.
  mutating func receive(_ answer: BirthDetailsRow, to sent: WaitingBirthDetails?) {
    if answer.revision >= row.revision { row = answer }
    // A yes covers one row. With another one the log has these values by now, or keeps its own.
    if waiting.birthDate?.holds(for: row) == false { waiting.birthDate = nil }
    if waiting.sex?.holds(for: row) == false { waiting.sex = nil }
    guard let sent else { return }
    if waiting.birthDate?.change.id == sent.birthDate?.change.id { waiting.birthDate = nil }
    if waiting.sex?.change.id == sent.sex?.change.id { waiting.sex = nil }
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

  mutating func receive(
    _ answer: BirthDetailsRow, to sent: WaitingBirthDetails?, in enrollment: BirthDetailsEnrollment
  ) {
    var details = shared(in: enrollment) ?? SharedBirthDetails(enrollment: enrollment)
    details.receive(answer, to: sent)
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
    var details = SharedBirthDetails(enrollment: enrollment, row: row)
    if let date = values.birthDate {
      details.change(.birthDate(date), agreedRevision: row.revision, now: now)
    }
    if let sex = values.sex { details.change(.sex(sex), agreedRevision: row.revision, now: now) }
    shared = details
    return true
  }

  /// Before joining has finished: no yes, or one about the values saved here now and, if given, the
  /// log's row as it is now.
  func answerHolds(
    in enrollment: BirthDetailsEnrollment, seeing row: BirthDetailsRow? = nil
  ) -> Bool {
    guard let shared = shared(in: enrollment), !shared.waiting.isEmpty else { return true }
    return shared.details.values == own.values && row.map { $0 == shared.row } != false
  }

  /// Before joining has finished: no yes, or not any more.
  mutating func skip(in enrollment: BirthDetailsEnrollment) {
    if shared(in: enrollment) != nil { shared = nil }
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
