/// Bottom, middle and top line of the plot.
struct TrendsScale: Equatable {
  let bottom: Double
  let middle: Double
  let top: Double

  /// From zero. `whole` keeps the middle line on a whole number.
  static func columns(_ highest: Double, whole: Bool = false) -> Self {
    let steps = whole ? [2.0, 4, 6, 8, 10, 20] : [1.0, 2, 3, 4, 5, 6, 8, 10]
    let top = first(steps, from: whole ? 1 : 0.1) { $0 >= highest }
    return Self(bottom: 0, middle: top / 2, top: top)
  }

  var labels: [Double] { [top, middle, bottom] }

  private static func first(
    _ steps: [Double], from unit: Double, where fits: (Double) -> Bool
  ) -> Double {
    var unit = unit
    while unit < 1e300 {
      if let step = steps.first(where: { fits($0 * unit) }) { return step * unit }
      unit *= 10
    }
    return unit
  }
}
