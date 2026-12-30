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

  /// Around the readings, with room above and below.
  static func line(_ values: [Double]) -> Self {
    let low = values.min() ?? 0
    let high = values.max() ?? 0
    var bottom = 0.0
    let step = first([1, 2, 3, 5], from: 0.1) { step in
      let units = low / step
      bottom = (units.rounded(.down) - (units - units.rounded(.down) < 0.001 ? 1 : 0)) * step
      return bottom + 2 * step > high + step * 0.001
    }
    return Self(bottom: bottom, middle: bottom + step, top: bottom + 2 * step)
  }

  /// Around readings and the growth curves. Finer steps than `line`, as curves fill the plot.
  static func fitted(_ values: [Double]) -> Self {
    let low = values.min() ?? 0
    let high = values.max() ?? 0
    var bottom = 0.0
    var unit = 0.1
    let step = first([1, 1.5, 2, 2.5, 3, 4, 5], from: unit) { step in
      while step > unit * 5.001 { unit *= 10 }
      let grid = unit / 2
      bottom = max(0, ((low - step * 0.05) / grid).rounded(.down) * grid)
      return bottom + 2 * step > high + step * 0.05
    }
    return Self(bottom: bottom, middle: bottom + step, top: bottom + 2 * step)
  }

  /// Around readings in pounds: 4 oz apart, then 8 oz, then whole pounds.
  static func pounds(_ values: [Double]) -> Self {
    let low = values.min() ?? 0
    let high = values.max() ?? 0
    var middle = 0.0
    func fits(_ step: Double) -> Bool {
      // Centered on the readings: lines fall on half steps, or on whole pounds.
      let grid = step < 1 ? step / 2 : 1
      middle = max(step, ((low + high) / 2 / grid).rounded() * grid)
      let room = step * 0.001
      return middle + step > high + room && (middle == step || middle - step < low - room)
    }
    let step =
      [0.25, 0.5].first(where: fits) ?? first([1, 2, 3, 4, 5, 6, 8], from: 1, where: fits)
    return Self(bottom: middle - step, middle: middle, top: middle + step)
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
