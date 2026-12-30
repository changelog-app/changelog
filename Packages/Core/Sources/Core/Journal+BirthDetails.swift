import Foundation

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

  private func update(_ change: (inout StoredBirthDetails) -> Void) throws {
    let before = try storedBirthDetails()
    var stored = before
    change(&stored)
    if stored != before { try store(stored) }
  }

  /// The log this phone shares now.
  private func activeEnrollment() throws -> BirthDetailsEnrollment? {
    guard !isolatedPractice else { return nil }
    return try joinReceipts().lazy.map(\.receipt).filter(\.completed)
      .compactMap(BirthDetailsEnrollment.init).first
  }

  /// The shared log's details while this phone shares one, otherwise its own.
  public func birthDetails() throws -> (details: BirthDetails, shared: Bool) {
    let enrollment = try activeEnrollment()
    return (try storedBirthDetails().shown(in: enrollment), enrollment != nil)
  }

  /// This phone's own details, whatever log it shares.
  public func ownBirthDetails() throws -> BirthDetails { try storedBirthDetails().own }

  public func changeBirthDetails(_ change: BirthDetailChange) throws {
    var stored = try storedBirthDetails()
    stored.change(change, in: try activeEnrollment(), now: now())
    try store(stored)
  }

  /// A backup's details come back as a set, and only to a phone that never had any.
  /// - Returns: False if this phone keeps its own values and removals.
  @discardableResult
  public func restoreBirthDetails(_ details: BirthDetails) throws -> Bool {
    var stored = try storedBirthDetails()
    guard try activeEnrollment() == nil, stored.own.isUntouched, !details.isUntouched else {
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
    guard !scope.practice, try !hasJoined(joinID, scope) else { return false }
    var stored = try storedBirthDetails()
    guard stored.include(values, seeing: row, in: .init(scope, joinID), now: now()) else {
      return false
    }
    try store(stored)
    return true
  }

  /// Drops an answer before joining finished. This phone's own details stay.
  public func skipBirthDetails(joinID: UUID, scope: SyncScope) throws {
    try requireScope(scope)
    guard try !hasJoined(joinID, scope) else { return }
    try update { $0.skip(in: .init(scope, joinID)) }
  }

  /// An "include" while joining hasn't finished.
  public func hasOpenBirthDetailsAnswer(joinID: UUID, scope: SyncScope) throws -> Bool {
    try requireScope(scope)
    return try !hasJoined(joinID, scope)
      && storedBirthDetails().waiting(in: .init(scope, joinID)) != nil
  }

  /// False if this phone's own details or the log's row changed after "include" and joining hasn't
  /// finished.
  /// - Parameter row: The log's row as it is now. Nil: only this phone's details count.
  public func birthDetailsAnswerHolds(
    joinID: UUID, scope: SyncScope, seeing row: BirthDetailsRow? = nil
  ) throws -> Bool {
    try requireScope(scope)
    return try hasJoined(joinID, scope)
      || storedBirthDetails().answerHolds(in: .init(scope, joinID), seeing: row)
  }

  private func hasJoined(_ joinID: UUID, _ scope: SyncScope) throws -> Bool {
    try joinReceipt(logID: scope.logID, joinID: joinID, scope: scope)?.completed == true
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
    try storedBirthDetails().waiting(in: .init(scope, author))
  }

  /// - Parameter sent: What the server decided about, nil after a plain read.
  func receiveBirthDetails(
    _ row: BirthDetailsRow, sent: WaitingBirthDetails? = nil, scope: SyncScope, author: UUID
  ) throws {
    try update { $0.receive(row, to: sent, in: .init(scope, author)) }
  }

  /// An "include" ends with the stretch it was given for, also if joining never got to a receipt.
  func dropOpenBirthDetailsAnswer(where stops: (JoinReceipt) -> Bool) throws {
    guard let enrollment = try storedBirthDetails().shared?.enrollment,
      try !joinReceipts().contains(where: { $0.receipt.enrollmentID == enrollment.id }),
      stops(
        JoinReceipt(
          logID: enrollment.logID, choice: .add, summary: nil, completed: false,
          accountID: enrollment.accountID, enrollmentID: enrollment.id))
    else { return }
    try update { $0.skip(in: enrollment) }
  }

  /// Call before the receipt goes.
  func keepSharedBirthDetails(_ receipt: JoinReceipt) throws {
    guard let enrollment = BirthDetailsEnrollment(receipt) else { return }
    try update { $0.stop(enrollment, joined: receipt.completed) }
  }
}

extension BirthDetailsEnrollment {
  fileprivate init(_ scope: SyncScope, _ joinID: UUID) {
    self.init(accountID: scope.accountID, logID: scope.logID, id: joinID)
  }

  fileprivate init?(_ receipt: JoinReceipt) {
    guard let account = receipt.accountID, let id = receipt.enrollmentID else { return nil }
    self.init(accountID: account, logID: receipt.logID, id: id)
  }
}
