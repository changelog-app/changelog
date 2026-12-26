import Foundation

enum HuckleberryID {
  /// CSV imports reserve UUIDv8.
  static func isImport(_ id: UUID) -> Bool {
    id.uuid.6 >> 4 == 8 && id.uuid.8 >> 6 == 2
  }

  /// The same file imported on two phones. Each stamps the records with its own clock, and older
  /// builds kept pounds.
  static func matchesIndependentImport(_ local: CareEvent, _ incoming: CareEvent) -> Bool {
    // The CSV fields used to derive the ID are not all kept in the journal.
    guard isImport(local.id), local.by == nil,
      local.canonicalizingGrowth == incoming.canonicalizingGrowth
    else { return false }
    switch local.kind {
    case .bottle, .diaper, .growth, .note, .pump, .nursingStart, .nursingStop: return true
    default: return false
    }
  }

  /// The ID format is persistent: UInt64 big-endian byte lengths, UTF-8 payloads,
  /// then the first 128 SHA-256 bits with RFC 9562 variant and UUIDv8 version.
  static func make(fields: [String], role: String) -> UUID {
    var bytes: [UInt8] = []
    for field in ["huckleberry-v1", role] + fields {
      withUnsafeBytes(of: UInt64(field.utf8.count).bigEndian) { bytes.append(contentsOf: $0) }
      bytes.append(contentsOf: field.utf8)
    }
    let words = SHA256.digest(bytes)
    var prefix = words.prefix(4).flatMap { word in
      withUnsafeBytes(of: word.bigEndian) { Array($0) }
    }
    prefix[6] = 0x80 | (prefix[6] & 0x0F)
    prefix[8] = 0x80 | (prefix[8] & 0x3F)
    return prefix.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }
}

// FIPS 180-4, SHA-256. Core on Linux has no CryptoKit.
private enum SHA256 {
  private static let roundConstants: [UInt32] = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
    0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe,
    0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f,
    0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
    0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc,
    0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
    0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116,
    0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
    0xc671_78f2,
  ]

  static func digest(_ input: [UInt8]) -> [UInt32] {
    var padded = input
    padded.append(0x80)
    while padded.count % 64 != 56 { padded.append(0) }
    withUnsafeBytes(of: (UInt64(input.count) * 8).bigEndian) { padded.append(contentsOf: $0) }
    var state: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
      0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    var schedule = Array(repeating: UInt32(0), count: 64)
    padded.withUnsafeBytes { buffer in
      for offset in stride(from: 0, to: buffer.count, by: 64) {
        for index in 0..<16 {
          let word = buffer.loadUnaligned(fromByteOffset: offset + 4 * index, as: UInt32.self)
          schedule[index] = UInt32(bigEndian: word)
        }
        for index in 16..<64 {
          let first = schedule[index - 15]
          let second = schedule[index - 2]
          let sigma0 = rotate(first, 7) ^ rotate(first, 18) ^ (first >> 3)
          let sigma1 = rotate(second, 17) ^ rotate(second, 19) ^ (second >> 10)
          schedule[index] = schedule[index - 16] &+ sigma0 &+ schedule[index - 7] &+ sigma1
        }
        compress(&state, schedule: schedule)
      }
    }
    return state
  }

  private static func rotate(_ word: UInt32, _ count: Int) -> UInt32 {
    (word >> count) | (word << (32 - count))
  }

  private static func compress(_ state: inout [UInt32], schedule: [UInt32]) {
    var work = (state[0], state[1], state[2], state[3], state[4], state[5], state[6], state[7])
    for index in 0..<64 {
      let first = work.0
      let fifth = work.4
      let sigma0 = rotate(first, 2) ^ rotate(first, 13) ^ rotate(first, 22)
      let sigma1 = rotate(fifth, 6) ^ rotate(fifth, 11) ^ rotate(fifth, 25)
      let choose = (fifth & work.5) ^ (~fifth & work.6)
      let majority = (first & work.1) ^ (first & work.2) ^ (work.1 & work.2)
      let temp = work.7 &+ sigma1 &+ choose &+ roundConstants[index] &+ schedule[index]
      work = (
        temp &+ sigma0 &+ majority, first, work.1, work.2, work.3 &+ temp, fifth, work.5, work.6
      )
    }
    let result = [work.0, work.1, work.2, work.3, work.4, work.5, work.6, work.7]
    for index in state.indices { state[index] &+= result[index] }
  }
}
