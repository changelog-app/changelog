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
    let nursing = TimerReading.card("Nursing", in: lines)
    let pump = TimerReading.card("Pumping", in: lines)
    // A miss names what Vision read; the capture script shows it with the miss frame.
    let miss = Data(("Read: " + lines.map(\.text).joined(separator: " | ") + "\n").utf8)
    guard TimerReading.valid(nursing, nursing: true) else {
      FileHandle.standardError.write(miss)
      exit(1)
    }
    if pump.isEmpty, lines.filter({ $0.text.contains("Stop") }).count == 1 {
      print("nursing-only")
      return
    }
    guard TimerReading.valid(pump, nursing: false),
      let stop = pump.first(where: { $0.text.contains("Stop") })?.center
    else {
      FileHandle.standardError.write(miss)
      exit(1)
    }
    // Pinned iPhone 17 screenshots are @3x; idb taps use points.
    print(Int(stop.x * CGFloat(image.width) / 3), Int(stop.y * CGFloat(image.height) / 3))
  }
}
