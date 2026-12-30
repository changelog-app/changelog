import Foundation

/// One file beside the journal, not a journal entry: older versions would count that as unreadable
/// and refuse their backups.
private struct StoredBirthDetails: Codable {
  var own = BirthDetails()
  var shared: Shared?

  /// Belongs to one account, log and enrollment. Nothing else may read or send it.
  struct Shared: Codable {
    let accountID: UUID
    let logID: UUID
    let enrollmentID: UUID
    /// What the server answered last.
    var row = BirthDetailsRow()
    /// Changes the server hasn't confirmed.
    var waiting = BirthDetails()
    /// Set after "include": the server takes the changes only if its row is still this one.
    var agreedRevision: Int64?
    /// Removals this phone had seen before its waiting changes, unsent ones of its own included.
    var seenRemovals: Set<UUID> = []

    var details: BirthDetails { row.details.overlaid(with: waiting) }

    func belongs(to receipt: JoinReceipt) -> Bool {
      accountID == receipt.accountID && logID == receipt.logID
        && enrollmentID == receipt.enrollmentID
    }

    mutating func change(_ change: BirthDetailChange, now: Date) {
      var details = details
      switch change {
      case .birthDate:
        remember(details.birthDate, row.details.birthDate)
        details.apply(change, now: now)
        waiting.birthDate = details.birthDate
      case .sex:
        remember(details.sex, row.details.sex)
        details.apply(change, now: now)
        waiting.sex = details.sex
      }
    }

    private mutating func remember<Value>(
      _ shown: BirthDetail<Value>?, _ stored: BirthDetail<Value>?
    ) {
      if let removal = shown?.removal { seenRemovals.insert(removal) }
      // A value still shown hides the log's removal: nobody here has seen that one.
      if shown?.value == nil, let removal = stored?.removal { seenRemovals.insert(removal) }
    }

    /// The server compares a value with the one removal it holds, which may be older than the last
    /// one on this phone.
    var outgoing: BirthDetails {
      BirthDetails(
        birthDate: naming(row.details.birthDate, in: waiting.birthDate),
        sex: naming(row.details.sex, in: waiting.sex))
    }

    private func naming<Value>(
      _ stored: BirthDetail<Value>?, in change: BirthDetail<Value>?
    ) -> BirthDetail<Value>? {
      guard let change, let value = change.value, let stored, stored.value == nil,
        seenRemovals.contains(stored.id)
      else { return change }
      return BirthDetail(id: change.id, value: value, stamp: change.stamp, seen: stored.id)
    }
  }
}

/// What to send. Bound to its log by the caller's scope.
public struct WaitingBirthDetails: Equatable, Sendable {
  public let changes: BirthDetails
  /// Nil: no condition.
  public let agreedRevision: Int64?

  public init(changes: BirthDetails, agreedRevision: Int64? = nil) {
    self.changes = changes
    self.agreedRevision = agreedRevision
  }
}

/// A value differs from the ones the user agreed to send.
public struct BirthDetailsChanged: Error {}

extension Journal {
  private var birthDetailsURL: URL {
    url.deletingLastPathComponent().appendingPathComponent("birth-details.json")
  }

  private func storedBirthDetails() throws -> StoredBirthDetails {
    guard try existingSharingDirectory(), let bytes = try verifiedSidecar(birthDetailsURL) else {
      return StoredBirthDetails()
    }
    return try JSONDecoder().decode(StoredBirthDetails.self, from: bytes)
  }

  private func store(_ details: StoredBirthDetails) throws {
    try prepareFile()
    let bytes = try JSONEncoder().encode(details)
    try staged.replace(birthDetailsURL, with: bytes)
    guard try verifiedSidecar(birthDetailsURL) == bytes else {
      throw JournalError.verificationFailed
    }
  }

  private func activeReceipt() throws -> JoinReceipt? {
    guard !isolatedPractice else { return nil }
    return try joinReceipts().map(\.receipt).first { $0.completed && $0.accountID != nil }
  }

  /// The shared log's details while this phone shares one, otherwise its own.
  public func birthDetails() throws -> (details: BirthDetails, shared: Bool) {
    let stored = try storedBirthDetails()
    guard let receipt = try activeReceipt() else { return (stored.own, false) }
    guard let shared = stored.shared, shared.belongs(to: receipt) else {
      return (BirthDetails(), true)
    }
    return (shared.details, true)
  }

  /// This phone's own details, whatever log it shares.
  public func ownBirthDetails() throws -> BirthDetails { try storedBirthDetails().own }

  public func changeBirthDetails(_ change: BirthDetailChange) throws {
    var stored = try storedBirthDetails()
    guard let receipt = try activeReceipt(), let account = receipt.accountID,
      let enrollment = receipt.enrollmentID
    else {
      stored.own.apply(change, now: now())
      return try store(stored)
    }
    var shared =
      stored.shared.flatMap { $0.belongs(to: receipt) ? $0 : nil }
      ?? .init(accountID: account, logID: receipt.logID, enrollmentID: enrollment)
    shared.change(change, now: now())
    stored.shared = shared
    try store(stored)
  }

