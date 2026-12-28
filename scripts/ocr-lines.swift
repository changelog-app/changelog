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
    // iOS asks once, "Allow Live Activities from Changelog?". Run 51533126638:
    // the accessibility tree had no Allow button, so tap it by its text.
    let prompt = lines.contains { $0.text.contains("Allow Live Activities") }
    if prompt, let allow = lines.first(where: { $0.text == "Allow" })?.center {
      print("allow", Int(allow.x * CGFloat(image.width) / 3), Int(allow.y * CGFloat(image.height) / 3))
      return
    }
    // Nothing to stop: the card left. A dark screen reads no lines at all.
    if !lines.isEmpty, !lines.contains(where: { $0.text.contains("Stop") }) {
      print("stopped")
      return
    }
    let nursing = TimerReading.card(in: lines)
    // The tour starts on the left and switches before the phone locks.
    guard TimerReading.valid(nursing, side: "right"), TimerReading.styled(nursing),
      let stop = nursing.first(where: { $0.text.contains("Stop") })?.center
    else {
      // A miss names what Vision read; the capture script shows it with the miss frame.
      let read = lines.map(\.measured).joined(separator: " | ")
      FileHandle.standardError.write(Data("Read: \(read)\n".utf8))
      exit(1)
    }
    // Pinned iPhone 17 screenshots are @3x; idb taps use points.
    print(Int(stop.x * CGFloat(image.width) / 3), Int(stop.y * CGFloat(image.height) / 3))
  }
}
