import Foundation

/// v2 correction payload. Entry's synthesized representation belongs to v1.
struct WireEntry: Codable {
  let value: Entry

  init(_ value: Entry) { self.value = value }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: EventKey.self)
    switch try fields.decode(String.self, forKey: .kind) {
    case "bottle":
      let date = try fields.date(.timestamp)
      let bottle = try fields.bottleFields()
      value = .bottle(date: date, amount: bottle.amount, milk: bottle.milk)
    case "diaper":
      value = try .diaper(
        date: fields.date(.timestamp), kind: fields.decode(DiaperKind.self, forKey: .diaper))
    case "nursing":
      value = try .nursing(
        start: fields.date(.start), end: fields.decodeNil(forKey: .end) ? nil : fields.date(.end),
        side: fields.decodeIfPresent(Side.self, forKey: .side))
    case "pump":
      let start = try fields.decodeNil(forKey: .start) ? nil : fields.date(.start)
      let end = try fields.decodeNil(forKey: .end) ? nil : fields.date(.end)
      let duration = try fields.decodeIfPresent(Double.self, forKey: .durationSec)
      switch (start, end) {
      case (let start?, nil) where duration == nil:
        guard try fields.decodeIfPresent(Double.self, forKey: .amountValue) == nil,
          try fields.decodeIfPresent(String.self, forKey: .amountUnit) == nil
        else { throw fields.invalid(.amountValue, "Open pumps have no amount") }
        value = .pumping(start: start)
      case (nil, let end?): value = try .pump(end: end, amount: fields.volume(), duration: duration)
      default: throw fields.invalid(.start, "Expected open or past pump")
      }
    case "growth":
      value = try .growth(
        date: fields.date(.timestamp),
        measurement: fields.decode(GrowthMeasurement.self, forKey: .measurement))
    case "note":
      value = try .note(
        date: fields.date(.timestamp), text: fields.decode(String.self, forKey: .text))
    default: throw CareEvent.Unsupported()
    }
  }

  func encode(to encoder: Encoder) throws {
    var fields = encoder.container(keyedBy: EventKey.self)
    let kind: String
    switch value {
    case .bottle(let date, let amount, let milk):
      kind = "bottle"
      try fields.encodeDate(date, forKey: .timestamp)
      try fields.encodeVolume(amount)
      try fields.encodeMilk(milk)
    case .diaper(let date, let diaper):
      kind = "diaper"
      try fields.encodeDate(date, forKey: .timestamp)
      try fields.encode(diaper, forKey: .diaper)
    case .nursing(let start, let end, let side):
      kind = "nursing"
      try fields.encodeDate(start, forKey: .start)
      if let end {
        try fields.encodeDate(end, forKey: .end)
      } else {
        try fields.encodeNil(forKey: .end)
      }
      try fields.encodeIfPresent(side, forKey: .side)
    case .pumping(let start):
      kind = "pump"
      try fields.encodeDate(start, forKey: .start)
      try fields.encodeNil(forKey: .end)
    case .pump(let end, let amount, let duration):
      kind = "pump"
      try fields.encodeNil(forKey: .start)
      try fields.encodeDate(end, forKey: .end)
      try fields.encodeVolume(amount)
      try fields.encodeIfPresent(duration, forKey: .durationSec)
    case .growth(let date, let measurement):
      kind = "growth"
      try fields.encodeDate(date, forKey: .timestamp)
      try fields.encode(measurement, forKey: .measurement)
    case .note(let date, let text):
      kind = "note"
      try fields.encodeDate(date, forKey: .timestamp)
      try fields.encode(text, forKey: .text)
    }
    try fields.encode(kind, forKey: .kind)
  }
}
