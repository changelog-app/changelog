import AVFoundation

enum CaregiverCamera: Equatable {
  case checking, explain, settings, ready, unavailable

  mutating func refresh(
    active: Bool, supported: Bool, status: @autoclosure () -> AVAuthorizationStatus,
    available: @autoclosure () -> Bool
  ) {
    guard active else {
      self = .checking
      return
    }
    guard supported else {
      self = .unavailable
      return
    }
    switch status() {
    case .notDetermined: self = .explain
    case .denied: self = .settings
    case .authorized: self = available() ? .ready : .unavailable
    case .restricted: self = .unavailable
    @unknown default: self = .unavailable
    }
  }
}
