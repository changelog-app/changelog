import Foundation

extension Journal {
  func pendingHistory(scoped: Bool) throws -> Replay {
    let history = try Self.replay(scoped ? verifiedJournalBytes() : Data(contentsOf: url))
    // An update may have made a previously unsupported v1 kind readable since opt-in.
    guard history.lines.contains(where: \.legacy) else { return history }
    try upgradeToV2()
    return try Self.replay(verifiedJournalBytes())
  }

  /// Never re-encode uploaded records: an opaque v2 event must round-trip byte for byte.
  static func pendingLines(
    in history: Replay, excluding: Set<UUID>, only eligible: Set<UUID>?, author: UUID? = nil
  ) throws -> [PendingLine] {
    struct Authorship: Decodable { let by: UUID? }  // swiftlint:disable:this identifier_name
    var skip = excluding
    return try history.lines.compactMap { record in
      guard let line = String(data: record.bytes, encoding: .utf8), let id = Self.remoteID(line)
      else {
        if record.events == nil { return nil }
        throw JournalError.corrupted
      }
      guard eligible?.contains(id) != false, skip.insert(id).inserted else { return nil }
      if let author, (try? JSONDecoder().decode(Authorship.self, from: record.bytes).by) != author {
        return nil
      }
      return (id, line)
    }
  }
}
