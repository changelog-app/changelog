import Core
import SwiftUI
import Testing
import UIKit
import WidgetKit

@MainActor
struct CareTimeFitTests {
  nonisolated private static let long = ["12h 59m", "12h"]
  nonisolated private static let pair = ["2h 21m", "2h"]
  nonisolated private static let widest = ["8h 58m", "8h"]

  struct Case: Sendable {
    let forms: [String]
    let family: WidgetFamily
    let scaled: CGFloat
    let width: CGFloat
    let value: String
    var smallest: CGFloat = 13
  }

  /// Content widths on a 402 pt iPhone, which gives the Lock Screen 148. Its mockup has 160.
  @Test(arguments: [
    Case(forms: long, family: .systemSmall, scaled: 17, width: 128, value: "12h"),
    Case(forms: pair, family: .systemSmall, scaled: 17, width: 128, value: "2h 21m"),
    Case(forms: long, family: .systemMedium, scaled: 24, width: 313, value: "12h 59m"),
    Case(forms: long, family: .systemLarge, scaled: 26, width: 313, value: "12h 59m"),
    Case(forms: long, family: .accessoryRectangular, scaled: 19, width: 160, value: "12h 59m"),
    Case(forms: long, family: .accessoryRectangular, scaled: 19, width: 147, value: "12h"),
    Case(forms: long, family: .accessoryRectangular, scaled: 23, width: 160, value: "12h"),
    // #570: digits stay at 15 pt or more on the Lock Screen, xxLarge too.
    Case(
      forms: widest, family: .accessoryRectangular, scaled: 19, width: 140, value: "8h 58m",
      smallest: 15),
    Case(
      forms: widest, family: .accessoryRectangular, scaled: 23, width: 140, value: "8h 58m",
      smallest: 15),
    // #626: at xxLarge, Small's minutes and whole hours grow. A time with both stays as it is.
    Case(forms: ["45m"], family: .systemSmall, scaled: 20, width: 128, value: "45m", smallest: 20),
    Case(forms: long, family: .systemSmall, scaled: 20, width: 128, value: "12h", smallest: 20),
    Case(forms: pair, family: .systemSmall, scaled: 20, width: 128, value: "2h 21m"),
  ])
  func picksTheLargestSizeThatFits(_ test: Case) throws {
    let sizes = CareTimeFit.sizes(
      test.family, scaled: test.scaled, keepsMinutes: test.forms != Self.long)
    let room = CareTimesSlot(test.family).room(test.width)
    let fit = CareTimeFit(test.forms, sizes: sizes, room: room)
    #expect(fit.value == test.value && fit.points >= test.smallest, "\(fit)")
    #expect(CareTimeFit.width(fit.value, fit.points) <= room)
    let index = try #require(sizes.firstIndex(of: fit.points))
    #expect(index == 0 || CareTimeFit.width(fit.value, sizes[index - 1]) > room)
  }

  @Test func readsEveryPhone() { #expect(WidgetSizes.phones.count >= 10) }

  /// Under ten hours the minutes show on every iPhone, in every family, at default text and at the xxLarge cap.
  @Test(arguments: WidgetSizes.phones, [false, true])
  func minutesShowOnEveryPhone(phone: WidgetPhone, boldText: Bool) {
    let hero = Pebble.Widget.hero
    let small = (WidgetFamily.systemSmall, hero.small, phone.small)
    let medium = (WidgetFamily.systemMedium, hero.medium, phone.medium)
    let large = (WidgetFamily.systemLarge, hero.large, phone.large)
    let lock = (WidgetFamily.accessoryRectangular, CGFloat(19), phone.rectangular)
    for (family, base, face) in [small, medium, large, lock] {
      let metrics = UIFontMetrics(forTextStyle: family == .accessoryRectangular ? .title3 : .title2)
      for text in [UIContentSizeCategory.large, .extraExtraLarge] {
        let scaled = metrics.scaledValue(
          for: base, compatibleWith: UITraitCollection(preferredContentSizeCategory: text))
        let room = CareTimesSlot(family).room(face.content[0])
        let fit = CareTimeFit(
          Self.widest, sizes: CareTimeFit.sizes(family, scaled: scaled, keepsMinutes: true),
          room: room, boldText: boldText)
        #expect(fit.value == "8h 58m", "\(family), \(text.rawValue), \(room) pt")
      }
    }
  }

  @Test func suffixGoesBeforeDigitsShrink() {
    let ago = CareTimeFit.width("ago", 13, .medium)
    let short = CareTimeFit(["45m"], sizes: [26, 26 * 0.78], room: 101, suffixWidth: ago)
    #expect(short.showsSuffix && short.points == 26)
    let long = CareTimeFit(Self.long, sizes: [26, 26 * 0.78], room: 101, suffixWidth: ago)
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
}
