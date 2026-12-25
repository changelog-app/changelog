import Core
import Testing

struct PhoneEraseMessageTests {
  @Test func localSuccessNeedsNoWarningWhenRemovalIsCertain() {
    for removal in [PhoneRemoval.removed, .notRegistered] {
      #expect(removal.message(isOwner: nil, practice: true) == "Erased from this iPhone.")
    }
  }

  @Test(arguments: [true, false])
  func uncertainRemovalNamesTheLogAndWhoLosesSync(practice: Bool) {
    let removal = PhoneRemoval.unconfirmed
    let log = practice ? "practice log" : "shared log"
    let warning = """
      Erased from this iPhone. Couldn't confirm it was removed from the \(log), \
      so a feed timer may still appear here.
      """
    let partner = removal.message(isOwner: false, practice: practice)
    #expect(
      partner == """
        \(warning) The log's owner can remove you in Settings > Caregivers. \
        That stops sync on all your iPhones.
        """)
    #expect(
      removal.message(isOwner: true, practice: practice) == """
        \(warning) Your partner can leave the log, or you can end sharing from another iPhone \
        signed in as you. Ending sharing stops sync for everyone.
        """)
    #expect(
      removal.message(isOwner: nil, practice: practice) == """
        \(partner) If you own the log, end sharing from another iPhone signed in as you. \
        That stops sync for everyone.
        """)
  }
}
