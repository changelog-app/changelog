import Core
import Foundation
import Supabase

/// One box, ready to be sent. The same entries give the same ID, so it's stored once.
struct SealedUpload: Equatable, Sendable {
  let logID: UUID
  let id: UUID
  let box: Data
  /// What is in it.
  let entries: [[String]]
}

/// Entries as boxes for the server.
struct PackedUploads: Equatable, Sendable {
  enum Reason: Equatable, Sendable {
    /// Every other phone would refuse one of its lines.
    case refusedLine
    /// Doesn't fit the largest box.
    case tooLarge
    /// This phone can't open what the log has for it, in none of four attempts.
    case gaveUp
  }

  struct HandedBack: Equatable, Sendable {
    let entry: [String]
    let reason: Reason
  }

  private static let lineLimit = 100
  private static let byteLimit =
    (LogBox.Purpose.upload(id: UUID()).sizes.last ?? 0) - LogBox.lengthBytes
  private static let attempts: ClosedRange<UInt8> = 0...3

  private(set) var uploads: [SealedUpload] = []
  /// Stays on this phone, unsent.
  private(set) var handedBack: [HandedBack] = []

  /// - Parameters:
  ///   - entries: Each with all lines that belong together. They're never split up.
  ///   - unopened: Uploads this phone has seen in the log and couldn't open.
  init(_ entries: [[String]], with key: CheckedLogKey, unopened: Set<UUID> = []) throws {
    var pack: [[String]] = []
    var (lines, bytes) = (0, 0)
    for entry in entries where !entry.isEmpty {
      // With the line break after each. The last one has none.
      let size = entry.reduce(0) { $0 + $1.utf8.count + 1 }
      guard entry.allSatisfy({ ArrivingLine(checking: $0) != .refused }) else {
        handedBack.append(HandedBack(entry: entry, reason: .refusedLine))
        continue
      }
      guard size - 1 <= Self.byteLimit else {
        handedBack.append(HandedBack(entry: entry, reason: .tooLarge))
        continue
      }
      let fits = lines + entry.count <= Self.lineLimit && bytes + size - 1 <= Self.byteLimit
      if !pack.isEmpty, !fits {
        try seal(pack, with: key, unopened)
        (pack, lines, bytes) = ([], 0, 0)
      }
      pack.append(entry)
      lines += entry.count
      bytes += size
    }
    if !pack.isEmpty { try seal(pack, with: key, unopened) }
  }

  private mutating func seal(
    _ pack: [[String]], with key: CheckedLogKey, _ unopened: Set<UUID>
  ) throws {
    let content = LogBox.content(of: pack.flatMap(\.self))
    let ids = Self.attempts.lazy.map { key.key.uploadID(of: content, attempt: $0) }
    guard let id = ids.first(where: { !unopened.contains($0) }) else {
      handedBack += pack.map { HandedBack(entry: $0, reason: .gaveUp) }
      return
    }
    let box = try LogBox.seal(content, as: .upload(id: id), with: key.key)
    uploads.append(SealedUpload(logID: key.logID, id: id, box: box, entries: pack))
  }
}

/// One row of the log, as this phone could read it.
struct LogUpload: Equatable, Sendable {
  enum Content: Equatable, Sendable {
    /// - Parameter refused: How many more lines there were that didn't pass the check.
    case lines([String], refused: Int)
    case unreadable
  }

  let position: SyncCursor
  let content: Content
}

struct LogReading: Equatable, Sendable {
  /// Everything new, oldest first.
  var uploads: [LogUpload] = []
  /// The next row comes from a newer version of the app. What follows wasn't read.
  var needsUpdate = false
}

extension EncryptedLogRequests {
  private static let pageSize = 50

  /// All rows after a position, up to the newest one now, or an error.
  func uploads(after start: SyncCursor?, with key: CheckedLogKey) async throws -> LogReading {
    let newest: [UploadRow] = try await send {
      $0.from("uploads").select("log_id,id,created_at").eq("log_id", value: key.logID)
        .order("created_at", ascending: false).limit(1)
    }
    guard let end = try newest.first?.position(in: key.logID) else {
      // Rows never go away, only the whole log or this membership does.
      guard start == nil else { throw LogRequestFailure.notInLog }
      return LogReading()
    }
    guard newest.count == 1, start.map({ $0 == end || $0.createdAt < end.createdAt }) ?? true
    else { throw LogRequestFailure.invalidAnswer }

    var reading = LogReading()
    var last = start
    var ids = Set([start?.id].compactMap(\.self))
    while last != end {
      let page = try await page(after: last?.createdAt, through: end.createdAt, in: key.logID)
      guard !page.isEmpty, page.count <= Self.pageSize else {
        throw LogRequestFailure.invalidAnswer
      }
      for row in page {
        let position = try row.position(in: key.logID)
        guard last.map({ $0.createdAt < position.createdAt }) ?? true,
          position == end || position.createdAt < end.createdAt, ids.insert(position.id).inserted
        else { throw LogRequestFailure.invalidAnswer }
        guard let content = try row.content(with: key) else {
          reading.needsUpdate = true
          return reading
        }
        reading.uploads.append(LogUpload(position: position, content: content))
        last = position
      }
    }
    return reading
  }

  private func page(after: Date?, through end: Date, in logID: UUID) async throws -> [UploadRow] {
    try await send {
      var query = $0.from("uploads").select("log_id,id,box,created_at").eq("log_id", value: logID)
        .lte("created_at", value: SyncEventRecord.timestamp(end))
      if let after { query = query.gt("created_at", value: SyncEventRecord.timestamp(after)) }
      return query.order("created_at").limit(Self.pageSize)
    }
  }
}

private struct UploadRow: Decodable {
  let logID: UUID
  let id: UUID
  let box: LogBytes?
  let createdAt: String

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case createdAt = "created_at"
    case id, box
  }

  func position(in asked: UUID) throws -> SyncCursor {
    guard logID == asked else { throw LogRequestFailure.otherLog }
    guard let date = try? Date.ISO8601FormatStyle().parse(createdAt) else {
      throw LogRequestFailure.invalidAnswer
    }
    return SyncCursor(createdAt: date, id: id)
  }

  /// Nil: sealed by a newer version.
  func content(with key: CheckedLogKey) throws -> LogUpload.Content? {
    guard let box else { throw LogRequestFailure.invalidAnswer }
    let bytes: Data
    do {
      bytes = try LogBox.open(box.data, as: .upload(id: id), with: key.key)
    } catch .unknownVersion {
      return nil
    } catch {
      return .unreadable
    }
    let pieces = bytes.split(separator: 0x0A, omittingEmptySubsequences: false)
    let lines = pieces.compactMap { String(bytes: $0, encoding: .utf8) }
      .filter { ArrivingLine(checking: $0) != .refused }
    return .lines(lines, refused: pieces.count - lines.count)
  }
}
