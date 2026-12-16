import Testing

struct ControlIntentTests {
  @Test @MainActor func extensionCannotConfirmASave() async {
    let error = await #expect(throws: CareIntentError.self) {
      _ = try await LogBottleIntent().perform()
    }
    #expect(error?.errorDescription == "Couldn't save the bottle. Open Changelog to check.")
  }

  @Test(arguments: [true, false])
  @MainActor func extensionRejectsNursing(value: Bool) async {
    var nursing = NursingControlIntent()
    nursing.value = value
    let error = await #expect(throws: CareIntentError.self) {
      _ = try await nursing.perform()
    }
    #expect(error?.message == "Couldn't save the feed. Open Changelog to check.")
  }

  @Test(arguments: [DiaperKindOption.wet, .dirty, .mixed])
  @MainActor func extensionRejectsDiaper(kind: DiaperKindOption) async {
    let error = await #expect(throws: CareIntentError.self) {
      _ = try await LogDiaperControlIntent(kind: kind).perform()
    }
    #expect(error?.message == "Couldn't save the diaper. Open Changelog to check.")
  }
}
