#if DEBUG
  import Core
  import Foundation
  import Testing

  /// The whole app, from the first log to the last: what its requests and files give away.
  @MainActor
  struct EncryptedAppPrivacyTests {
    let server = PretendLogServer()

    /// The key, as the forms something could write it in.
    private func forms(_ key: Data) -> [String] {
      [
        key.map { String(format: "%02x", $0) }.joined(), key.base64EncodedString(),
        key.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
          .replacing("=", with: ""),
      ]
    }

    @Test func nothingReadableLeavesThePhones() async throws {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      try await owner.journal.changeBirthDetails(.birthDate(BirthDate(text: "2025-11-06")))
      await owner.create()
      await owner.flow.answerDetails(including: true)
      try await guest.join(owner)
      try await owner.log(.note("Slept badly"))
      try await owner.log(.bottle(amount: nil))
      try await owner.sync()
      try await guest.sync()
      _ = try await owner.inviteCode()
      #expect(try await guest.entries() == owner.entries())

      let log = try #require(owner.member).log
      let key = try #require(owner.phone.key(of: log))
      let words = [
        "Robin", "Sage", "Slept badly", "2025-11-06", "bottle", "birthDetails", "hlc",
      ]
      for secret in words + forms(key) { #expect(!server.carries(secret), "Sent \(secret)") }
      // The key is in the Keychain only.
      for phone in [owner, guest] {
        let files = FileManager.default.enumerator(
          at: phone.directory, includingPropertiesForKeys: nil)
        for file in try #require(files).compactMap({ $0 as? URL }) {
          guard let bytes = try? Data(contentsOf: file) else { continue }
          #expect(bytes.range(of: key) == nil)
          for form in forms(key) { #expect(bytes.range(of: Data(form.utf8)) == nil) }
        }
      }
    }

    /// Different single saves look the same on the server.
    @Test func savesHaveOneSize() async throws {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      for kind in [CareEvent.Kind.diaper(.wet), .bottle(amount: nil), .note("Slept badly")] {
        try await owner.log(kind)
        try await owner.sync()
      }
      let uploads = try #require(server.state.logs.values.first).uploads
      #expect(uploads.count == 3 && Set(uploads.map(\.box.count)).count == 1)
    }
  }
#endif
