import Core
import Foundation

/// Lines as another phone would send them. Made up.
enum LogSampleLines {
  static func diaper(_ id: UUID = UUID()) -> String {
    line(id, #""type":"diaper","diaper":"wet""#)
  }

  static func note(_ text: String, id: UUID = UUID()) -> String {
    line(id, #""type":"note","text":"\#(text)""#)
  }

  static func line(_ id: UUID = UUID(), _ rest: String) -> String {
    let id = id.uuidString.lowercased()
    return #"{"v":2,"id":"\#(id)","at":1797000000000,"by":null,"hlc":[1797000000000,2],\#(rest)}"#
  }
}

enum LogSampleAccess {
  static let key = Data(repeating: 0xFB, count: 32)

  static func make(log: UUID) -> WidgetCredentials.Access {
    WidgetCredentials.Access(
      device: UUID(), user: UUID(), log: log, join: UUID(),
      endpoint: URL(string: "https://pretend.invalid/functions/v1/widget-summary")!, key: key)
  }
}
