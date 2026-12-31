import Foundation
import Testing

@testable import Core

struct ArrivingLineTests {
  private static let id = "0a000000-0000-4000-8000-000000000001"
  private static let other = "0a000000-0000-4000-8000-000000000002"

  private func entry(
    version: String = "2", id: String = Self.id, clock: String = "[1797000000000,2]",
    rest: String = #""type":"diaper","diaper":"wet""#
  ) -> String {
    #"{"v":\#(version),"id":"\#(id)","at":1797000000000,"by":null,"hlc":\#(clock),\#(rest)}"#
  }

  private func correction(_ observed: String, type: String = "correction") -> String {
    entry(
      rest:
        #""type":"\#(type)","entry":"\#(Self.other)","replacement":null,"observed":\#(observed)"#)
  }

  private func field(
    id: String = Self.id, value: String = #""2026-08-06""#, wall: String = "1797000000000",
    counter: String = "0", seen: String = "[]", rest: String = ""
  ) -> String {
    #"{"id":"\#(id)","value":\#(value),"wall":\#(wall),"counter":\#(counter),"seen":\#(seen)\#(rest)}"#
  }

  private func details(_ changes: String, version: String = "2") -> String {
    #"{"v":\#(version),"type":"birthDetails","changes":{\#(changes)}}"#
  }

  @Test func entriesThatMergeKeepsPass() async throws {
    let largest = "[1797000000000,2147483647]"
    let lines = [
      entry(), entry(clock: largest), correction(#"["\#(Self.other)"]"#), correction("[]"),
      entry(rest: #""type":"bath","observed":"warm""#), correction("[1,{}]", type: "bath"),
    ]
    for line in lines { #expect(ArrivingLine(checking: line) == .entry, "\(line)") }
    let padded = entry() + String(repeating: " ", count: 4096 - entry().utf8.count)
    #expect(ArrivingLine(checking: padded) == .entry)
    #expect(ArrivingLine(checking: padded + " ") == .refused)
    try await withJournalFile { url in
      let merged = try await Journal(url: url).merge([entry(), padded + " "])
      #expect(merged == MergeResult(appended: 1, rejected: 1))
    }
  }

  @Test func refusedEntries() {
    let own = Self.id
    let lines = [
      "", "{", "[]", entry(version: "1"), entry(version: "3"), entry(id: own.uppercased()),
      entry() + "\n" + entry(), entry() + "\r", entry(rest: #""type":"diaper""#),
      entry(clock: "[1]"), entry(clock: "[-1,0]"), entry(clock: "[1,-1]"),
      entry(clock: "[1,2147483648]"), entry(clock: "[1,9223372036854775807]"),
      entry(clock: "[1,2147483648]", rest: #""type":"bath""#),
      correction(#"["\#(own)"]"#), correction(#"["\#(Self.other)","\#(own.uppercased())"]"#),
      correction(#"["\#(own)"]"#, type: "bath"), correction(#"[1,"\#(own)"]"#, type: "bath"),
    ]
    for line in lines { #expect(ArrivingLine(checking: line) == .refused, "\(line)") }
  }

  @Test func birthDetailsPass() {
    let date = #""birth_date":\#(field())"#
    let sex = #""sex":\#(field(value: #""female""#, rest: #","agreed":3"#))"#
    let lines = [
      details(date), details(sex), details(date + "," + sex), details(date + #","sex":null"#),
      details(#""birth_date":\#(field(value: "null", counter: "2147483647"))"#),
      // Ignored later, by every phone alike.
      details(#""birth_date":\#(field(value: #""2026-02-31""#))"#),
      details(#""sex":\#(field(value: #""unknown""#))"#),
    ]
    for line in lines { #expect(ArrivingLine(checking: line) == .birthDetails, "\(line)") }
    let seen = Array(repeating: "\"\(Self.other)\"", count: 800).joined(separator: ",")
    let long = details(#""sex":\#(field(value: "null", seen: "[\(seen)]"))"#)
    let largest = long + String(repeating: " ", count: 32 * 1024 - long.utf8.count)
    #expect(ArrivingLine(checking: largest) == .birthDetails)
    #expect(ArrivingLine(checking: largest + " ") == .refused)
  }

  @Test func refusedBirthDetails() {
    func date(_ field: String) -> String { details(#""birth_date":\#(field)"#) }
    let lines = [
      details(""), details(#""birth_date":null"#), details(#""name":\#(field())"#),
      details(#""birth_date":\#(field())"#, version: "1"),
      details(#""birth_date":\#(field())"#, version: "3"),
      date(field(id: "none")), date(field(value: "20260806")), date(field(wall: "-1")),
      date(field(counter: "-1")), date(field(counter: "2147483648")), date(field(seen: "[1]")),
      date(field(seen: "null")), date(field(rest: #","agreed":"yes""#)),
      date(field()) + "\n", #"{"v":2,"type":"birthDetails"}"#,
      // Would pass as an unknown entry.
      entry(rest: #""type":"birthDetails""#),
    ]
    for line in lines { #expect(ArrivingLine(checking: line) == .refused, "\(line)") }
  }
}
