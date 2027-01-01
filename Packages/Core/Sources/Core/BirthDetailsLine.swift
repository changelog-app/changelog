import Foundation

/// Birth date, sex or both as one line of an encrypted log's upload (ADR 0028). Not an entry.
public struct BirthDetailsLine: Equatable, Sendable {
  public enum Field<Value: Codable & Equatable & Sendable>: Equatable, Sendable {
    /// A value or a removal.
    case change(WaitingDetail<Value>)
    /// The change with this ID holds a value there can't be. Never the same as a removal.
    /// `seen`: what its phone had replaced with it, so that phone stops sending those too.
    case unusable(UUID, seen: [UUID])

    var id: UUID {
      switch self {
      case .change(let waiting): waiting.change.id
      case .unusable(let id, _): id
      }
    }
  }

  public let birthDate: Field<BirthDate>?
  public let sex: Field<BabySex>?

  var ids: [UUID] { [birthDate?.id, sex?.id].compactMap(\.self) }

  /// Nil for anything else than birth details, also if `ArrivingLine` refuses it.
  public init?(_ text: String) {
    guard ArrivingLine(checking: text) == .birthDetails,
      let format = try? JSONDecoder().decode(BirthDetailsFormat.self, from: Data(text.utf8))
    else { return nil }
    birthDate = format.changes.birthDate.map { Self.field($0, BirthDate.init(text:)) }
    sex = format.changes.sex.map { Self.field($0, BabySex.init(rawValue:)) }
  }

  /// The same changes always give the same text, so the same upload. Check it like any line: too
  /// many changes made offline don't fit.
  public static func text(for waiting: WaitingBirthDetails) throws -> String {
    let format = BirthDetailsFormat(
      changes: BirthDetailsChanges(
        birthDate: waiting.birthDate.map { .init($0, value: $0.change.value?.text) },
        sex: waiting.sex.map { .init($0, value: $0.change.value?.rawValue) }))
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let text = String(bytes: try encoder.encode(format), encoding: .utf8) else {
      throw CocoaError(.coderInvalidValue)
    }
    return text
  }

  private static func field<Value>(
    _ field: BirthDetailsFormat.Field, _ read: (String) -> Value?
  ) -> Field<Value> {
    let value = field.value.flatMap(read)
    guard field.value == nil || value != nil else { return .unusable(field.id, seen: field.seen) }
    let stamp = CareEvent.HLC(wall: field.wall, counter: field.counter)
    return .change(
      WaitingDetail(
        change: BirthDetail(id: field.id, value: value, stamp: stamp), seen: field.seen,
        agreedRevision: field.agreed))
  }
}

extension BirthDetailsServer {
  /// - Parameter uploadedAt: The server's time of the upload, the same for every phone.
  mutating func put(_ line: BirthDetailsLine, uploadedAt: Date) {
    var waiting = WaitingBirthDetails()
    // Somewhere on earth it's already the next day.
    let latest = BirthDate(uploadedAt + 86_400, calendar: Self.utc)
    switch line.birthDate {
    case .change(let change) where change.change.value.map({ $0 <= latest }) ?? true:
      waiting.birthDate = change
    case .change(let change): ignore(change.change.id, seen: change.seen)
    case .unusable(let id, let seen): ignore(id, seen: seen)
    case nil: break
    }
    switch line.sex {
    case .change(let change): waiting.sex = change
    case .unusable(let id, let seen): ignore(id, seen: seen)
    case nil: break
    }
    _ = put(waiting, now: uploadedAt)
  }

  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()
}

struct BirthDetailsFormat: Codable {
  struct Field: Codable {
    let id: UUID
    /// Nil: removed.
    let value: String?
    let wall: Int64
    let counter: Int64
    let seen: [UUID]
    let agreed: Int64?

    init<Value>(_ waiting: WaitingDetail<Value>, value: String?) {
      (id, self.value) = (waiting.change.id, value)
      (wall, counter) = (waiting.change.stamp.wall, waiting.change.stamp.counter)
      (seen, agreed) = (waiting.seen, waiting.agreedRevision)
    }
  }

  var version = 2
  var type = "birthDetails"
  let changes: BirthDetailsChanges

  enum CodingKeys: String, CodingKey {
    case version = "v"
    case type, changes
  }
}

struct BirthDetailsChanges: Codable {
  let birthDate: BirthDetailsFormat.Field?
  let sex: BirthDetailsFormat.Field?

  enum CodingKeys: String, CodingKey {
    case birthDate = "birth_date"
    case sex
  }
}