  /// A backup's details come back as a set, and only to a phone that never had any.
  /// - Returns: False if this phone keeps its own values and removals.
  @discardableResult
  public func restoreBirthDetails(_ details: BirthDetails) throws -> Bool {
    var stored = try storedBirthDetails()
    guard try activeReceipt() == nil, stored.own.isUntouched, !details.isUntouched else {
      return false
    }
    stored.own = details
    try store(stored)
    return true
  }

  // MARK: Sharing

  /// Keeps the answer before joining finishes. Nothing leaves until `finishJoin` completed.
  /// - Parameters:
  ///   - values: The saved values the question showed.
  ///   - row: The log's details at that time. Nil or changed values: nothing will be sent.
  public func includeBirthDetails(
    _ values: BirthDetailValues, seeing row: BirthDetailsRow, joinID: UUID, scope: SyncScope
  ) throws -> Bool {
    try requireScope(scope)
    // An earlier shared log's details become this phone's own first.
    try stopSharing { $0.enrollmentID != joinID }
    var stored = try storedBirthDetails()
    guard !scope.practice, stored.own.values == values, !values.isEmpty,
      row.details.values.isEmpty
    else { return false }
    var details = row.details
    if let date = values.birthDate { details.apply(.birthDate(date), now: now()) }
    if let sex = values.sex { details.apply(.sex(sex), now: now()) }
    let waiting = BirthDetails(
      birthDate: values.birthDate == nil ? nil : details.birthDate,
      sex: values.sex == nil ? nil : details.sex)
    stored.shared = .init(
      accountID: scope.accountID, logID: scope.logID, enrollmentID: joinID, row: row,
      waiting: waiting, agreedRevision: row.revision)
    try store(stored)
    return true
  }

  /// Drops an answer before joining finished. This phone's own details stay.
  public func skipBirthDetails(joinID: UUID, scope: SyncScope) throws {
    try requireScope(scope)
    var stored = try storedBirthDetails()
    guard stored.shared != nil,
      try joinReceipt(logID: scope.logID, joinID: joinID, scope: scope)?.completed != true
    else { return }
    stored.shared = nil
    try store(stored)
  }

  /// False if this phone's own details changed after "include" and joining hasn't finished.
  public func birthDetailsAnswerHolds(joinID: UUID, scope: SyncScope) throws -> Bool {
    try requireScope(scope)
    let stored = try storedBirthDetails()
    guard let shared = stored.shared, shared.agreedRevision != nil,
      shared.accountID == scope.accountID, shared.logID == scope.logID,
      shared.enrollmentID == joinID,
      try joinReceipt(logID: scope.logID, joinID: joinID, scope: scope)?.completed != true
    else { return true }
    return shared.waiting.values == stored.own.values
  }

  /// Drops the answer and any unfinished Add it belongs to, so that both are asked again.
  public func dropBirthDetailsAnswer(joinID: UUID, scope: SyncScope) throws {
    try skipBirthDetails(joinID: joinID, scope: scope)
    for (file, receipt) in try joinReceipts()
    where receipt.enrollmentID == joinID && !receipt.completed {
      try FileManager.default.removeItem(at: file)
    }
  }

  /// Call only for a verified enrollment.
  func waitingBirthDetails(_ scope: SyncScope, author: UUID) throws -> WaitingBirthDetails? {
    guard let shared = try sharedBirthDetails(scope, author: author),
      !shared.waiting.isUntouched
    else { return nil }
    return WaitingBirthDetails(changes: shared.outgoing, agreedRevision: shared.agreedRevision)
  }

  /// The server's answer. It decided about everything in `sent`; a change made meanwhile waits.
  func receiveBirthDetails(
    _ row: BirthDetailsRow, sent: BirthDetails? = nil, scope: SyncScope, author: UUID
  ) throws {
    var stored = try storedBirthDetails()
    let before = try sharedBirthDetails(scope, author: author)
    var shared =
      before ?? .init(accountID: scope.accountID, logID: scope.logID, enrollmentID: author)
    guard row.revision >= shared.row.revision else { return }
    shared.row = row
    if let sent {
      if shared.waiting.birthDate?.id == sent.birthDate?.id { shared.waiting.birthDate = nil }
      if shared.waiting.sex?.id == sent.sex?.id { shared.waiting.sex = nil }
      shared.agreedRevision = nil
      if shared.waiting.isUntouched { shared.seenRemovals = [] }
    }
    guard
      before?.row != shared.row || before?.waiting != shared.waiting
        || before?.agreedRevision != shared.agreedRevision
    else { return }
    stored.shared = shared
    try store(stored)
  }

  private func sharedBirthDetails(
    _ scope: SyncScope, author: UUID
  ) throws -> StoredBirthDetails.Shared? {
    try storedBirthDetails().shared.flatMap {
      $0.accountID == scope.accountID && $0.logID == scope.logID && $0.enrollmentID == author
        ? $0 : nil
    }
  }

  /// Call before the receipt goes. The shared details stay like the entries and replace this
  /// phone's own as a set. A log that never had any leaves them alone.
  func keepSharedBirthDetails(_ receipt: JoinReceipt) throws {
    var stored = try storedBirthDetails()
    guard let shared = stored.shared, shared.belongs(to: receipt) else { return }
    if receipt.completed, !shared.details.isUntouched { stored.own = shared.details }
    stored.shared = nil
    try store(stored)
  }
}
