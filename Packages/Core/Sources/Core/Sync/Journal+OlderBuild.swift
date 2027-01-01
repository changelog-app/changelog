import Foundation

/// An older version of the app can run in between, also with this phone still in an encrypted log.
/// It sees no shared log, so what it saves was never meant for one.
extension Journal {
  /// Call right before a stretch starts: from then on a missing mark means an older version ran.
  func markStretch() throws {
    try markSyncState()
    try markBirthDetails()
  }

  private func markSyncState() throws {
    var state = try readState()
    guard state.mark == nil else { return }
    state.mark = 1
    try save(state)
  }

  /// Ends the stretch if an older version ran in it. The log is then read from its start, and the
  /// person is asked about what it lacks.
  /// - Returns: False if nothing points to an older version.
  @discardableResult
  public func stopAfterOlderBuild() throws -> Bool {
    try requireSharing()
    guard let receipt = try joinReceipts().map(\.receipt).first(where: \.completed) else {
      return false
    }
    let marks = try (entries: readState().mark != nil, details: hasBirthDetailsMark())
    guard try !marks.entries || !marks.details || hasUnsignedEntry(receipt) else { return false }
    try forgetSharedBirthDetails(receipt, keepingOwn: !marks.details)
    if let account = receipt.accountID {
      try clearCheckpoint(SyncScope(accountID: account, logID: receipt.logID))
    }
    try stopSharing(askAboutAll: true) {
      $0.accountID == receipt.accountID && $0.logID == receipt.logID
    }
    return true
  }

  /// This version signs every entry it saves while sharing. Covers a mark that couldn't be written.
  private func hasUnsignedEntry(_ receipt: JoinReceipt) throws -> Bool {
    guard let start = receipt.startedAt.flatMap(CareEvent.milliseconds),
      let account = receipt.accountID
    else { return false }
    let state = try scopedState(SyncScope(accountID: account, logID: receipt.logID))
    return try Self.replay(verifiedJournalBytes()).events.contains { event in
      event.by == nil && event.hlc.wall > start && !HuckleberryID.isImport(event.id)
        && !state.confirmed.contains(event.id) && !state.conflicts.contains(event.id)
    }
  }

  /// Leaves the readable logs of older versions. Entries and archives stay, and so do birth date and
  /// sex from there. Can run again at any point.
  public func leaveReadableLogs() throws {
    try requireSharing()
    guard try existingSharingDirectory() else { return }
    let directory = url.deletingLastPathComponent()
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    for name in names where name.hasPrefix("join-") && name.hasSuffix(".json") {
      let file = directory.appendingPathComponent(name)
      let receipt = try verifiedSidecar(file).flatMap {
        try? JSONDecoder().decode(JoinReceipt.self, from: $0)
      }
      if let receipt { try keepSharedBirthDetails(receipt) }
      try FileManager.default.removeItem(at: file)
    }
    for name in names where name.hasPrefix("live-real-") && name.hasSuffix(".json") {
      try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
  }
}
