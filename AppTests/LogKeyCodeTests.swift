import Foundation
import Testing

struct LogKeyCodeTests {
  private let short = "CL1.AQARIjNEVWZ3iJmqu8zd7v8AAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHw"
  private let long =
    "CL1.AQARIjNEVWZ3iJmqu8zd7v8AAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eH_Dx8vP09fb3-Pn6-_z9_v8"
  private let serverCode = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"

  private func failure(_ text: String) -> LogKeyCode.Failure? {
    do {
      _ = try LogKeyCode(text: text)
      return nil
    } catch { return error }
  }

  @Test func fixedTexts() throws {
    let invite = try #require(LogKeyCode.Invite(serverCode: serverCode))
    #expect(LogKeyCode(key: LogKeySample.key).text == short)
    #expect(LogKeyCode(key: LogKeySample.key, invite: invite).text == long)
    let plain = try LogKeyCode(text: short)
    #expect(plain.key == LogKeySample.key)
    #expect(plain.invite == nil)
    let joining = try LogKeyCode(text: long)
    #expect(joining.key == LogKeySample.key)
    #expect(joining.invite?.serverCode == serverCode)
  }

  @Test func otherServerCodesAreNoInvite() {
    for code in [
      "", serverCode.uppercased(), String(serverCode.dropLast()), serverCode + "0",
      serverCode.replacing("f0", with: "g0"), serverCode.replacing("f0", with: "é0"),
    ] {
      #expect(LogKeyCode.Invite(serverCode: code) == nil)
    }
  }

  @Test func oldInvite() {
    #expect(failure(serverCode) == .old)
  }

  @Test func newerVersions() {
    #expect(failure("CL2.anything") == .newerVersion)
    #expect(failure("CL12.") == .newerVersion)
    // Version byte 2, also with a length this app doesn't know.
    #expect(failure(short.replacing("CL1.AQ", with: "CL1.Ag")) == .newerVersion)
    #expect(failure("CL1.AgAA") == .newerVersion)
  }

  @Test func wrongLengths() {
    for text in [
      "CL1.", "CL1.A", String(short.dropLast()), short + "A", String(long.dropLast()), long + "A",
    ] {
      #expect(failure(text) == .wrongLength, "\(text.count) characters")
    }
  }

  @Test func damagedTexts() {
    for text in [
      "", "CL", "CL1", "CL0.AQ", "CLx.AQ", "CL1.AAAA", short.replacing("CL1", with: "cl1"),
      " " + short, short + "\n",
      short + "==", short.replacing("AQAR", with: "AQ+R"), short.replacing("AQAR", with: "AQ R"),
      long.replacing("_", with: "/"), "https://example.com", serverCode + "0",
      // Bits beyond the last byte: a second spelling of the same key.
      String(short.dropLast()) + "x",
    ] {
      #expect(failure(text) == .damaged, "\(text)")
    }
  }

  /// No checksum: such a key reads fine and then doesn't fit the log.
  @Test func aChangedKeyDoesNotFit() throws {
    let changed = try LogKeyCode(text: short.replacing("AAQID", with: "AAQIE"))
    #expect(changed.key.logID == LogKeySample.logID)
    #expect(changed.key.check != LogKeySample.key.check)
  }
}
