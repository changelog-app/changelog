import Observation

@MainActor @Observable
final class SettingsSyncSetup {
  enum Destination: Hashable { case account, caregivers }

  var destination: Destination? {
    didSet { if destination != .account { awaitingSignIn = false } }
  }
  private var awaitingSignIn = false

  func start(_ flow: CaregiverFlow) async {
    switch flow.account.state {
    case .signedOut:
      awaitingSignIn = true
      destination = .account
    case .signedIn:
      await openCaregivers(flow)
    default: break
    }
  }

  func finishSignIn(_ succeeded: Bool, flow: CaregiverFlow) async {
    guard awaitingSignIn else { return }
    awaitingSignIn = false
    if succeeded { await openCaregivers(flow) }
  }

  private func openCaregivers(_ flow: CaregiverFlow) async {
    guard let user = flow.currentUser else { return }
    let origin = destination
    await flow.refresh()
    guard destination == origin, flow.currentUser == user, !Task.isCancelled else { return }
    destination = .caregivers
  }
}
