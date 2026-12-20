// Prints the text lines of a PNG, top to bottom (Vision OCR).
// capture-feed-timer.sh builds this for the simulator and runs it there with `simctl spawn`: SpringBoard exposes no
// accessibility tree for a Lock Screen Live Activity, and Vision on the macOS CI host fails (run 50548936390:
// nilError on every call) while the simulator's Vision reads the Island.
import Foundation
import ImageIO
import Vision

guard CommandLine.arguments.count == 2,
  let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, nil),
  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
else {
  FileHandle.standardError.write(Data("usage: ocr-lines <png>\n".utf8))
  exit(2)
}
let request = VNRecognizeTextRequest()
request.usesLanguageCorrection = false
do {
  try VNImageRequestHandler(cgImage: image).perform([request])
} catch {
  FileHandle.standardError.write(Data("ocr-lines: \(error)\n".utf8))
  exit(3)
}
for line in (request.results ?? []).sorted(by: { $0.boundingBox.midY > $1.boundingBox.midY }) {
  if let text = line.topCandidates(1).first?.string { print(text) }
}
