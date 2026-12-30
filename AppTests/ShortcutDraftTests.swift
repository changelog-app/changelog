import Core
import Foundation
import Testing

struct ShortcutDraftTests {
  private let locale = Locale(identifier: "en_US")

  private func bottle(
    _ stored: String = "90.0,120.0,150.0", unit: VolumeUnit = .milliliters
  ) -> BottleShortcutDraft {
    BottleShortcutDraft(stored: stored, unit: unit, locale: locale)
  }

  // MARK: Bottle amounts

  @Test(arguments: ["", "90.0,120.0,150.0"])
  func openingAndLeavingStoresNothing(stored: String) {
    var draft = bottle(stored)
    #expect(draft.texts.allSatisfy { !$0.isEmpty })
    #expect(draft.leave(locale: locale) == nil)
    draft.setText(draft.texts[0], at: 0)
    #expect(draft.leave(locale: locale) == nil)
    #expect(draft.issue(typing: nil, locale: locale) == nil)
  }

  @Test func oneChangedAmountIsStoredOnce() {
    var draft = bottle()
    draft.setText("100", at: 0)
    #expect(draft.leave(locale: locale) == [100, 120, 150])
    #expect(draft.leave(locale: locale) == nil)
  }

  @Test(arguments: [
    ("120", "Enter three different amounts."), ("501", "Enter up to 500 mL."),
    ("", "Enter an amount greater than zero."), ("0", "Enter an amount greater than zero."),
    ("90.5", "Use whole milliliters."), ("9,5", "Use whole milliliters."),
  ])
  func wrongAmountsAreNeverStored(text: String, reason: String) {
    var draft = bottle()
    draft.setText(text, at: 0)
    #expect(draft.leave(locale: locale) == nil)
    #expect(draft.issue(typing: nil, locale: locale) == ShortcutIssue(index: 0, text: reason))
  }

  @Test func typingShowsOnlyWhatMoreDigitsCantFix() {
    var draft = bottle(unit: .fluidOunces)
    for text in ["", "0", "0."] {
      draft.setText(text, at: 1)
      #expect(draft.issue(typing: 1, locale: locale) == nil)
      #expect(draft.issue(typing: 2, locale: locale)?.index == 1)
    }
    draft.setText("4.25", at: 1)
    #expect(
      draft.issue(typing: 1, locale: locale)?.text == "Use a number with up to one decimal place.")
    draft.setText("4.5", at: 1)
    #expect(draft.issue(typing: 1, locale: locale) == nil)
  }

  // MARK: Custom minutes

  /// Leaving with this text. Also what closing the page does.
  private func leave(_ text: String) -> (draft: TimeShortcutDraft?, minutes: Int?) {
    var draft: TimeShortcutDraft? = TimeShortcutDraft(15)
    draft?.text = text
    let change = TimeShortcutDraft.leave(&draft, stored: [5, 15, 30])
    #expect(change == nil || change?.old == 15)
    return (draft, change?.new)
  }

  @Test(arguments: ["1", "45", "120"])
  func validMinutesAreStored(text: String) {
    let left = leave(text)
    #expect(left.draft == nil)
    #expect(left.minutes == Int(text))
  }

  @Test(arguments: ["", "15"])
  func emptyOrUnchangedMinutesKeepTheOldValue(text: String) {
    let left = leave(text)
    #expect(left.draft == nil)
    #expect(left.minutes == nil)
  }

  @Test(arguments: [
    ("0", "Enter 1 to 120 minutes."), ("121", "Enter 1 to 120 minutes."),
    ("30", "Another shortcut already uses 30 minutes."),
  ])
  func wrongMinutesStayWithTheirReason(text: String, reason: String) {
    let left = leave(text)
    #expect(left.minutes == nil)
    #expect(left.draft?.text == text)
    #expect(left.draft?.issue(typing: false, stored: [5, 15, 30]) == reason)
    #expect(left.draft?.issue(typing: true, stored: [5, 15, 30]) == (text == "121" ? reason : nil))
  }
}
