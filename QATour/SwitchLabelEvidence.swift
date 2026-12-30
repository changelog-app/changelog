import UIKit
import Vision
import XCTest

@MainActor
func assertSwitchLabelReads(
  _ button: XCUIElement, expected: String, context: String = "",
  file: StaticString = #filePath, line: UInt = #line
) throws {
  // XCUI reports the full accessibility label even when the visible text is clipped.
  let image = try XCTUnwrap(button.screenshot().image.cgImage, file: file, line: line)
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.usesLanguageCorrection = false
  try VNImageRequestHandler(cgImage: image).perform([request])
  let lines = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
    .compactMap { $0.topCandidates(1).first?.string }
  // Vision may read the leading arrow as text, either on its own or before "Switch".
  let labelLines = lines.drop(while: { !$0.contains("Switch") })
  let text = labelLines.joined(separator: " ").split(whereSeparator: \.isWhitespace)
    .joined(separator: " ")
  guard let start = text.range(of: "Switch")?.lowerBound else {
    return XCTFail("Missing rendered label: \(lines) \(context)", file: file, line: line)
  }
  XCTAssertLessThanOrEqual(labelLines.count, 2, context, file: file, line: line)
  XCTAssertEqual(String(text[start...]), expected, context, file: file, line: line)
}
