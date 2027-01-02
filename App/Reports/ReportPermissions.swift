import AVFoundation
import ActivityKit
import Core
import UIKit

/// What this iPhone allows the app. A refusal explains what doesn't work later.
@MainActor
enum ReportPermissions {
  static var now: [ReportField: ReportWord] {
    let camera: ReportWord =
      switch AVCaptureDevice.authorizationStatus(for: .video) {
      case .authorized: .allowed
      case .denied: .denied
      case .restricted: .restricted
      default: .notAsked
      }
    let refresh: ReportWord =
      switch UIApplication.shared.backgroundRefreshStatus {
      case .available: .allowed
      case .restricted: .restricted
      default: .denied
      }
    let activities = ActivityAuthorizationInfo().areActivitiesEnabled
    return [
      .camera: camera, .backgroundRefresh: refresh,
      .liveActivities: activities ? .allowed : .denied,
    ]
  }
}
