// SpringBoard exposes no Lock Screen card tree. Run Vision in the simulator, not on
// the macOS host where it fails (run 50548936390).
import Foundation
import ImageIO

@main
enum LockProof {
  static func main() throws {
    guard CommandLine.arguments.count == 2,
      let source = CGImageSourceCreateWithURL(
        URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { exit(2) }
    let lines = try TimerReading.read(image, island: false)
    // iOS asks once, "Allow Live Activities from Changelog?", and stacks the cards until then. Run 51533126638:
    // the accessibility tree had no Allow button, so tap it by its text.
    let prompt = lines.contains { $0.text.contains("Allow Live Activities") }
    if prompt, let allow = lines.first(where: { $0.text == "Allow" })?.center {
      print("allow", Int(allow.x * CGFloat(image.width) / 3), Int(allow.y * CGFloat(image.height) / 3))
      return
    }
    let nursing = TimerReading.card("Nursing", in: lines)
    let pump = TimerReading.card("Pumping", in: lines)
    // A miss names what Vision read; the capture script shows it with the miss frame.
    let miss = Data(("Read: " + lines.map(\.measured).joined(separator: " | ") + "\n").utf8)
    // The tour starts on the left and switches before the phone locks.
    guard TimerReading.valid(nursing, nursing: true, side: "right"),
      TimerReading.styled(nursing, nursing: true) else {
      FileHandle.standardError.write(miss)
      exit(1)
    }
    if pump.isEmpty, lines.filter({ $0.text.contains("Stop") }).count == 1 {
      print("nursing-only")
      // iOS may stack one app's cards: the edge of the one behind shows just below Nursing's buttons.
      if let stop = nursing.first(where: { $0.text.contains("Stop") })?.center {
        print("below", Int(image.width) / 6, Int(stop.y * CGFloat(image.height) / 3) + 42)
      }
      return
    }
    guard TimerReading.valid(pump, nursing: false), TimerReading.styled(pump, nursing: false),
      let stop = pump.first(where: { $0.text.contains("Stop") })?.center
    else {
      FileHandle.standardError.write(miss)
      exit(1)
    }
    // Pinned iPhone 17 screenshots are @3x; idb taps use points.
    print(Int(stop.x * CGFloat(image.width) / 3), Int(stop.y * CGFloat(image.height) / 3))
  }
}
