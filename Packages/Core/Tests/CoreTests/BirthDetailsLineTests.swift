import Foundation
import Testing

@testable import Core

struct BirthDetailsLineTests {
  private static let first = UUID(uuidString: "00000000-0000-4000-8000-000000000001")
  private static let second = UUID(uuidString: "00000000-0000-4000-8000-000000000002")
  /// 2026-12-15, 23:30 in UTC.
  private let evening = Date(timeIntervalSince1970: 1_797_377_400)
  private let enrollment = BirthDetailsEnrollment(accountID: UUID(), logID: UUID(), id: UUID())

  private func detail<Value>(
    _ id: UUID?, _ value: Value?, seen: [UUID] = [], agreed: Int64? = nil
  ) throws -> WaitingDetail<Value> {
    WaitingDetail(
      change: BirthDetail(id: try #require(id), value: value, stamp: .init(wall: 5, counter: 1)),
      seen: seen, agreedRevision: agreed)
  }

  private func line(birthDate: String? = nil, sex: String? = nil) -> String {
    let fields = [
      birthDate.map { #""birth_date":\#(field(1, $0))"# }, sex.map { #""sex":\#(field(2, $0))"# },
    ].compactMap(\.self).joined(separator: ",")
    return #"{"v":2,"type":"birthDetails","changes":{\#(fields)}}"#
  }

  private func field(_ number: Int, _ value: String) -> String {
    #"{"id":"00000000-0000-4000-8000-00000000000\#(number)","value":\#(value),"wall":5,"#
      + #""counter":1,"seen":[]}"#
  }

  @Test func whatIsWrittenReadsTheSame() throws {
    let waiting = WaitingBirthDetails(
      birthDate: try detail(Self.first, BirthDate(text: "2026-08-06"), agreed: 3),
      sex: try detail(Self.second, BabySex?.none, seen: [UUID()]))
    let text = try BirthDetailsLine.text(for: waiting)
    #expect(try BirthDetailsLine.text(for: waiting) == text)
    #expect(ArrivingLine(checking: text) == .birthDetails)
    let line = try #require(BirthDetailsLine(text))
    #expect(line.birthDate == waiting.birthDate.map { .change($0) })
    #expect(line.sex == waiting.sex.map { .change($0) })
  }

  @Test func unknownIsNotRemoved() throws {
    let first = try #require(Self.first)
    let second = try #require(Self.second)
    let unknown = try #require(BirthDetailsLine(line(birthDate: #""2026-02-30""#, sex: #""x""#)))
    #expect(unknown.birthDate == .unusable(first, seen: []))
    #expect(unknown.sex == .unusable(second, seen: []))
    let removed = try #require(BirthDetailsLine(line(sex: "null")))
    #expect(removed.sex == .change(try detail(second, nil)))
    #expect(removed.birthDate == nil)
  }

  @Test func anUnusableValueIsDecidedAndTheOtherFieldCounts() throws {
    var stored = StoredBirthDetails()
    let good = try #require(BirthDetailsLine(line(sex: #""female""#)))
    stored.apply(good, uploadedAt: evening, in: enrollment)
    let second = try #require(BirthDetailsLine(line(birthDate: #""2026-08-06""#, sex: #""x""#)))
    stored.apply(second, uploadedAt: evening, in: enrollment)
    #expect(stored.shown(in: enrollment).values.sex == .female)
    #expect(stored.shown(in: enrollment).values.birthDate == BirthDate(text: "2026-08-06"))
    #expect(stored.shared?.row.revision == 2)
  }

  @Test(arguments: [("2026-12-16", true), ("2026-12-17", false)])
  func aDayAfterTheUploadIsTheLast(day: String, counts: Bool) throws {
    var stored = StoredBirthDetails()
    stored.change(.birthDate(BirthDate(text: day)), in: enrollment, now: evening)
    let waiting = try #require(stored.waiting(in: enrollment))
    let line = try #require(BirthDetailsLine(try BirthDetailsLine.text(for: waiting)))
    stored.apply(line, uploadedAt: evening, in: enrollment)
    #expect((stored.shown(in: enrollment).values.birthDate != nil) == counts)
    #expect(stored.waiting(in: enrollment) == nil)
  }

  @Test func twoFieldsRaiseTheRevisionOnce() throws {
    var stored = StoredBirthDetails()
    let both = try #require(BirthDetailsLine(line(birthDate: #""2026-08-06""#, sex: #""male""#)))
    stored.apply(both, uploadedAt: evening, in: enrollment)
    let once = stored
    stored.apply(both, uploadedAt: evening + 60, in: enrollment)
    #expect(stored == once)
    #expect(stored.shared?.row.revision == 1)
  }

  @Test func theLimitIs32KiB() throws {
    let removed = line(sex: "null")
    let room = ArrivingLine.maximumBirthDetailsBytes - removed.utf8.count
    #expect(BirthDetailsLine(removed + String(repeating: " ", count: room)) != nil)
    #expect(BirthDetailsLine(removed + String(repeating: " ", count: room + 1)) == nil)
  }

  @Test func onlyBirthDetailsRead() {
    #expect(BirthDetailsLine(line()) == nil)
    #expect(BirthDetailsLine(#"{"v":3,"type":"birthDetails","changes":{}}"#) == nil)
    #expect(BirthDetailsLine("") == nil)
  }

  /// Written by a build before encrypted logs.
  @Test func todaysFileStaysTheSame() throws {
    var stored = StoredBirthDetails()
    stored.change(.sex(.female), in: enrollment, now: evening)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let text = try #require(String(bytes: try encoder.encode(stored), encoding: .utf8))
    #expect(!text.contains("decided"))
    let read = try JSONDecoder().decode(StoredBirthDetails.self, from: Data(text.utf8))
    #expect(read == stored)
  }
}
