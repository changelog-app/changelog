import CryptoKit
import Foundation
import Testing

struct LogBoxTests {
  private let key = LogKeySample.key
  private let upload = LogBox.Purpose.upload(id: LogKeySample.uploadID)
  private let name = LogBox.Purpose.name(account: LogKeySample.account)
  private let widget = LogBox.Purpose.widget(through: LogKeySample.uploadID)
  private let nonce = Data(0xA0..<0xAC)
  private static let nameBox = Data(
    hex: "01a0a1a2a3a4a5a6a7a8a9aaabe1a9732494d3af9373f7d46da2cdebf2861796a132151d2a7e66db"
      + "7f7191a83eec091307f13151d038e3c96b6cf46b23d4b45b06a2d7cb44a21205cac0bd107959f73c"
      + "929ac0838f5a9a13db2c4d4e95779bbe4d1475fcfda1847e0ef3e84bc35f6cdefc04c762fe01ba7d"
      + "26010763a132f0847bcd03e623ba2a575d831ec5deef4cba2c7f476647437e177fc2f409901713c6"
      + "80145b86936e7ab0bca44e1521224a1538c7b1868a7fe72b3d954a165bd9f9efed2695b4435dff80"
      + "bd18df3043aab50a281fd72233843e6b1528fb8d37412a84d53170a30c3a754f1b4e70067dfb2fb2"
      + "41439ee7ed158333d308034eafccb2581df1b2a528bd7e2d475fc220c1561cdef36512e49a49c9af"
      + "11990caa17")

  private func pattern(_ count: Int) -> Data { Data((0..<count).map { UInt8($0 % 251) }) }

  /// The format written a second time, with a chosen nonce and content as given.
  private func box(
    _ padded: Data, purpose: UInt8 = 1, context: UUID = LogKeySample.uploadID,
    version: UInt8 = 1
  ) throws -> Data {
    let bound =
      Data("changelog".utf8) + [version, purpose] + LogKeySample.logID.bytes + context.bytes
    let sealed = try AES.GCM.seal(
      padded, using: purpose == 3 ? key.widgetValue : key.logValue,
      nonce: AES.GCM.Nonce(data: nonce), authenticating: bound)
    return Data([version]) + nonce + sealed.ciphertext + sealed.tag
  }

  private func padded(_ content: Data, to size: Int, length: Int? = nil) -> Data {
    let length = withUnsafeBytes(of: UInt32(length ?? content.count).bigEndian) { Data($0) }
    return length + content + Data(count: size - 4 - content.count)
  }

  private func failure(
    _ box: Data, as purpose: LogBox.Purpose, key: LogKey? = nil
  ) -> LogBox.Failure? {
    do {
      _ = try LogBox.open(box, as: purpose, with: key ?? self.key)
      return nil
    } catch { return error }
  }

  @Test func fixedNameBox() throws {
    #expect(try LogBox.open(Self.nameBox, as: name, with: key) == Data("Sage".utf8))
    let built = try box(
      padded(Data("Sage".utf8), to: 256), purpose: 2, context: LogKeySample.account)
    #expect(built == Self.nameBox)
  }

  @Test(arguments: [
    (2, "a7d6e3ddda39a0064a2a3cfca745611da1a549830e0a215f841d06c42510a356"),
    (8, "b706c7a02eadf79d3cf632faa2e93488581dfe826d73f832ee874a6b1bebf85c"),
    (32, "1d136590fba7b8fe1b6d0640c51e8c00c5d1889591f3a8d74fe96016ce39c560"),
    (128, "0312bc11ee1f35ee6932ad8f26537dde31f0c47288386780286311bad807825a"),
    (512, "f6c116c0df8cad494b8489c09a02389fd15be605818ac6ba7c3e2c536c6ced82"),
  ])
  func fixedUploadBox(kibibytes: Int, digest: String) throws {
    let content = pattern(kibibytes * 1024 - 10)
    let built = try box(padded(content, to: kibibytes * 1024))
    #expect(Data(SHA256.hash(data: built)).hex == digest)
    #expect(try LogBox.open(built, as: upload, with: key) == content)
  }

