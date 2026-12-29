import Core
import SwiftUI

struct RadialOverlay: View {
  let radial: RadialInteraction
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var presentation: RadialInteraction.Presentation? {
    #if DEBUG && targetEnvironment(simulator)
      radial.presentation ?? radial.qaPreview
    #else
      radial.presentation
    #endif
  }

  private var exposesPreview: Bool {
    #if DEBUG && targetEnvironment(simulator)
      radial.presentation == nil && radial.qaPreview != nil
    #else
      false
    #endif
  }

  var body: some View {
    GeometryReader { geometry in
      surface(in: geometry.frame(in: .global))
    }
    .animation(openCloseAnimation, value: presentation != nil)
    .allowsHitTesting(false)
    .accessibilityHidden(!exposesPreview)
    .sensoryFeedback(.impact(weight: .medium), trigger: radial.openings)
    .sensoryFeedback(.selection, trigger: radial.ticks)
    #if DEBUG && targetEnvironment(simulator)
      .overlay(alignment: .topLeading) {
        if radial.presentation == nil, let state = radial.qaPreview {
          Text(state.slot.name).font(.system(size: 1)).foregroundStyle(.clear)
          .accessibilityIdentifier("qaRadialRing")
          .accessibilityValue(previewGeometry(state))
        }
      }
    #endif
  }

  #if DEBUG && targetEnvironment(simulator)
    private func previewGeometry(_ state: RadialInteraction.Presentation) -> String {
      let frame = state.faceFrame
      let origin = state.layout.origin
      let lanes = heldLanes(state)
      return "hub=\(origin); face=\(frame); label=\(String(describing: lanes.label)); "
        + "glyph=\(String(describing: lanes.glyph))"
    }
  #endif

