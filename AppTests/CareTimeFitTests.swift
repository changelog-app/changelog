import Core
import SwiftUI
import Testing
import UIKit

@MainActor
struct CareTimeFitTests {
  nonisolated private static let long = ["12h 59m", "12h"]
  nonisolated private static let pair = ["2h 21m", "2h"]

  struct Case: Sendable {
    let forms: [String]
    let size, room: CGFloat
    let value: String
    var points: CGFloat?
  }

  /// Text room in each half: Small 42 pt, Lock Screen 37 pt at 124 and 55 pt at 160, Medium 109, Large 101.
  @Test(arguments: [
    Case(forms: long, size: 17, room: 42, value: "12h"),
    Case(forms: pair, size: 17, room: 42, value: "2h 21m", points: 17 * 0.78),
    Case(forms: ["45m"], size: 17, room: 42, value: "45m"),
    Case(forms: long, size: 19, room: 37, value: "12h"),
    Case(forms: long, size: 19, room: 55, value: "12h 59m", points: 19 * 0.78),
    Case(forms: long, size: 23, room: 55, value: "12h"),
    Case(forms: long, size: 24, room: 109, value: "12h 59m"),
    Case(forms: long, size: 26, room: 101, value: "12h 59m"),
  ])
  func picksOneOfThreeLayouts(_ test: Case) {
    let fit = CareTimeFit(test.forms, size: test.size, room: test.room)
    #expect(fit.value == test.value && fit.points == test.points ?? test.size, "\(fit)")
    #expect(CareTimeFit.width(fit.value, fit.points) <= test.room)
  }

  @Test func suffixGoesBeforeDigitsShrink() {
    let ago = CareTimeFit.width("ago", 13, .medium)
    let short = CareTimeFit(["45m"], size: 26, room: 101, suffixWidth: ago)
    #expect(short.showsSuffix && short.points == 26)
    let long = CareTimeFit(Self.long, size: 26, room: 101, suffixWidth: ago)
    #expect(!long.showsSuffix && long.value == "12h 59m" && long.points == 26)
  }

  /// A width that is too small would let SwiftUI shrink the text; too large would drop minutes early.
  @Test(
    arguments: ["12h 59m", "2h 21m", "12h", "45m", "0m"],
    [13.26, 14.82, 19, 23, 26, 31] as [CGFloat])
  func measuredWidthMatchesWhatSwiftUIDraws(value: String, points: CGFloat) {
    let drawn = UIHostingController(rootView: CareTimeValue.text(value, points).monospacedDigit())
      .sizeThatFits(in: CGSize(width: 1_000, height: 100)).width
    #expect(abs(drawn - CareTimeFit.width(value, points)) <= 0.5)
  }
}
