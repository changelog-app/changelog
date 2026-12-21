import AVFoundation
import Testing

struct CaregiverCameraTests {
  @Test func foregroundRechecksAccessAfterSettings() {
    var camera = CaregiverCamera.checking
    camera.refresh(active: true, supported: true, status: .denied, available: false)
    #expect(camera == .settings)
    camera.refresh(active: false, supported: true, status: .authorized, available: true)
    #expect(camera == .checking)
    camera.refresh(active: true, supported: true, status: .authorized, available: true)
    #expect(camera == .ready)
    camera.refresh(active: true, supported: true, status: .denied, available: false)
    #expect(camera == .settings)
  }

  @Test func explainOnlyWhenPermissionCanBeRequested() {
    var camera = CaregiverCamera.checking
    camera.refresh(active: true, supported: true, status: .notDetermined, available: false)
    #expect(camera == .explain)
    camera.refresh(active: true, supported: false, status: .notDetermined, available: false)
    #expect(camera == .unavailable)
    camera.refresh(active: true, supported: true, status: .restricted, available: false)
    #expect(camera == .unavailable)
    camera.refresh(active: true, supported: true, status: .authorized, available: false)
    #expect(camera == .unavailable)
  }
}
