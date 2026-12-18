import Foundation
import Testing

@testable import Core

private let eventID = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001")!
private let reference = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000002")!
private let date = Date(timeIntervalSinceReferenceDate: 25.125)
private let volume = Volume(value: 2.5, unit: .fluidOunces)
private let measurement = GrowthMeasurement(
  weight: .init(value: 8, unit: .pounds), length: .init(value: 50, unit: .centimeters),
  headCircumference: .init(value: 14, unit: .inches))
private let legacyGrowthJSON = """
  {"headCircumference":{"unit":"inches","value":14},"length":{"unit":"centimeters","value":50},\
  "weight":{"unit":"pounds","value":8}}
  """
private let growthJSON = """
  {"headCircumference":{"unit":"centimeters","value":35.56},"length":{"unit":"centimeters","value":50},\
  "weight":{"unit":"grams","value":3628.73896}}
  """

private struct WireFixture {
  let kind: CareEvent.Kind
  let legacy: String
  let fields: String

  init(_ kind: CareEvent.Kind, _ legacy: String, _ fields: String) {
    self.kind = kind
    self.legacy = legacy
    self.fields = fields
  }

  static func correction(_ entry: Entry?, _ legacy: String?, _ replacement: String) -> Self {
    let field = legacy.map { #","replacement":\#($0)"# } ?? ""
    return Self(
      .correction(entryID: reference, replacement: entry),
      #"{"correction":{"entryID":"BBBBBBBB-0000-4000-8000-000000000002"\#(field)}}"#,
      """
      "type":"correction","entry":"bbbbbbbb-0000-4000-8000-000000000002","replacement":\(replacement),"observed":[]
      """)
  }
}

// Legacy fragments captured from the pre-v2 JSONEncoder. Never derive them from current models.
private let events: [WireFixture] = [
  .init(
    .bottle(amount: volume, milk: .breastMilk),
    #"{"bottle":{"amount":{"unit":"fluidOunces","value":2.5},"milk":"breastMilk"}}"#,
    #""type":"bottle","amountUnit":"floz","amountValue":2.5,"milk":"breast""#),
  .init(
    .nursingStart(side: .left), #"{"nursingStart":{"side":"left"}}"#,
    #""type":"nursingStart","side":"left""#),
  .init(
    .nursingSwitch(startID: reference, side: .right),
    #"{"nursingSwitch":{"side":"right","startID":"BBBBBBBB-0000-4000-8000-000000000002"}}"#,
    #""type":"nursingSwitch","side":"right","start":"bbbbbbbb-0000-4000-8000-000000000002""#),
  .init(
    .nursingStop(startID: reference),
    #"{"nursingStop":{"startID":"BBBBBBBB-0000-4000-8000-000000000002"}}"#,
    #""type":"nursingStop","start":"bbbbbbbb-0000-4000-8000-000000000002""#),
  .init(.pumpStart, #"{"pumpStart":{}}"#, #""type":"pumpStart""#),
  .init(
    .pumpStop(startID: reference),
    #"{"pumpStop":{"startID":"BBBBBBBB-0000-4000-8000-000000000002"}}"#,
    #""type":"pumpStop","start":"bbbbbbbb-0000-4000-8000-000000000002""#),
  .init(
    .pumpAmount(stopID: reference, amount: volume),
    """
    {"pumpAmount":{"amount":{"unit":"fluidOunces","value":2.5},\
    "stopID":"BBBBBBBB-0000-4000-8000-000000000002"}}
    """,
    """
    "type":"pumpAmount","amountUnit":"floz","amountValue":2.5,"stop":"bbbbbbbb-0000-4000-8000-000000000002"
    """),
  .init(
    .pump(amount: volume, duration: 12.5),
    #"{"pump":{"amount":{"unit":"fluidOunces","value":2.5},"duration":12.5}}"#,
    #""type":"pump","durationSec":12.5,"amountValue":2.5,"amountUnit":"floz""#),
  .init(
    .stopUndone(stopID: reference),
    #"{"stopUndone":{"stopID":"BBBBBBBB-0000-4000-8000-000000000002"}}"#,
    #""type":"stopUndone","stop":"bbbbbbbb-0000-4000-8000-000000000002""#),
  .init(.diaper(.mixed), #"{"diaper":{"_0":"mixed"}}"#, #""type":"diaper","diaper":"mixed""#),
  .init(
    .growth(measurement), #"{"growth":{"_0":\#(legacyGrowthJSON)}}"#,
    #""type":"growth","measurement":\#(growthJSON)"#),
  .init(.note("Sample"), #"{"note":{"_0":"Sample"}}"#, #""type":"note","text":"Sample""#),
]

private let corrections: [WireFixture] = [
  .correction(
    .bottle(date: date, amount: volume, milk: .formula),
    #"{"bottle":{"amount":{"unit":"fluidOunces","value":2.5},"date":25.125,"milk":"formula"}}"#,
    #"{"kind":"bottle","at":978307225125,"amountValue":2.5,"amountUnit":"floz","milk":"formula"}"#),
  .correction(
    .diaper(date: date, kind: .dirty), #"{"diaper":{"date":25.125,"kind":"dirty"}}"#,
    #"{"kind":"diaper","at":978307225125,"diaper":"dirty"}"#),
  .correction(
    .nursing(start: date, end: date, side: .both),
    #"{"nursing":{"end":25.125,"side":"both","start":25.125}}"#,
    #"{"kind":"nursing","start":978307225125,"end":978307225125,"side":"both"}"#),
  .correction(
    .pump(end: date, amount: volume, duration: 12.5),
    #"{"pump":{"amount":{"unit":"fluidOunces","value":2.5},"duration":12.5,"end":25.125}}"#,
    """
    {"kind":"pump","start":null,"end":978307225125,"durationSec":12.5,"amountValue":2.5,"amountUnit":"floz"}
    """),
  .correction(
    .pumping(start: date), #"{"pumping":{"start":25.125}}"#,
    #"{"kind":"pump","start":978307225125,"end":null}"#),
  .correction(
    .growth(date: date, measurement: measurement),
    #"{"growth":{"date":25.125,"measurement":\#(legacyGrowthJSON)}}"#,
    #"{"kind":"growth","at":978307225125,"measurement":\#(growthJSON)}"#),
  .correction(
    .note(date: date, text: "Sample"), #"{"note":{"date":25.125,"text":"Sample"}}"#,
    #"{"kind":"note","at":978307225125,"text":"Sample"}"#),
  .correction(nil, nil, "null"),
]

private func object(_ data: Data) throws -> NSDictionary {
  try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
}

@Test func eventFormatMigratesEveryLegacyKindAndReplacement() throws {
  for fixture in events + corrections {
    let legacy = """
      {"date":25.125,"id":"AAAAAAAA-0000-4000-8000-000000000001","kind":\(fixture.legacy)}
      """
    let expected = """
      {"v":2,"at":978307225125,"id":"aaaaaaaa-0000-4000-8000-000000000001","by":null,\
      "hlc":[978307225125,0],\(fixture.fields)}
      """
    let event = try JSONDecoder().decode(CareEvent.self, from: Data(legacy.utf8))
    #expect(event.id == eventID)
    #expect(event.date == date)
    #expect(event.kind == fixture.kind)
    let encoded = try JSONEncoder().encode(event)
    #expect(try object(encoded) == object(Data(expected.utf8)))
    #expect(try JSONDecoder().decode(CareEvent.self, from: encoded) == event)
  }
}

@Test func eventFormatPreservesAttributionClockAndObservedIDs() throws {
  let line = """
    {"at":978307225125,"by":"cccccccc-0000-4000-8000-000000000003",\
    "entry":"bbbbbbbb-0000-4000-8000-000000000002","hlc":[978307226001,7],\
    "id":"aaaaaaaa-0000-4000-8000-000000000001",\
    "observed":["bbbbbbbb-0000-4000-8000-000000000002"],\
    "replacement":{"end":null,"kind":"nursing","side":"left","start":978307225125},\
    "type":"correction","v":2}
    """
  let bytes = Data(line.utf8)
  let event = try JSONDecoder().decode(CareEvent.self, from: bytes)
  #expect(event.by == UUID(uuidString: "cccccccc-0000-4000-8000-000000000003"))
  #expect(event.hlc == .init(wall: 978_307_226_001, counter: 7))
  #expect(
    event.kind
      == .correction(
        entryID: reference, replacement: .nursing(start: date, end: nil, side: .left),
        observed: [reference]))
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  #expect(try encoder.encode(event) == bytes)
}

@Test func eventFormatRoundsDatesAtCreation() throws {
  let earlier = Date(timeIntervalSince1970: -1.2346)
  let later = Date(timeIntervalSince1970: 12.3454)
  let event = CareEvent(
    date: earlier,
    kind: .correction(
      entryID: reference, replacement: .nursing(start: earlier, end: later, side: .both)))
  let start = Date(timeIntervalSince1970: -1.235)
  let end = Date(timeIntervalSince1970: 12.345)
  #expect(event.date == start)
  #expect(
    event.kind
      == .correction(
        entryID: reference, replacement: .nursing(start: start, end: end, side: .both)))
  #expect(try JSONDecoder().decode(CareEvent.self, from: JSONEncoder().encode(event)) == event)
}

@Test func eventFormatOnlySkipsUnsupportedValues() {
  let common = """
    "id":"aaaaaaaa-0000-4000-8000-000000000001","at":978307225125,"by":null,"hlc":[978307225125,0]
    """
  for fields in [
    #""v":3,"type":"pumpStart""#, #""v":2,"type":"futureEvent""#,
    #""v":2,"type":"diaper","diaper":"futureDiaper""#,
  ] {
    let bytes = Data("{\(common),\(fields)}".utf8)
    #expect(throws: CareEvent.Unsupported.self) {
      try JSONDecoder().decode(CareEvent.self, from: bytes)
    }
  }
  for fields in [#""v":2,"type":"diaper""#, #""v":2,"type":"diaper","diaper":7"#] {
    let bytes = Data("{\(common),\(fields)}".utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(CareEvent.self, from: bytes) }
  }
}

@Test func eventFormatDistinguishesUnknownLegacyCasesFromBrokenPayloads() {
  func decode(_ kind: String) throws -> CareEvent {
    let legacy = #"{"id":"AAAAAAAA-0000-4000-8000-000000000001","date":25.125,"kind":\#(kind)}"#
    return try JSONDecoder().decode(CareEvent.self, from: Data(legacy.utf8))
  }
  for kind in [
    #"{"futureKind":{}}"#, #"{"diaper":{"_0":"futureDiaper"}}"#,
    #"{"correction":{"entryID":"BBBBBBBB-0000-4000-8000-000000000002","replacement":{"futureEntry":{}}}}"#,
  ] {
    #expect(throws: CareEvent.Unsupported.self) { try decode(kind) }
  }
  for kind in [#"{"diaper":{}}"#, #"{"diaper":{"_0":7}}"#, #"{"pumpStart":{},"futureKind":{}}"#] {
    #expect(throws: DecodingError.self) { try decode(kind) }
  }
}
