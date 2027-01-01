#if DEBUG
  import Foundation
  import Supabase
  import Synchronization

  /// Answers the app's real requests about encrypted logs like the server does (`encrypted_logs.sql`,
  /// `encrypted_log.json`), without a network. An account's ID is its token. It knows no access
  /// rules, locks or limits in bytes: only the real server shows those.
  final class PretendLogServer: Sendable {
    enum Fault: Sendable {
      /// The request doesn't arrive.
      case offline
      /// It arrives, and the phone never hears back.
      case loseAnswer
      /// The phone gives up. The request arrives right before the one with this number, or with
      /// `deliverLate`.
      case late(before: Int)
      /// Something on the way answers, without a body.
      case status(Int)
      case change(@Sendable (AnyJSON) -> AnyJSON)
    }

    struct Refusal: Error, Equatable {
      let code: String
      let message: String

      static let noApple = Self(code: "42501", message: "Sign in with Apple required")
      static let notActive = Self(code: "42501", message: "Active membership required")
      static let missing = Self(code: "22004", message: "Missing value")
      static let keyCheck = Self(code: "23514", message: "Invalid key check")
      static let box = Self(code: "23514", message: "Invalid box")
      static let used = Self(code: "23505", message: "Already used")
      static let invite = Self(code: "22023", message: "Invalid invite")
      static let limit = Self(code: "54000", message: "This account has reached its limit")

      var status: Int {
        switch code {
        case "42501": 403
        case "23505": 409
        case "54000": 500
        default: 400
        }
      }
    }

    struct Member: Codable, Sendable {
      let user: UUID
      let caregiver: UUID
      let nameBox: Data
    }

    struct Upload: Codable, Sendable {
      let id: UUID
      let box: Data
      /// Microseconds since 1970, like the server's column.
      let time: Int64
    }

    struct Log: Sendable {
      let id: UUID
      let check: Data
      let started: Int64
      /// The owner first, then as they joined.
      var members: [Member]
      var uploads: [Upload] = []
      var widgetBox: (through: UUID, box: Data)?

      var owner: UUID? { members.first?.user }
    }

    struct Invite: Sendable {
      let log: UUID
      let expires: Int64
      var consumedBy: UUID?
    }

    struct Phone: Codable, Hashable, Sendable {
      let log: UUID
      let user: UUID
      let nonce: UUID
    }

    /// All a request can change. One that is refused changes nothing.
    struct State: Sendable {
      var logs: [UUID: Log] = [:]
      var invites: [String: Invite] = [:]
      var phones: Set<Phone> = []
      var caregivers: [UUID: UUID] = [:]
      /// For the next new caregivers. Random once it's empty.
      var caregiverIDs: [UUID] = []
      var widgetKeys: [Data: (user: UUID, log: UUID)] = [:]
      var inviteSeconds: Int64 = 600
      /// Accounts that `members_on_several_devices` names.
      var onSeveralDevices: Set<UUID> = []
      var withoutApple: Set<UUID> = []
      /// Accounts that have used up their bytes.
      var full: Set<UUID> = []
      /// Nil: the real time.
      var clock: Int64?

      var now: Int64 { clock ?? Int64((Date.now.timeIntervalSince1970 * 1_000_000).rounded()) }
    }

    private struct Traffic: Sendable {
      var state = State()
      var faults: [Int: Fault] = [:]
      var requests: [URLRequest] = []
      var late: [(before: Int, request: URLRequest)] = []
    }

    static let url = URL(filePath: "/pretend")
    private let traffic = Mutex(Traffic())

    var state: State { traffic.withLock { $0.state } }
    /// Every request that left the phone, in order, also those that never arrived.
    var requests: [URLRequest] { traffic.withLock { $0.requests } }

    func change(_ change: @Sendable (inout State) -> Void) {
      traffic.withLock { change(&$0.state) }
    }

    /// - Parameter number: Counted from 1 over all requests so far and to come.
    func fail(_ number: Int, _ fault: Fault) { traffic.withLock { $0.faults[number] = fault } }

    func deliverLate() {
      traffic.withLock { traffic in
        for (_, request) in traffic.late { _ = Self.arrive(request, in: &traffic.state) }
        traffic.late = []
      }
    }

    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
      let (status, body) = try traffic.withLock { traffic in
        try Self.receive(request, in: &traffic)
      }
      guard let url = request.url,
        let response = HTTPURLResponse(
          url: url, statusCode: status, httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "application/json"])
      else { throw URLError(.badURL) }
      return (body, response)
    }

    private static func receive(
      _ request: URLRequest, in traffic: inout Traffic
    ) throws -> (Int, Data) {
      traffic.requests.append(request)
      let number = traffic.requests.count
      for (_, late) in traffic.late.filter({ $0.before <= number }) {
        _ = arrive(late, in: &traffic.state)
      }
      traffic.late.removeAll { $0.before <= number }
      switch traffic.faults[number] {
      case .offline: throw URLError(.notConnectedToInternet)
      case .late(let before):
        traffic.late.append((before, request))
        throw URLError(.timedOut)
      case .status(let status): return (status, Data())
      case .loseAnswer:
        _ = arrive(request, in: &traffic.state)
        throw URLError(.networkConnectionLost)
      case .change(let change):
        let (status, answer) = arrive(request, in: &traffic.state)
        return (status, encoded(answer.map(change)))
      case nil:
        let (status, answer) = arrive(request, in: &traffic.state)
        return (status, encoded(answer))
      }
    }

    private static func encoded(_ answer: AnyJSON?) -> Data {
      answer.flatMap { try? JSONEncoder().encode($0) } ?? Data()
    }

    /// Like one transaction.
    private static func arrive(_ request: URLRequest, in state: inout State) -> (Int, AnyJSON?) {
      var next = state
      do {
        let answer = try next.answer(request)
        state = next
        return answer
      } catch let refusal as Refusal {
        return (
          refusal.status,
          [
            "code": .string(refusal.code), "message": .string(refusal.message), "details": .null,
            "hint": .null,
          ]
        )
      } catch {
        return (400, nil)
      }
    }
  }
#endif