  private func surface(in frame: CGRect) -> some View {
    let offset = CGPoint(x: -frame.minX, y: -frame.minY)
    return ZStack(alignment: .topLeading) {
      if let state = presentation {
        palette.radialScrim.ignoresSafeArea()
        if contrast == .increased {
          palette.background.opacity(0.408).ignoresSafeArea()
        }
        clearing(state, offset: offset)
        heldButton(state, offset: offset)
        RadialFan(state: state, offset: offset, frame: frame)
          .transition(
            .asymmetric(
              insertion: reduceMotion
                ? .opacity
                : .opacity.combined(
                  with: .scale(
                    scale: 0.6,
                    anchor: UnitPoint(
                      x: (state.layout.origin.x + offset.x) / max(1, frame.width),
                      y: (state.layout.origin.y + offset.y) / max(1, frame.height)))),
              removal: .opacity))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var openCloseAnimation: Animation? {
    if reduceMotion { return .easeOut(duration: 0.12) }
    return presentation != nil
      ? .spring(response: 0.28, dampingFraction: 0.82) : .easeOut(duration: 0.18)
  }

  /// Keeps the ring's numbers and words off the faded text of the bands and entries.
  private func clearing(_ state: RadialInteraction.Presentation, offset: CGPoint) -> some View {
    let reach = (state.hit.primary == nil ? 100 : 154) * state.layout.scale
    let edge = reach + 24
    let origin = state.layout.origin
    return RadialGradient(
      stops: [
        .init(color: palette.background, location: reach / edge),
        .init(color: palette.background.opacity(0), location: 1),
      ], center: .center, startRadius: 0, endRadius: edge
    )
    .frame(width: 2 * edge, height: 2 * edge)
    .position(x: origin.x + offset.x, y: origin.y + offset.y)
  }

  private func heldButton(_ state: RadialInteraction.Presentation, offset: CGPoint) -> some View {
    let frame = state.faceFrame
    var face = state.face
    face.held = heldLanes(state)
    return
      face
      .frame(width: frame.width, height: frame.height)
      .modifier(PebblePressSurface(stop: state.slot.isStop, pressed: true))
      .position(x: frame.midX + offset.x, y: frame.midY + offset.y)
  }

  private func heldLanes(_ state: RadialInteraction.Presentation) -> SlotFace.HeldLanes {
    let width = state.faceFrame.width
    let touchX = state.layout.origin.x - state.faceFrame.minX
    let radius = state.layout.hubRadius
    return SlotFace.HeldLanes(
      label: RadialLayout.heldLabelLane(
        faceWidth: width, hubX: touchX, hubRadius: radius, inset: 8),
      glyph: RadialLayout.heldLabelLane(
        faceWidth: width, hubX: touchX, hubRadius: radius, inset: 2, minimumWidth: 0))
  }
}

private struct RadialFan: View {
  static let hubOutlineRadius: CGFloat = 28

  let state: RadialInteraction.Presentation
  let offset: CGPoint
  let frame: CGRect
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var origin: CGPoint {
    CGPoint(x: state.layout.origin.x + offset.x, y: state.layout.origin.y + offset.y)
  }
  private var scale: CGFloat { state.layout.scale }
  private var hit: RadialLayout.Hit { state.hit }
  private var secondary: [RadialLayout.Segment] {
    guard let index = hit.primary, state.layout.secondary.indices.contains(index),
      state.primaryRejections[index] == nil
    else { return [] }
    return state.layout.secondary[index]
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(state.choices.indices, id: \.self) { index in
        primarySegment(at: index)
      }
      .opacity(hit.hub ? 0.35 : 1)
      ForEach(secondary.indices, id: \.self) { index in
        secondarySegment(at: index)
      }
      hub
      readout
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .animation(
      reduceMotion ? nil : .easeOut(duration: 0.12), value: hit)
  }

  private func primarySegment(at index: Int) -> some View {
    let choice = state.choices[index]
    return segment(
      state.layout.primary[index], id: choice.id, label: choice.label, outer: false,
      appearance: primaryAppearance(index), lastUsed: choice.lastUsed)
  }

  private func secondarySegment(at index: Int) -> some View {
    let time = state.times[index]
    return segment(
      secondary[index], id: "time.\(time)", label: DurationText.compact(minutes: time), outer: true,
      appearance: secondaryAppearance(index))
  }

  private enum Appearance {
    case idle, active, locked, preview, disabled

    var weight: Font.Weight {
      switch self {
      case .active: .heavy
      case .locked: .bold
      case .idle: .semibold
      case .preview, .disabled: .medium
      }
    }
  }

  private func primaryAppearance(_ index: Int) -> Appearance {
    if state.primaryRejections[index] != nil { return .disabled }
    guard hit.primary == index else { return .idle }
    return hit.outer ? .locked : .active
  }

  private func secondaryAppearance(_ index: Int) -> Appearance {
    if let primary = hit.primary, state.timeRejections[primary][index] != nil { return .disabled }
    if !hit.outer { return .preview }
    return hit.secondary == index ? .active : .idle
  }

  private func segment(
    _ segment: RadialLayout.Segment, id: String, label: String, outer: Bool,
    appearance: Appearance, lastUsed: Bool = false
  ) -> some View {
    let band = RadialBand(
      origin: origin, inner: (outer ? 142 : 88) * scale, outer: (outer ? 152 : 98) * scale,
      segment: segment, scale: scale)
    let radius: CGFloat = (outer ? 120 : 66) * scale
    let timeLabel = outer || state.slot.isStop
    let labelSize: CGFloat = scale > 1 ? (timeLabel ? 21 : 23) : (timeLabel ? 15 : 16)
    let selectionBoost: CGFloat = appearance == .active && !state.slot.isStop ? 2 : 0
    let point = RadialLayout.point(origin, radius, segment.angle)
    let display = timeLabel ? label.replacingOccurrences(of: " ", with: "\n") : label
    return ZStack(alignment: .topLeading) {
      outline(band, appearance)
      Text(verbatim: display)
        .font(.system(size: labelSize + selectionBoost, weight: appearance.weight))
        .strikethrough(appearance == .disabled)
        .foregroundStyle(labelColor(appearance))
        .multilineTextAlignment(.center)
        .fixedSize()
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier("radialSegment.\(id)")
        .position(point)
      if lastUsed {
        Circle().fill(labelColor(appearance)).frame(width: 5 * scale, height: 5 * scale)
          .position(x: point.x, y: point.y + labelSize / 2 + 5 * scale)
      }
    }
  }

  @ViewBuilder private func outline(_ band: RadialBand, _ appearance: Appearance) -> some View {
    switch appearance {
    case .active:
      band.fill(palette.runBar)
    case .locked:
      band.fill(palette.radialScrim)
      band.stroke(palette.textPrimary, lineWidth: contrast == .increased ? 2.5 : 1.8)
    case .preview, .disabled:
      band.fill(palette.radialScrim)
      band.stroke(
        palette.estimateOutline(for: contrast), style: StrokeStyle(lineWidth: 1.4, dash: [3, 3]))
    case .idle:
      band.fill(palette.radialChipOutline.opacity(contrast == .increased ? 1 : 0.45))
    }
  }

  private func labelColor(_ appearance: Appearance) -> Color {
    switch appearance {
    case .active: palette.runBar
    case .preview: palette.textSecondary.opacity(0.85)
    case .disabled: palette.textSecondary.opacity(0.6)
    case .idle, .locked: palette.textPrimary
    }
  }

  private var hub: some View {
    Group {
      if hit.hub {
        Text("✕").font(.headline)
          .foregroundStyle(palette.textPrimary)
          .frame(width: 44, height: 44)
          .pebbleRaised(radius: 22)
          .accessibilityLabel("Cancel")
          .accessibilityIdentifier("radialCancelHub")
      } else {
        Circle()
          .stroke(
            palette.textSecondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 4])
          )
          .frame(
            width: 2 * Self.hubOutlineRadius * scale, height: 2 * Self.hubOutlineRadius * scale)
      }
    }
    .position(origin)
  }

  private var readout: some View {
    let top: String
    let detail: String?
    if hit.hub {
      top = "Cancel"
      detail = "nothing logged"
    } else if let reason = state.rejection {
      top = reason
      detail = nil
    } else if let choice = state.choice {
      top = choice.title
      detail = state.timeText
    } else {
      top = state.slot.name
      detail = "drag to choose"
    }
    let points =
      edgePoints(state.layout.primary, radius: 98)
      + edgePoints(secondary, radius: 152)
    let opensDown = state.layout.opensDown
    let extreme = opensDown ? points.map(\.y).max() : points.map(\.y).min()
    let edge = extreme ?? origin.y
    return VStack(spacing: 0) {
      if opensDown { Spacer().frame(height: min(frame.height - 44, max(0, edge + 14))) }
      (Text(top).font(.headline).foregroundColor(palette.textPrimary)
        + Text(detail.map { " · \($0)" } ?? "").font(.subheadline)
        .foregroundColor(palette.textSecondary))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .pebbleRaised(radius: 22)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .accessibilityIdentifier("radialReadout")
      if !opensDown {
        Spacer().frame(height: max(0, frame.height - max(44, edge - 14)))
      }
    }
    .padding(.horizontal, 8)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: opensDown ? .top : .bottom)
  }

