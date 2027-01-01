import Foundation

/// Why a request about an encrypted log didn't do what it should.
enum LogRequestFailure: Error, Equatable, Sendable {
  case offline
  /// The server can't answer now.
  case unavailable
  case signedOut
  case otherAccount
  /// The server refused: this account isn't in the log, or the log is gone.
  case notInLog
  /// Unknown, used or expired.
  case invalidInvite
  /// The log ID or this phone's nonce belongs to something else.
  case alreadyUsed
  case refusedValue
  case missingValue
  case limitReached
  /// A refusal this version doesn't know. Says nothing about whether the log is there.
  case unknown(code: String)
  case invalidAnswer
  /// The answer is about another log than the one asked for.
  case otherLog
  /// The key isn't this log's.
  case wrongKey
  case invalidName
  case tooLong

  /// The server decided. It may have meant an earlier request of this phone that came late.
  var isRefusal: Bool {
    switch self {
    case .notInLog, .invalidInvite, .alreadyUsed, .refusedValue, .missingValue, .limitReached,
      .unknown:
      true
    default: false
    }
  }

  /// - Parameter answer: Its body. A limit comes with status 500, so the code goes first.
  init(status: Int, answer: Data) {
    struct Refusal: Decodable {
      let code: String
      let message: String?
    }
    guard let refusal = try? JSONDecoder().decode(Refusal.self, from: answer),
      !refusal.code.hasPrefix("PGRST")
    else {
      self =
        switch status {
        case 401: .signedOut
        case 408, 429, 500...: .unavailable
        default: .unknown(code: "HTTP \(status)")
        }
      return
    }
    self =
      switch (refusal.code, refusal.message) {
      case ("42501", "Active membership required"): .notInLog
      case ("42501", "Sign in with Apple required"): .signedOut
      case ("22023", _): .invalidInvite
      case ("22004", _): .missingValue
      case ("23505", _): .alreadyUsed
      case ("23514", _): .refusedValue
      case ("54000", _): .limitReached
      // The server failed, like a timeout or a lock it gave up on. It refused nothing.
      case _ where status >= 500: .unavailable
      default: .unknown(code: refusal.code)
      }
  }
}

/// A key that the server's check value or the start of the log has proven to be its log's. Nothing
/// is sealed or opened with any other.
struct CheckedLogKey: Equatable, Sendable, KeepsQuiet {
  let key: LogKey
  var logID: UUID { key.logID }

  init(_ key: LogKey, logID: UUID, check: Data) throws(LogRequestFailure) {
    guard key.logID == logID else { throw .otherLog }
    guard key.check == check else { throw .wrongKey }
    self.key = key
  }

  /// Only for a log that this very key is about to start.
  init(starting key: LogKey) { self.key = key }
}

/// Someone's name in a log, as this phone can show it.
enum LogName: Equatable, Sendable {
  case known(String)
  /// Its box doesn't open, or holds none.
  case unknown

  /// - Returns: Trimmed. Nil if it isn't 1 to 40 characters long.
  static func checked(_ name: String) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return (1...40).contains(trimmed.unicodeScalars.count) ? trimmed : nil
  }

  static func seal(_ name: String, of account: UUID, with key: CheckedLogKey) throws -> Data {
    guard let name = checked(name) else { throw LogRequestFailure.invalidName }
    return try LogBox.seal(Data(name.utf8), as: .name(account: account), with: key.key)
  }

  init(opening box: Data?, of account: UUID, with key: CheckedLogKey) {
    let content = box.flatMap { try? LogBox.open($0, as: .name(account: account), with: key.key) }
    let name = content.flatMap { String(bytes: $0, encoding: .utf8) }.flatMap(Self.checked)
    self = name.map(Self.known) ?? .unknown
  }
}

/// What the server tells an account about an encrypted log it is in.
struct EncryptedLog: Decodable, Equatable, Sendable {
  let logID: UUID
  private let check: LogBytes
  let caregiverID: UUID
  private let startedAtMs: Int64
  let others: [OtherPerson]

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case check = "key_check"
    case caregiverID = "caregiver_id"
    case startedAtMs = "started_at_ms"
    case others
  }

  var keyCheck: Data { check.data }
  var startedAt: Date { Date(timeIntervalSince1970: Double(startedAtMs) / 1000) }

  func checked(_ key: LogKey) throws(LogRequestFailure) -> CheckedLogKey {
    try CheckedLogKey(key, logID: logID, check: keyCheck)
  }
}

/// Someone else in the log.
struct OtherPerson: Decodable, Equatable, Sendable {
  let userID: UUID
  private let nameBox: LogBytes?

  enum CodingKeys: String, CodingKey {
    case userID = "user_id"
    case nameBox = "name_box"
  }

  func name(with key: CheckedLogKey) -> LogName {
    LogName(opening: nameBox?.data, of: userID, with: key)
  }
}

struct LogInvite: Decodable, Equatable, Sendable {
  let logID: UUID
  private let check: LogBytes
  private let nameBox: LogBytes?

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case check = "key_check"
    case nameBox = "name_box"
  }

  /// With another phone.
  var isAlreadyIn: Bool { nameBox != nil }

  func checked(_ key: LogKey) throws(LogRequestFailure) -> CheckedLogKey {
    try CheckedLogKey(key, logID: logID, check: check.data)
  }

  /// The name this account already has there. Nil if it isn't in the log.
  func ownName(_ account: UUID, with key: CheckedLogKey) -> LogName? {
    nameBox.map { LogName(opening: $0.data, of: account, with: key) }
  }
}

struct LogPerson: Decodable, Equatable, Sendable {
  enum Role: String, Decodable, Sendable { case owner, member }

  let userID: UUID
  let caregiverID: UUID
  let role: Role
  private let nameBox: LogBytes?

  enum CodingKeys: String, CodingKey {
    case userID = "user_id"
    case caregiverID = "caregiver_id"
    case role
    case nameBox = "name_box"
  }

  func name(with key: CheckedLogKey) -> LogName {
    LogName(opening: nameBox?.data, of: userID, with: key)
  }
}

enum LogStatus: String, Decodable, Sendable {
  case owner, active
  /// Also a log that is gone or never was.
  case removed
}

struct LogUploadAnswer: Decodable, Equatable, Sendable {
  enum Upload: String, Decodable, Sendable { case stored, there }
  enum WidgetBox: String, Decodable, Sendable {
    case taken
    case notTaken = "not_taken"
  }

  let upload: Upload
  let widgetBox: WidgetBox

  enum CodingKeys: String, CodingKey {
    case upload
    case widgetBox = "widget_box"
  }
}

enum LogWidgetBoxAnswer: String, Decodable, Sendable {
  case taken
  /// The newest upload has a box already.
  case covered
  /// The log has something newer: catch up first.
  case behind
}
