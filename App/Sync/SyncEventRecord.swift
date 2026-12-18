import Core
import Foundation

struct SyncEventRecord: Decodable {
  let id: UUID
  let logID: UUID
  let line: String
  let createdAt: String

  enum CodingKeys: String, CodingKey {
    case id, line
    case logID = "log_id"
    case createdAt = "created_at"
  }

  static func lineID(_ line: String) throws -> UUID {
    struct Header: Decodable { let id: UUID }
    return try JSONDecoder().decode(Header.self, from: Data(line.utf8)).id
  }

  func row(in scope: SyncScope) throws -> SyncRow {
    guard logID == scope.logID, try Self.lineID(line) == id,
      let date = try? Date.ISO8601FormatStyle().parse(createdAt)
    else { throw SyncFailure.invalidResponse }
    return SyncRow(cursor: SyncCursor(createdAt: date, id: id), line: line)
  }

  // Postgres timestamps have microsecond precision. Millisecond rounding can skip or replay rows.
  static func timestamp(_ date: Date) -> String {
    let micros = Int64((date.timeIntervalSinceReferenceDate * 1_000_000).rounded())
    let seconds = Int64(floor(Double(micros) / 1_000_000))
    let fraction = micros - seconds * 1_000_000
    let whole = Date(timeIntervalSinceReferenceDate: Double(seconds)).ISO8601Format()
    return whole.dropLast() + String(format: ".%06lldZ", fraction)
  }
}
