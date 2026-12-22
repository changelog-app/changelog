import Testing
import WidgetKit

struct CareWidgetPrivacyTests {
  @Test func rectangularTimesStayVisible() {
    #expect(!CareWidgetPrivacy.redacts(.accessoryRectangular))
  }

  @Test func homeAndStandByStaySensitive() {
    for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge] {
      #expect(CareWidgetPrivacy.redacts(family))
    }
  }
}
