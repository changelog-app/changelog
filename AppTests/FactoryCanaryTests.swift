import Testing

/// Weekly iOS factory canary (#84 receipt, coordinator 2026-12-19): each canary replaces only this date.
enum FactoryCanary {
  static let day = "2026-12-16"
}

struct FactoryCanaryTests {
  @Test func dayIsAnISODate() {
    let parts = FactoryCanary.day.split(separator: "-")
    #expect(parts.map(\.count) == [4, 2, 2])
    #expect(parts.allSatisfy { $0.allSatisfy(\.isNumber) })
  }
}