  private func edgePoints(_ segments: [RadialLayout.Segment], radius: CGFloat) -> [CGPoint] {
    segments.flatMap { (segment: RadialLayout.Segment) -> [CGPoint] in
      let low = segment.angle - segment.width / 2
      let high = segment.angle + segment.width / 2
      let extremes = (-2...2).map { 90.0 + Double($0) * 180 }.filter { low...high ~= $0 }
      return ([low, high] + extremes).map { RadialLayout.point(origin, radius * scale, $0) }
    }
  }
}

private struct RadialBand: Shape {
  let origin: CGPoint
  let inner: CGFloat
  let outer: CGFloat
  let segment: RadialLayout.Segment
  let scale: CGFloat

  func path(in rect: CGRect) -> Path {
    let notch = 3.5 * scale / 2
    let corner = 3 * scale
    let low = segment.angle - segment.width / 2
    let high = segment.angle + segment.width / 2
    let innerGap = asin(notch / inner) * 180 / .pi
    let outerGap = asin(notch / outer) * 180 / .pi
    let innerCorner = corner / inner * 180 / .pi
    let outerCorner = corner / outer * 180 / .pi
    let point = { (radius: CGFloat, angle: Double) in RadialLayout.point(origin, radius, angle) }
    var path = Path()
    path.move(to: point(outer, high - outerGap - outerCorner))
    path.addArc(
      center: origin, radius: outer, startAngle: .degrees(-high + outerGap + outerCorner),
      endAngle: .degrees(-low - outerGap - outerCorner), clockwise: false)
    path.addQuadCurve(
      to: point(outer - corner, low + outerGap), control: point(outer, low + outerGap))
    path.addLine(to: point(inner + corner, low + innerGap))
    path.addQuadCurve(
      to: point(inner, low + innerGap + innerCorner), control: point(inner, low + innerGap))
    path.addArc(
      center: origin, radius: inner, startAngle: .degrees(-low - innerGap - innerCorner),
      endAngle: .degrees(-high + innerGap + innerCorner), clockwise: true)
    path.addQuadCurve(
      to: point(inner + corner, high - innerGap), control: point(inner, high - innerGap))
    path.addLine(to: point(outer - corner, high - outerGap))
    path.addQuadCurve(
      to: point(outer, high - outerGap - outerCorner), control: point(outer, high - outerGap))
    path.closeSubpath()
    return path
  }
}
