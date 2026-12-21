import XCTest

@MainActor
func pressAndDragRadial(
  _ button: XCUIElement, in app: XCUIApplication, radius: CGFloat, degrees: CGFloat,
  scale: CGFloat = 1
) {
  // Aim from an inset touch-down point so a docked half-row can open vertically.
  let screen = app.frame
  let frame = button.frame
  let touchX = min(max(screen.midX, frame.minX + 24), frame.maxX - 24)
  let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
    CGVector(dx: touchX - screen.minX, dy: frame.midY - screen.minY))
  let angle = degrees * .pi / 180
  let direction: CGFloat = frame.midY < screen.midY ? 1 : -1
  let offset = CGVector(
    dx: radius * scale * sin(angle), dy: radius * scale * cos(angle) * direction)
  start.press(forDuration: 0.5, thenDragTo: start.withOffset(offset))
}
