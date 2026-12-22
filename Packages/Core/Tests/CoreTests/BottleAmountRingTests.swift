import Testing

@testable import Core

struct BottleAmountRingTests {
  @Test(
    arguments: [
      (nil, [60, 90, 120]),
      (120, [90, 120, 150]),
      (95, [65, 95, 125]),
      (0, [60, 90, 120]),
      (Double.infinity, [60, 90, 120]),
      (Double.nan, [60, 90, 120]),
      (0.001, [nil, 30, 60]),
      (490, [460, 490, 500]),
      (Double.greatestFiniteMagnitude, [470, 500, nil]),
    ] as [(Double?, [Double?])])
  func metric(last: Double?, expected: [Double?]) {
    let ring = BottleAmountRing(
      last: last.map { Volume(value: $0, unit: .milliliters) }, unit: .milliliters, maximum: 500)
    #expect(ring.values == expected)
    #expect(ring.lastUsed == (last == expected[1] ? last : nil))
  }

  @Test(
    arguments: [
      (nil, [2.5, 3, 3.5]),
      (0.1, [nil, 0.5, 1]),
      (3.3, [2.8, 3.3, 3.8]),
      (16, [15.5, 16, nil]),
    ] as [(Double?, [Double?])])
  func imperial(last: Double?, expected: [Double?]) {
    let ring = BottleAmountRing(
      last: last.map { Volume(value: $0, unit: .fluidOunces) }, unit: .fluidOunces, maximum: 16)
    #expect(ring.values == expected)
    #expect(ring.lastUsed == (last == expected[1] ? last : nil))
  }

  @Test func convertsBeforeRoundingOrApplyingBounds() {
    let ring = BottleAmountRing(
      last: Volume(value: 120, unit: .milliliters), unit: .fluidOunces, maximum: 16)
    #expect(ring.values == [3.6, 4.1, 4.6])
    #expect(ring.lastUsed == nil)
    let huge = BottleAmountRing(
      last: Volume(value: .greatestFiniteMagnitude, unit: .fluidOunces),
      unit: .milliliters, maximum: 500)
    #expect(huge.values == [60, 90, 120])
  }

  @Test func customAmountsUseExactValuesInAscendingOrder() {
    let ring = BottleAmountRing(
      last: Volume(value: 4, unit: .fluidOunces), unit: .fluidOunces, maximum: 16,
      stored: "5,2.5,4")
    #expect(ring.values == [2.5, 4, 5])
    #expect(ring.lastUsed == 4)
  }

  @Test(arguments: [
    "", "2,3", "0,2,3", "5,5,6", "2,3,17", "nan,2,3", "2,3,inf", "1,2,3,4", "1.25,2,3",
  ])
  func invalidCustomAmountsUseHistory(stored: String) {
    let ring = BottleAmountRing(
      last: Volume(value: 4, unit: .fluidOunces), unit: .fluidOunces, maximum: 16,
      stored: stored)
    #expect(ring.values == [3.5, 4, 4.5])
  }
}
