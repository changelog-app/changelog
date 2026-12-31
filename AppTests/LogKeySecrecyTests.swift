import Core
import CryptoKit
import Foundation
import Testing

struct LogKeySecrecyTests {
  private let code = LogKeyCode(
    key: LogKeySample.key,
    invite: LogKeyCode.Invite(serverCode: "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"))

  /// The key, the four values and the QR text, each as bytes, hex and both kinds of Base64.
  private var needles: [Data] {
    let values =
      [LogKeySample.bytes]
      + [
        LogKeySample.logValue, LogKeySample.widgetValue, LogKeySample.idValue, LogKeySample.check,
      ].map { Data(hex: $0) }
    let texts = [code.text, LogKeyCode(key: LogKeySample.key).text]
    return (values + texts.map { Data($0.utf8) }).flatMap { value in
      let base64 = value.base64EncodedString().replacing("=", with: "")
      let url = base64.replacing("+", with: "-").replacing("/", with: "_")
      return [value]
        + [value.hex, value.hex.uppercased(), base64, url].map { Data($0.utf8) }
    }
  }

  private func leaks(_ haystack: Data) -> Bool {
    needles.contains { haystack.range(of: $0) != nil }
  }

  @Test func theSearchFindsWhatItLooksFor() {
    #expect(leaks(Data("text \(code.text) text".utf8)))
    #expect(leaks(Data([1]) + LogKeySample.bytes))
    #expect(leaks(Data(LogKeySample.check.utf8)))
  }

  /// With the key in use in the same process, as later parts have it.
  @Test func diagnosticsAndBackupHoldNone() async throws {
    let box = try LogBox.seal(
      LogBox.content(of: LogKeySample.lines), as: .upload(id: LogKeySample.uploadID),
      with: code.key)
    #expect(!leaks(box))
    let report = DiagnosticsReport(
      version: "1.0", build: "1", iOSVersion: "27.0", syncState: .off, backupShared: true,
      account: .signedOut)
    #expect(!leaks(Data(report.text.utf8)))

    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let event = CareEvent(
      date: Date(timeIntervalSince1970: 1_797_000_000), kind: .bottle(amount: nil),
      by: LogKeySample.account)
    let export = try await BackupFiles(directory: directory).export(
      Backup(events: [event], volumeUnit: .milliliters, growthUnits: .metric))
    let file = try Data(contentsOf: export.url)
    #expect(!file.isEmpty)
    #expect(!leaks(file))
  }

  @Test func errorsAndPrintedFormsHoldNone() throws {
    let key = code.key
    var values: [Any] = [
      key, code, try #require(code.invite), key.logValue, key.widgetValue,
      LogKeychain.Copy.fits(key), [key], ["key": code], Optional(key) as Any,
      LogBox.Purpose.name(account: LogKeySample.account),
    ]
    values += [LogBox.Failure.tooLong, .unknownVersion, .damaged] as [LogBox.Failure]
    values +=
      [LogKeyCode.Failure.old, .newerVersion, .wrongLength, .damaged] as [LogKeyCode.Failure]
    values +=
      [LogKeychain.Failure.notReadable, .missing, .wrong, .notSaved] as [LogKeychain.Failure]
    for value in values {
      var dumped = ""
      dump(value, to: &dumped)
      var printed = [dumped, String(describing: value), String(reflecting: value), "\(value)"]
      if let error = value as? any Error {
        printed += [error.localizedDescription, "\(error as NSError)"]
      }
      for text in printed {
        #expect(!leaks(Data(text.utf8)))
        #expect(!text.contains("f0f1f2f3f4f5f6f7"))
        // As a list of numbers, like a dump of bytes.
        #expect(!text.contains("4, 5, 6, 7") && !text.contains("240, 241"))
      }
    }
    #expect("\(key)" == "LogKey")
  }
}
