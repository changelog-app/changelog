import Vision
import XCTest

@MainActor
func pressAndDragRadial(
  _ button: XCUIElement, in app: XCUIApplication, radius: CGFloat, degrees: CGFloat,
  scale: CGFloat = 1, touchX: CGFloat? = nil
) {
  // Aim from an inset touch-down point so a docked half-row can open vertically.
  let screen = app.frame
  let frame = button.frame
  let originX = touchX ?? min(max(screen.midX, frame.minX + 24), frame.maxX - 24)
  let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
    CGVector(dx: originX - screen.minX, dy: frame.midY - screen.minY))
  let angle = degrees * .pi / 180
  let direction: CGFloat = frame.midY < screen.midY ? 1 : -1
  let offset = CGVector(
    dx: radius * scale * sin(angle), dy: radius * scale * cos(angle) * direction)
  start.press(forDuration: 0.5, thenDragTo: start.withOffset(offset))
}

@MainActor
func renderedRadialLabel(in button: XCUIElement, title: String) throws -> (String, CGRect) {
  let frame = button.frame
  let request = VNRecognizeTextRequest()
  request.usesLanguageCorrection = false
  let screenshot = try XCTUnwrap(button.screenshot().image.cgImage)
  try VNImageRequestHandler(cgImage: screenshot).perform([request])
  let expectedWords = Set(title.split(separator: " "))
  let lines = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
  var words: [Substring] = []
  var bounds = CGRect.null
  for line in lines {
    guard let candidate = line.topCandidates(1).first else { continue }
    for word in candidate.string.split(whereSeparator: { !$0.isLetter }) {
      guard expectedWords.contains(word),
        let box = try candidate.boundingBox(for: word.startIndex..<word.endIndex)?.boundingBox
      else { continue }
      words.append(word)
      bounds = bounds.union(
        CGRect(
          x: frame.minX + box.minX * frame.width,
          y: frame.minY + (1 - box.maxY) * frame.height,
          width: box.width * frame.width, height: box.height * frame.height))
    }
  }
  return (words.joined(separator: " "), bounds)
}
