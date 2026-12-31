import Observation

@MainActor @Observable
final class SettingsSyncSetup {
  enum Destination: Hashable { case account, caregivers }

  var destination: Destination? {
    didSet { if destination != .account { awaitingSignIn = false } }
  }
  private var awaitingSignIn = false

  init(destination: Destination? = nil) { self.destination = destination }

  struct Off {
    let member: CaregiverFlow.LiveMembership
    let owner: Bool
  }

  var pending: Off?
  private(set) var failure: String?

  func resetExit() {
    pending = nil
    failure = nil
  }

  func requestOff(_ flow: CaregiverFlow) async {
    resetExit()
    guard let member = flow.liveMembership else { return }
    if flow.membershipFailure != nil || !hasRole(flow) {
      await flow.refresh()
    }
    guard flow.liveMembership == member, !Task.isCancelled else { return }
    guard flow.membershipFailure == nil, hasRole(flow) else {
      failure = "Couldn’t check sharing. Try again."
      return
    }
    pending = Off(member: member, owner: flow.isOwner)
  }

  private func hasRole(_ flow: CaregiverFlow) -> Bool {
    switch flow.page {
    case .owner: flow.isOwner
    case .joined: !flow.isOwner
    default: false
    }
  }

  func confirmOff(_ item: Off, flow: CaregiverFlow) async {
    resetExit()
    guard flow.liveMembership == item.member else { return }
    await flow.confirm(item.owner ? .end : .leave, enrollment: item.member.enrollment)
    if flow.liveMembership == item.member {
      failure =
        flow.membershipFailure == nil
        ? "Sharing is still on. Try again." : "Couldn’t check sharing. Try again."
    }
  }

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
