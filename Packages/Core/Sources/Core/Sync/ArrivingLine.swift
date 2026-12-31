import Foundation

/// The one check for a line from outside: catch-up, joining and return.
public enum ArrivingLine: Equatable, Sendable {
  /// What `Journal.merge` keeps, also of a kind this version doesn't know.
  case entry
  /// A change of birth date, sex or both. An impossible date or an unknown sex passes: every phone
  /// ignores it when it decides about the change.
  case birthDetails
  case refused

  static let maximumBirthDetailsBytes = 32 * 1024

  public init(checking line: String) {
    let bytes = Data(line.utf8)
    guard bytes.count <= Self.maximumBirthDetailsBytes, !bytes.contains(0x0A),
      !bytes.contains(0x0D), let header = try? JSONDecoder().decode(Header.self, from: bytes)
    else {
      self = .refused
      return
    }
    if header.type == "birthDetails" {
      self = Self.isBirthDetails(bytes) ? .birthDetails : .refused
    } else {
      self = Journal.remoteID(line) != nil && header.isSound ? .entry : .refused
    }
  }

  private static func isBirthDetails(_ bytes: Data) -> Bool {
    guard !Journal.hasTrailingComma(bytes),
      (try? JSONSerialization.jsonObject(with: bytes)) != nil,
      let line = try? JSONDecoder().decode(BirthDetailsLine.self, from: bytes)
    else { return false }
    let fields = [line.changes.birthDate, line.changes.sex].compactMap(\.self)
    return line.version == 2 && !fields.isEmpty
      && fields.allSatisfy { $0.wall >= 0 && (0...HybridClock.maxCounter).contains($0.counter) }
  }
}

private struct Header: Decodable {
  /// Lines of later versions can list anything here.
  struct Listed: Decodable {
    let id: UUID?

    init(from decoder: Decoder) throws {
      id = try? decoder.singleValueContainer().decode(UUID.self)
    }
  }

  let type: String?
  let id: UUID?
  let clock: [Int64]
  let listed: [Listed]

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: EventKey.self)
    type = try? fields.decode(String.self, forKey: .type)
    id = try? fields.decode(UUID.self, forKey: .id)
    clock = (try? fields.decode([Int64].self, forKey: .hlc)) ?? []
    listed = (try? fields.decode([Listed].self, forKey: .observed)) ?? []
  }

  var isSound: Bool {
    guard let id, clock.count == 2, clock[1] <= HybridClock.maxCounter else { return false }
    return !listed.contains { $0.id == id }
  }
}

private struct BirthDetailsLine: Decodable {
  let version: Int
  let changes: BirthDetailsFields

  enum CodingKeys: String, CodingKey {
    case version = "v"
    case changes
  }
}

private struct BirthDetailsFields: Decodable {
  struct Field: Decodable {
    let id: UUID
    let value: String?
    let wall: Int64
    let counter: Int64
    let seen: [UUID]
    let agreed: Int64?
  }

  let birthDate: Field?
  let sex: Field?

  enum CodingKeys: String, CodingKey {
    case birthDate = "birth_date"
    case sex
  }
}
