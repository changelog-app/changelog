#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  extension QAHooks {
    static func newerFixture(_ state: String, now: Date) -> (events: [CareEvent], lines: Data) {
      let mixed = state == "mixed"
      var lines = Data()
      for day in 0..<(mixed ? 2 : 1) {
        let stamp = Int64(now.timeIntervalSince1970 - Double(day * 86_400)) * 1000
        let line = """
          {"v":2,"id":"00000000-0000-4000-8000-00000000006\(day)","at":\(stamp),"by":null,\
          "hlc":[\(stamp),0],"type":"diaper","diaper":"futureDiaper"}
          """
        lines.append(contentsOf: line.utf8)
        lines.append(0x0A)
      }
      let events: [CareEvent] =
        mixed
        ? [
          CareEvent(date: now - 900, kind: .diaper(.wet)),
          CareEvent(
            date: now - 3600,
            kind: .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula)),
        ] : []
      return (events, lines)
    }
  }
#endif
