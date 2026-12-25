import Core
import SwiftUI
import Testing
import UIKit

@MainActor
struct CareTimeFitTests {
  nonisolated private static let long = ["12h 59m", "12h"]
  nonisolated private static let pair = ["2h 21m", "2h"]
  nonisolated private static let widest = ["8h 58m", "8h"]

  /// Home: full size and one smaller. Lock Screen: every half point from full size down.
  nonisolated private static func home(_ size: CGFloat) -> [CGFloat] { [size, size * 0.78] }
  nonisolated private static func lock(_ size: CGFloat, to smallest: CGFloat = 19) -> [CGFloat] {
    Array(stride(from: size, through: smallest * 0.78, by: -0.5))
  }

  struct Case: Sendable {
    let forms: [String]
    let sizes: [CGFloat]
    let room: CGFloat
    let value: String
  }

  /// Text room in each half: Small 42 pt, Medium 109, Large 101. Lock Screen: half its width less 22 pt.
  @Test(arguments: [
    Case(forms: long, sizes: home(17), room: 42, value: "12h"),
    Case(forms: pair, sizes: home(17), room: 42, value: "2h 21m"),
    Case(forms: long, sizes: home(24), room: 109, value: "12h 59m"),
    Case(forms: long, sizes: home(26), room: 101, value: "12h 59m"),
    // Under ten hours the minutes stay at 147 and 140 pt, default and xxLarge.
    Case(forms: widest, sizes: lock(19), room: 147 / 2 - 22, value: "8h 58m"),
    Case(forms: widest, sizes: lock(19), room: 140 / 2 - 22, value: "8h 58m"),
    Case(forms: widest, sizes: lock(23), room: 147 / 2 - 22, value: "8h 58m"),
    Case(forms: widest, sizes: lock(23), room: 140 / 2 - 22, value: "8h 58m"),
    Case(forms: long, sizes: lock(19), room: 160 / 2 - 22, value: "12h 59m"),
    Case(forms: long, sizes: lock(19), room: 147 / 2 - 22, value: "12h"),
    Case(forms: long, sizes: lock(23, to: 23), room: 160 / 2 - 22, value: "12h"),
  ])
  func picksTheLargestSizeThatFits(_ test: Case) throws {
    let fit = CareTimeFit(test.forms, sizes: test.sizes, room: test.room)
    #expect(fit.value == test.value && fit.points >= 13, "\(fit)")
    #expect(CareTimeFit.width(fit.value, fit.points) <= test.room)
    let index = try #require(test.sizes.firstIndex(of: fit.points))
    #expect(index == 0 || CareTimeFit.width(fit.value, test.sizes[index - 1]) > test.room)
  }

  @Test func suffixGoesBeforeDigitsShrink() {
    let ago = CareTimeFit.width("ago", 13, .medium)
    let short = CareTimeFit(["45m"], sizes: Self.home(26), room: 101, suffixWidth: ago)
    #expect(short.showsSuffix && short.points == 26)
    let long = CareTimeFit(Self.long, sizes: Self.home(26), room: 101, suffixWidth: ago)
    #expect(!long.showsSuffix && long.value == "12h 59m" && long.points == 26)
  }

  /// A width that is too small would let SwiftUI shrink the text; too large would drop minutes early.
  @Test(
    arguments: ["12h 59m", "2h 21m", "12h", "45m", "0m"],
    [13.26, 14.82, 19, 23, 26, 31] as [CGFloat])
  func measuredWidthMatchesWhatSwiftUIDraws(value: String, points: CGFloat) {
    for boldText in [false, true] {
      let text = CareTimeValue.text(value, points).monospacedDigit()
        .environment(\.legibilityWeight, boldText ? .bold : .regular)
      let drawn = UIHostingController(rootView: text)
        .sizeThatFits(in: CGSize(width: 1_000, height: 100)).width
      #expect(
        abs(drawn - CareTimeFit.width(value, points, boldText: boldText)) <= 0.5, "\(boldText)")
    }
  }

  @Test func boldTextKeepsLockScreenMinutes() {
    for width in [140, 147] as [CGFloat] {
      for size in [19, 23] as [CGFloat] {
        let fit = CareTimeFit(
          Self.widest, sizes: Self.lock(size), room: width / 2 - 22, boldText: true)
        #expect(fit.value == "8h 58m", "\(width) pt, \(size) pt digits")
      }
    }
  }
}
