/// What the last build with readable logs sent once the server had switched: no membership found,
/// status "removed", no logs. Recorded from that build's own code, on a phone with an unsent bottle
/// of 43.21 ml, the note "Slept badly", the birth date 2026-01-02 and the sex female. IDs are
/// numbered.
enum OldBuildRequests {
  struct Step: Sendable {
    let name: String
    let sent: String
  }

  static let all = [
    Step(
      name: "Active log, app opened",
      sent: """
        POST rpc/membership_for_caregiver {"caregiver_id":"ID1U","practice":false}
        POST rpc/membership_status {"log_id":"ID2U","practice":false}
        """),
    Step(
      name: "Active log, app already open",
      sent: """
        POST rpc/membership_status {"log_id":"ID2U","practice":false}
        """),
    Step(
      name: "More saved after that, app opened again",
      sent: """
        POST rpc/membership_for_caregiver {"caregiver_id":"ID1U","practice":false}
        POST rpc/account_logs {"practice":false}
        """),
    Step(
      name: "Log that had ended before",
      sent: """
        POST rpc/membership_for_caregiver {"caregiver_id":"ID1U","practice":false}
        POST rpc/account_logs {"practice":false}
        """),
    Step(
      name: "Second iPhone of the account",
      sent: """
        POST rpc/account_logs {"practice":false}
        """),
    Step(
      name: "Woken by a push",
      sent: """
        POST rpc/membership_status {"log_id":"ID2U","practice":false}
        """),
    // It refuses the code by itself: "This invite can’t be used. Ask your partner for a new code."
    Step(name: "New code scanned", sent: ""),
    // The server refuses to start a readable log.
    Step(
      name: "Sharing started again",
      sent: """
        POST rpc/membership_for_caregiver {"caregiver_id":"ID1U","practice":false}
        POST rpc/create_log {"caregiver_id":"ID1U","display_name":"Robin","practice":false}
        """),
  ]
}
