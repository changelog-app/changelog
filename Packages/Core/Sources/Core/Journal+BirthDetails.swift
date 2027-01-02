import Foundation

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
    try Report.timed(.readDetails) {
      let enrollment = try activeEnrollment()
      return (try storedBirthDetails().shown(in: enrollment), enrollment != nil)
    }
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

  /// Decides what this phone's own details do in a log it joins, and replaces what an earlier try
  /// decided. Call once the log is merged and before the receipt says completed: nothing can upload
  /// until then.
  func joinBirthDetails(sendsOwn: Bool, joinID: UUID, scope: SyncScope) throws {
    let now = now()
    try update { $0.join(.init(scope, joinID), sendsOwn: sendsOwn, now: now) }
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
    if !arrived.isWhole { dropFromJoining(in: enrollment) }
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
