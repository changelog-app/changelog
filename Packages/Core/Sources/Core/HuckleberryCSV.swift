import Foundation

public enum HuckleberryError: Error, Equatable {
  case tooLarge, unknownHeader
  case malformed(line: Int)
}

public enum HuckleberryCSV {
  public static let maxBytes = 5 * 1024 * 1024
  private static let maxRows = 100_000
  private static let header = [
    "Type", "Start", "End", "Duration", "Start Condition", "Start Location", "End Condition",
    "Notes", "Logged By",
  ]

  public static func parse(_ data: Data, timeZone: TimeZone) throws -> HuckleberryFile {
    guard data.count <= maxBytes else { throw HuckleberryError.tooLarge }
    var reader = CSVReader(data)
    guard try reader.nextRow() == header else { throw HuckleberryError.unknownHeader }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    var result = HuckleberryRows()
    var seen = Set<UUID>()
    var rowCount = 0
    while !reader.atEnd {
      guard rowCount < maxRows else { throw HuckleberryError.tooLarge }
      let line = reader.line
      let fields = try reader.nextRow()
      guard fields.count == header.count else { throw HuckleberryError.malformed(line: line) }
      rowCount += 1
      let id = HuckleberryID.make(fields: fields, role: "event")
      guard seen.insert(id).inserted else {
        result.duplicateRows += 1
        continue
      }
      try result.add(fields, id: id, line: line, calendar: calendar)
    }
    return result.file
  }
}

private struct CSVReader {
  private let bytes: [UInt8]
  private var cursor: Int
  private(set) var line = 1
  var atEnd: Bool { cursor == bytes.count }

  init(_ data: Data) {
    bytes = Array(data)
    cursor = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
  }

  mutating func nextRow() throws -> [String] {
    var fields: [String] = []
    let startLine = line
    while true {
      guard fields.count < 9 else {
        if startLine == 1 { throw HuckleberryError.unknownHeader }
        throw HuckleberryError.malformed(line: startLine)
      }
      fields.append(try field(startLine: startLine))
      if atEnd { return fields }
      switch bytes[cursor] {
      case 44: cursor += 1
      case 10, 13:
        consumeNewline()
        return fields
      default: throw HuckleberryError.malformed(line: startLine)
      }
    }
  }

  private mutating func field(startLine: Int) throws -> String {
    let quoted = !atEnd && bytes[cursor] == 34
    if quoted { cursor += 1 }
    var start = cursor
    var unescaped: [UInt8] = []
    while !atEnd {
      let byte = bytes[cursor]
      if byte == 34 {
        guard quoted else { throw HuckleberryError.malformed(line: startLine) }
        unescaped.append(contentsOf: bytes[start..<cursor])
        cursor += 1
        if atEnd || bytes[cursor] != 34 {
          guard let text = String(bytes: unescaped, encoding: .utf8) else {
            throw HuckleberryError.malformed(line: startLine)
          }
          return text
        }
        unescaped.append(34)
        cursor += 1
        start = cursor
      } else if byte == 10 || byte == 13 {
        if !quoted { break }
        consumeNewline()
      } else if !quoted && byte == 44 {
        break
      } else {
        cursor += 1
      }
    }
    guard !quoted, let text = String(bytes: bytes[start..<cursor], encoding: .utf8) else {
      throw HuckleberryError.malformed(line: startLine)
    }
    return text
  }

  private mutating func consumeNewline() {
    let carriageReturn = bytes[cursor] == 13
    cursor += 1
    if carriageReturn && !atEnd && bytes[cursor] == 10 { cursor += 1 }
    line += 1
  }
}
