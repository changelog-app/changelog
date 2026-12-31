import SwiftUI

/// An outline from the design's SVG files, scaled to the frame. Knows the absolute commands they use.
struct SVGShape: Shape {
  let path: String
  var box: CGFloat

  init(_ path: String, box: CGFloat) {
    self.path = path
    self.box = box
  }

  func path(in rect: CGRect) -> Path {
    Self.parse(path).applying(
      CGAffineTransform(translationX: rect.minX, y: rect.minY)
        .scaledBy(x: rect.width / box, y: rect.height / box))
  }

  static func parse(_ text: String) -> Path {
    var result = Path()
    let scanner = Scanner(string: text)
    scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,\n")
    var last = CGPoint.zero
    var command: Character = "M"
    func number() -> CGFloat { CGFloat(scanner.scanDouble() ?? 0) }
    func point() -> CGPoint {
      let across = number()
      return CGPoint(x: across, y: number())
    }
    while !scanner.isAtEnd {
      let start = scanner.currentIndex
      if let letter = scanner.scanCharacter(), letter.isLetter {
        command = letter
      } else {
        // Another pair for the same command. After Z there is none.
        guard command != "Z" else { return result }
        scanner.currentIndex = start
      }
      switch command {
      case "M":
        last = point()
        result.move(to: last)
        command = "L"
      case "L", "H", "V":
        last =
          command == "L"
          ? point()
          : command == "H"
            ? CGPoint(x: number(), y: last.y) : CGPoint(x: last.x, y: number())
        result.addLine(to: last)
      case "Q":
        let control = point()
        last = point()
        result.addQuadCurve(to: last, control: control)
      case "C":
        let (first, second) = (point(), point())
        last = point()
        result.addCurve(to: last, control1: first, control2: second)
      case "Z": result.closeSubpath()
      default: return result
      }
    }
    return result
  }
}

struct LighthouseArt: View {
  enum Light: Equatable { case bottle, diaper, rest, still }

  let light: Light
  /// How far the highlight went around the lit outline.
  var travel: CGFloat = 0.3

  static let bottle =
    "M504 156 L504 138.5 " + finial + "L520 156 Q597.2 164.3 605.7 230.2 H588.7 V325.4 H639.4 "
    + "Q654 325.4 654 340 V359.6 Q654 374.2 639.4 374.2 H603.5 L665.4 881.7 Q668.2 908.5 637 908.5 "
    + "H387 Q355.8 908.5 358.6 881.7 L420.5 374.2 H384.6 Q370 374.2 370 359.6 V340 "
    + "Q370 325.4 384.6 325.4 H435.3 V230.2 H418.3 Q426.8 164.3 504 156 Z M380 707 H423"
  /// The knob's circle, open at the bottom.
  private static let finial =
    "C495.7 135.3 490 127.3 490 118 C490 105.8 499.8 96 512 96 "
    + "C524.2 96 534 105.8 534 118 C534 127.3 528.3 135.3 520 138.5 "
  static let diaper =
    "M409.5 464.4 H614.5 L628 574.2 H625.6 C600 584 580.2 618.2 574.5 652.3 "
    + "Q568.8 686.5 512 686.5 Q455.2 686.5 449.5 652.3 C443.8 618.2 424 584 398.4 574.2 H396 Z "
    + "M406.2 491.2 H617.8"
  private static let tower =
    "M421.1 369.3 H602.9 L665.4 881.7 Q668.2 908.5 637 908.5 H387 Q355.8 908.5 358.6 881.7 Z"
  private static let daymark =
    "M211 464.4 H813 V574.2 H625.6 C600 584 580.2 618.2 574.5 652.3 Q568.8 686.5 512 686.5 "
    + "Q455.2 686.5 449.5 652.3 C443.8 618.2 424 584 398.4 574.2 H211 Z"
  private static let ledge =
    "M324.6 908.5 H699.4 Q744.9 908.5 744.9 925.6 Q744.9 937.8 722.2 937.8 H301.8 "
    + "Q279.1 937.8 279.1 925.6 Q279.1 908.5 324.6 908.5 Z"
  private static let openings =
    "M489.3 762.1 V728 Q489.3 708.4 512 708.4 Q534.7 708.4 534.7 728 V762.1 Z "
    + "M480.8 908.5 V871.9 Q480.8 850 512 850 Q543.2 850 543.2 871.9 V908.5 Z "
    + "M418.3 230.2 Q426.8 164.3 512 154.6 Q597.2 164.3 605.7 230.2 Z"
  private typealias Tone = Pebble.Lighthouse