  @Test func fixedWidgetBox() throws {
    let content = pattern(8182)
    let built = try box(padded(content, to: 8192), purpose: 3)
    #expect(
      Data(SHA256.hash(data: built)).hex
        == "060850b95471b81b235cb8fb500b07d3108a82f7931126e8618c8a24b4189a9c")
    #expect(try LogBox.open(built, as: widget, with: key) == content)
  }

  @Test func changedBytesDoNotOpen() {
    let last = Self.nameBox.count - 1
    // First and last byte of nonce, content and tag.
    for index in [1, 12, 13, last - 16, last - 15, last] {
      var changed = Self.nameBox
      changed[index] ^= 1
      #expect(failure(changed, as: name) == .damaged, "byte \(index)")
    }
  }

  @Test func anotherVersionIsToldApart() throws {
    for version: UInt8 in [0, 2, 255] {
      var changed = Self.nameBox
      changed[0] = version
      #expect(failure(changed, as: name) == .unknownVersion)
    }
    // The version is bound too, not only written in front.
    var relabeled = try box(padded(Data("Sage".utf8), to: 2048), version: 2)
    #expect(failure(relabeled, as: upload) == .unknownVersion)
    relabeled[0] = 1
    #expect(failure(relabeled, as: upload) == .damaged)
  }

  @Test func boxesOpenOnlyWhereTheyBelong() throws {
    let content = Data("Sage".utf8)
    let uploadBox = try LogBox.seal(content, as: upload, with: key)
    let widgetBox = try LogBox.seal(content, as: widget, with: key)
    let other = UUID()
    #expect(failure(uploadBox, as: .upload(id: other)) == .damaged)
    #expect(failure(Self.nameBox, as: .name(account: other)) == .damaged)
    #expect(failure(widgetBox, as: .widget(through: other)) == .damaged)

    let otherLog = try #require(LogKey(logID: other, bytes: LogKeySample.bytes))
    let otherKey = try #require(LogKey(logID: LogKeySample.logID, bytes: Data(1..<33)))
    for key in [otherLog, otherKey] {
      #expect(failure(uploadBox, as: upload, key: key) == .damaged)
      #expect(failure(Self.nameBox, as: name, key: key) == .damaged)
      #expect(failure(widgetBox, as: widget, key: key) == .damaged)
    }
  }

  /// Same size, context and value: only the purpose differs.
  @Test func anotherPurposeDoesNotOpen() throws {
    let content = padded(Data("Sage".utf8), to: 8192)
    #expect(failure(try box(content, purpose: 1), as: upload) == nil)
    #expect(failure(try box(content, purpose: 2), as: upload) == .damaged)
    #expect(failure(try box(content, purpose: 3), as: upload) == .damaged)
    #expect(failure(try box(content, purpose: 1), as: widget) == .damaged)
    let short = padded(Data("Sage".utf8), to: 256)
    let context = LogKeySample.account
    #expect(failure(try box(short, purpose: 2, context: context), as: name) == nil)
    #expect(failure(try box(short, purpose: 1, context: context), as: name) == .damaged)
  }

  @Test func cutAndJoinedBoxesDoNotOpen() throws {
    let whole = Self.nameBox
    for count in 0..<whole.count {
      #expect(failure(whole.prefix(count), as: name) == .damaged)
    }
    #expect(failure(whole + whole, as: name) == .damaged)
    #expect(failure(whole + [0], as: name) == .damaged)
    // Cut to another size that exists.
    let large = try LogBox.seal(pattern(3000), as: upload, with: key)
    #expect(failure(large.prefix(2048 + 29), as: upload) == .damaged)
    // A slice doesn't start at index 0.
    #expect(try LogBox.open(([9] + whole).dropFirst(), as: name, with: key) == Data("Sage".utf8))
  }

  @Test func badLengthOrPaddingDoesNotOpen() throws {
    let content = Data("Sage".utf8)
    let size = 2048
    var dirty = padded(content, to: size)
    dirty[size - 1] = 1
    var early = padded(content, to: size)
    early[8] = 1
    for plain in [
      padded(content, to: size, length: size - 3),
      padded(content, to: size, length: Int(UInt32.max)),
      padded(content, to: size, length: 3), dirty, early,
      // Right in itself, but no size of an upload.
      padded(content, to: 100), padded(content, to: 4096), Data(), Data([0, 0, 0]),
    ] {
      #expect(failure(try box(plain), as: upload) == .damaged)
    }
    #expect(failure(try box(padded(Data(), to: size)), as: upload) == nil)
  }

  @Test func everyLengthGetsTheSmallestSize() throws {
    for purpose in [upload, name, widget] {
      let largest = try #require(purpose.sizes.last)
      var wrong = 0
      for length in 0...(largest - 4) {
        let size = try LogBox.size(for: length, as: purpose)
        let smaller = purpose.sizes.last { $0 < size } ?? 0
        if !purpose.sizes.contains(size) || length + 4 > size || length + 4 <= smaller {
          wrong += 1
        }
      }
      #expect(wrong == 0)
      #expect(throws: LogBox.Failure.tooLong) { try LogBox.size(for: largest - 3, as: purpose) }
      #expect(throws: LogBox.Failure.tooLong) {
        try LogBox.seal(Data(count: largest - 3), as: purpose, with: key)
      }
    }
  }

  @Test func contentComesBackUnchanged() throws {
    let all = pattern(512 * 1024)
    var random = Seeded(state: 934)
    let edges = [2, 8, 32, 128, 512].flatMap { size in
      (-2...2).map { size * 1024 - 4 + $0 }.filter { $0 <= 512 * 1024 - 4 }
    }
    let samples = (0..<40).map { _ in Int.random(in: 8192...(512 * 1024 - 4), using: &random) }
    try roundTrip(Array(0...8192) + edges + samples, of: all, as: upload)
    try roundTrip(Array(0...252), of: all, as: name)
    try roundTrip(Array(0...8188), of: all, as: widget)
  }

  private func roundTrip(_ lengths: [Int], of all: Data, as purpose: LogBox.Purpose) throws {
    var wrong: [Int] = []
    for length in lengths {
      let content = all.prefix(length)
      let box = try LogBox.seal(content, as: purpose, with: key)
      let size = try LogBox.size(for: length, as: purpose)
      if box.count != size + 29 || box.first != 1 { wrong.append(length) }
      if try LogBox.open(box, as: purpose, with: key) != content { wrong.append(length) }
    }
    #expect(wrong.isEmpty)
  }

  @Test func theSameContentNeverLooksTheSame() throws {
    let boxes = try (0..<2).map { _ in try LogBox.seal(Data(), as: name, with: key) }
    #expect(boxes[0] != boxes[1])
  }

  private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state ^ (state >> 32)
    }
  }
}
