import Testing

struct ControlIntentTests {
  @Test @MainActor func extensionCannotConfirmASave() async {
    let error = await #expect(throws: CareIntentError.self) {
      _ = try await LogBottleIntent().perform()
    }
    #expect(error?.errorDescription == "Couldn't save the bottle. Open Changelog to check.")
  }
}
