import CryptoKit
import Foundation
import Testing

/// Made up. The fixed values in these tests come from Python's `hmac` and OpenSSL, not CryptoKit.
enum LogKeySample {
  static let logID = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
  static let account = UUID(uuidString: "A0A1A2A3-A4A5-A6A7-A8A9-AAABACADAEAF")!
  static let bytes = Data(0..<32)
  static let key = LogKey(logID: logID, bytes: bytes)!
  static let lines = [#"{"v":2,"a":1}"#, #"{"v":2,"b":2}"#]
  static let uploadID = UUID(uuidString: "9B97E1C3-A4F4-7E71-25E0-A408B2902AF9")!
  static let logValue = "6af75528a8e2b2e53fa8144be20f211098a561173a2b7ad4aa698efa29c0c50d"
  static let widgetValue = "627e2a153c203e18920149b2b0c4ee5d22f7e505da7b86dd68fd823fba6cd25d"
  static let idValue = "0eb40b41518d2b6e11e956fe5ae01d8b555ce956ed8ec075ed7cac151a100afd"
  static let check = "6c03366692091b862ea6dc72b117cd5b53855af960dd46c663cd241e8af7fd17"
}

extension Data {
  init(hex: String) {
    let digits = hex.compactMap(\.hexDigitValue)
    self.init(
      stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) })
  }
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension SymmetricKey {
  var hex: String { withUnsafeBytes { Data($0).hex } }
}

struct LogKeyTests {
  private let key = LogKeySample.key

  @Test func valuesMadeFromTheKey() {
    #expect(key.bytes == LogKeySample.bytes)
    #expect(key.logValue.hex == LogKeySample.logValue)
    #expect(key.widgetValue.hex == LogKeySample.widgetValue)
    #expect(key.check.hex == LogKeySample.check)
  }

  @Test func uploadIDs() throws {
    let content = LogBox.content(of: LogKeySample.lines)
    #expect(key.uploadID(of: content) == LogKeySample.uploadID)
    let next = UUID(uuidString: "1040748E-D50D-9A92-0576-09A1D11CA0AA")
    #expect(key.uploadID(of: content, attempt: 1) == next)
    let otherLog = try #require(LogKey(logID: LogKeySample.account, bytes: LogKeySample.bytes))
    let others = [
      otherLog.uploadID(of: content), key.uploadID(of: content + Data([0x0A])),
      key.uploadID(of: LogBox.content(of: LogKeySample.lines.reversed())),
      key.uploadID(of: content, attempt: 1), key.uploadID(of: content, attempt: 2),
      key.uploadID(of: content),
    ]
    #expect(Set(others).count == others.count)
  }

  @Test func newKeysDifferAndOtherLengthsAreNone() {
    let (first, second) = (LogKey(), LogKey())
    #expect(first.bytes.count == 32)
    #expect(first.bytes != second.bytes)
    #expect(first.logID != second.logID)
    for count in [0, 16, 31, 33] {
      #expect(LogKey(logID: LogKeySample.logID, bytes: Data(count: count)) == nil)
    }
  }
}
