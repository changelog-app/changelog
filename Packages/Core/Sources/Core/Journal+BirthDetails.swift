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
    try requireSharing()
    // An earlier shared log's details become this phone's own first.
    try stopSharing { !$0.isAnswer(for: scope, as: joinID) }
    guard try !hasJoined(joinID, scope) else { return false }
    var stored = try storedBirthDetails()
    guard stored.include(values, seeing: row, in: .init(scope, joinID), now: now()) else {
      return false
    }
    try store(stored)
    return true
  }

  /// Drops an answer before joining finished. This phone's own details stay.
  public func skipBirthDetails(joinID: UUID, scope: SyncScope) throws {
    try requireSharing()
    guard try !hasJoined(joinID, scope) else { return }
    try update { $0.skip(in: .init(scope, joinID)) }
  }

  /// An "include" while joining hasn't finished.
  public func hasOpenBirthDetailsAnswer(joinID: UUID, scope: SyncScope) throws -> Bool {
    try requireSharing()
    return try !hasJoined(joinID, scope)
      && storedBirthDetails().waiting(in: .init(scope, joinID)) != nil
  }

  /// False if this phone's own details or the log's row changed after "include" and joining hasn't
  /// finished.
  public func birthDetailsAnswerHolds(
    joinID: UUID, scope: SyncScope
  ) throws -> Bool {
    try requireSharing()
    return try hasJoined(joinID, scope)
      || storedBirthDetails().answerHolds(in: .init(scope, joinID))
  }

  /// Reads the log's birth details before joining has finished, for the question about them. They
  /// belong to this enrollment and show nowhere until then.
  /// - Parameter arrived: Everything in the log.
  public func stageBirthDetails(
    _ arrived: ArrivedUploads, joinID: UUID, scope: SyncScope
  ) throws -> BirthDetailsRow {
    try requireSharing()
    try stopSharing { !$0.isAnswer(for: scope, as: joinID) }
    let enrollment = BirthDetailsEnrollment(scope, joinID)
    try update { $0.apply(arrived, in: enrollment) }
    return try storedBirthDetails().row(in: enrollment)
  }

  private func hasJoined(_ joinID: UUID, _ scope: SyncScope) throws -> Bool {
    try joinAnswer(joinID: joinID, scope: scope)?.completed == true
  }

  /// Drops the answer and any unfinished Add it belongs to, so that both are asked again.
  public func dropBirthDetailsAnswer(joinID: UUID, scope: SyncScope) throws {
    try skipBirthDetails(joinID: joinID, scope: scope)
    for (file, receipt) in try joinReceipts()
    where receipt.isAnswer(for: scope, as: joinID) && !receipt.completed {
      try FileManager.default.removeItem(at: file)
    }
  }

  /// Call only for a verified enrollment.
  func waitingBirthDetails(_ scope: SyncScope, author: UUID) throws -> WaitingBirthDetails? {
    try storedBirthDetails().waiting(in: .init(scope, author))
  }

  func receiveBirthDetails(_ arrived: ArrivedUploads, scope: SyncScope, author: UUID) throws {
    let enrollment = BirthDetailsEnrollment(scope, author)
    try update { stored in
      stored.apply(arrived, in: enrollment)
      if !arrived.needsUpdate { stored.reachEnd(in: enrollment) }
    }
  }

  func markBirthDetails() throws { try update { $0.mark = 1 } }

  func hasBirthDetailsMark() throws -> Bool { try storedBirthDetails().mark != nil }

  /// - Parameter keepingOwn: An older version changed this phone's own values. They're newer than
  ///   what the log had.
  func forgetSharedBirthDetails(_ receipt: JoinReceipt, keepingOwn: Bool) throws {
    guard let enrollment = BirthDetailsEnrollment(receipt) else { return }
    try update { $0.forgetLog(enrollment, keepingOwn: keepingOwn) }
  }

  /// An "include" ends with the stretch it was given for, also if joining never got to a receipt.
  func dropOpenBirthDetailsAnswer(where stops: (JoinReceipt) -> Bool) throws {
    guard let enrollment = try storedBirthDetails().shared?.enrollment,
      try !joinReceipts().contains(where: { BirthDetailsEnrollment($0.receipt) == enrollment }),
      stops(
        JoinReceipt(
          logID: enrollment.logID, choice: .add, summary: nil, completed: false,
          accountID: enrollment.accountID, enrollmentID: enrollment.id))
    else { return }
    try update { $0.stop(enrollment, joined: false) }
  }

  /// Call before the receipt goes.
  func keepSharedBirthDetails(_ receipt: JoinReceipt) throws {
    guard let enrollment = BirthDetailsEnrollment(receipt) else { return }
    try update { $0.stop(enrollment, joined: receipt.completed) }
  }
}

extension StoredBirthDetails {
  fileprivate mutating func apply(
    _ arrived: ArrivedUploads, in enrollment: BirthDetailsEnrollment
  ) {
    for upload in arrived.uploads {
      for line in upload.birthDetails {
        apply(line, uploadedAt: upload.position.createdAt, in: enrollment)
      }
    }
    if !arrived.isWhole { dropAnswer(in: enrollment) }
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
