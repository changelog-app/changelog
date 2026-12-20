import Testing
import WidgetKit

struct CareWidgetPrivacyTests {
  @Test func accessoryTimesStayVisible() {
    for family: WidgetFamily in [.accessoryCircular, .accessoryRectangular, .accessoryInline] {
      #expect(!CareWidgetPrivacy.redacts(family))
    }
  }

  @Test func homeAndStandByStaySensitive() {
    for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge] {
      #expect(CareWidgetPrivacy.redacts(family))
    }
  }
}
