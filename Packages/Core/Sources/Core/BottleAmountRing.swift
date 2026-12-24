public struct BottleAmountRing: Sendable {
  public let values: [Double?]
  public let lastUsed: Double?
  public let minimum: Double
  public let maximum: Double

  public init(last: Volume?, unit: VolumeUnit, maximum: Int, stored: String = "") {
    let metric = unit == .milliliters
    let scale = metric ? 1.0 : 10.0
    let step = metric ? 30.0 : 5.0
    let upper = max(Double(maximum), step / scale)
    let previous = last?.value(in: unit)
    self.maximum = upper

    if let custom = Self.customValues(stored, unit: unit, maximum: maximum) {
      minimum = 0
      values = custom.map(Optional.some)
      lastUsed = previous.flatMap { custom.contains($0) ? $0 : nil }
      return
    }

    let lower = step / scale
    minimum = lower
    let usable = previous.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    let raw = usable ?? (metric ? 90 : 3)
    let middle = (min(max(raw, lower), upper) * scale).rounded()
    let less = max(step, middle - step)
    let more = min(upper * scale, middle + step)
    let amount = middle / scale
    values = [
      less == middle ? nil : less / scale,
      amount,
      more == middle ? nil : more / scale,
    ]
    lastUsed = usable == amount ? amount : nil
  }

  public static func customValues(_ stored: String, unit: VolumeUnit, maximum: Int) -> [Double]? {
    let fields = stored.split(separator: ",", omittingEmptySubsequences: false)
    guard fields.count == 3 else { return nil }
    return customValues(fields.compactMap { Double($0) }, unit: unit, maximum: maximum)
  }

  public static func customValues(
    _ amounts: [Double], unit: VolumeUnit, maximum: Int
  ) -> [Double]? {
    let scale = unit == .milliliters ? 1.0 : 10.0
    let values = Set(amounts)
    guard amounts.count == 3, values.count == 3,
      values.allSatisfy({ $0 > 0 && $0 <= Double(maximum) && $0 == ($0 * scale).rounded() / scale })
    else { return nil }
    return values.sorted()
  }
}
