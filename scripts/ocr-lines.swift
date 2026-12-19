// Prints the text lines of a PNG, top to bottom (Vision OCR on the macOS host).
// capture-feed-timer.sh: SpringBoard exposes no accessibility tree for a Lock Screen Live Activity.
import AppKit
import Vision

guard CommandLine.arguments.count == 2,
  let image = NSImage(contentsOfFile: CommandLine.arguments[1])?
    .cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
  FileHandle.standardError.write(Data("usage: ocr-lines <png>\n".utf8))
  exit(2)
}
let request = VNRecognizeTextRequest()
request.usesLanguageCorrection = false
try VNImageRequestHandler(cgImage: image).perform([request])
for line in (request.results ?? []).sorted(by: { $0.boundingBox.midY > $1.boundingBox.midY }) {
  if let text = line.topCandidates(1).first?.string { print(text) }
}