  var body: some View {
    GeometryReader { geometry in
      let unit = geometry.size.width / 1024
      ZStack(alignment: .topLeading) {
        building(unit)
        outline(Self.bottle, lit: light == .bottle, unit: unit)
        outline(Self.diaper, lit: light == .diaper, unit: unit)
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .accessibilityHidden(true)
  }

  @ViewBuilder private func building(_ unit: CGFloat) -> some View {
    shape("M432.5 244.8 L20 124.8 V430.7 L432.5 310.7 Z")
      .fill(
        LinearGradient(
          colors: [Tone.beam.opacity(0), Tone.beam.opacity(0.18)],
          startPoint: UnitPoint(x: 0.02, y: 0), endPoint: UnitPoint(x: 0.42, y: 0)))
    shape("M591.5 244.8 L1004 124.8 V430.7 L591.5 310.7 Z")
      .fill(
        LinearGradient(
          colors: [Tone.beam.opacity(0.18), Tone.beam.opacity(0)],
          startPoint: UnitPoint(x: 0.58, y: 0), endPoint: UnitPoint(x: 0.98, y: 0)))
    shape(Self.ledge).fill(Tone.ledge)
    shape(Self.tower)
      .fill(
        LinearGradient(
          colors: Tone.tower, startPoint: UnitPoint(x: 0.35, y: 0),
          endPoint: UnitPoint(x: 0.65, y: 0)))
    ZStack(alignment: .topLeading) {
      shape(Self.daymark)
        .fill(
          LinearGradient(
            colors: Tone.daymark, startPoint: UnitPoint(x: 0, y: 0.45),
            endPoint: UnitPoint(x: 0, y: 0.67)))
      shape("M200 464.4 H824 V491.2 H200 Z").fill(Tone.waistband)
    }
    .clipShape(shape(Self.tower))
    shape(Self.openings).fill(Tone.clay)
    Circle().fill(Tone.clay).frame(width: 44 * unit, height: 44 * unit)
      .offset(x: 490 * unit, y: 96 * unit)
    RoundedRectangle(cornerRadius: 14.6 * unit)
      .fill(LinearGradient(colors: Tone.daymark, startPoint: .top, endPoint: .bottom))
      .frame(width: 284 * unit, height: 48.8 * unit)
      .offset(x: 370 * unit, y: 325.4 * unit)
    RoundedRectangle(cornerRadius: 9.8 * unit)
      .fill(LinearGradient(colors: Tone.lamp, startPoint: .top, endPoint: .bottom))
      .frame(width: 153.4 * unit, height: 97.6 * unit)
      .offset(x: 435.3 * unit, y: 230.2 * unit)
  }

  private func outline(_ path: String, lit: Bool, unit: CGFloat) -> some View {
    let style = StrokeStyle(
      lineWidth: Pebble.FirstRun.artStroke * unit, lineCap: .round, lineJoin: .round)
    return ZStack {
      if lit {
        shape(path).stroke(Tone.glow, style: style).blur(radius: 6)
        shape(path).stroke(Tone.glow, style: style).blur(radius: 2)
      }
      shape(path).stroke(
        lit
          ? AnyShapeStyle(
            LinearGradient(gradient: Tone.lit, startPoint: .topTrailing, endPoint: .bottomLeading))
          : AnyShapeStyle(Tone.outline), style: style
      )
      if lit {
        shape(path).trim(from: max(0, travel - 0.12), to: travel)
          .stroke(Color.white.opacity(0.7), style: style)
          .blur(radius: 1)
      }
    }
    .opacity(opacity(lit: lit))
  }

  private func opacity(lit: Bool) -> Double {
    switch light {
    case .rest: 0
    case .still: Tone.stillOpacity
    case .bottle, .diaper: lit ? 1 : Tone.unlitOpacity
    }
  }

  private func shape(_ path: String) -> SVGShape { SVGShape(path, box: 1024) }
}

/// Lights the bottle, then the diaper, once.
struct LighthouseShow: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var light = LighthouseArt.Light.rest
  @State private var travel: CGFloat = 0

  var body: some View {
    LighthouseArt(light: reduceMotion ? .still : light, travel: travel)
      .task {
        guard !reduceMotion else { return }
        for next in [LighthouseArt.Light.bottle, .diaper] {
          travel = 0
          withAnimation(.easeInOut(duration: 0.5)) { light = next }
          withAnimation(.linear(duration: 2.4)) { travel = 1.12 }
          do { try await Task.sleep(for: .seconds(2.6)) } catch { return }
        }
        withAnimation(.easeInOut(duration: 0.8)) { light = .rest }
      }
  }
}
