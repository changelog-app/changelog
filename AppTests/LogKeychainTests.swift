import Foundation
import Security
import Testing

struct LogKeychainTests {
  private enum Call { case copy, add, update }

  /// Keeps what it's given. Records a mistake for each iCloud call that doesn't ask for synced items.
  private final class PretendKeychain {
    private static let services = [
      "com.kivarsha.changelog.logkey": false, "com.kivarsha.changelog.logkey.icloud": true,
    ]
    var phone: Data?
    var iCloud: Data?
    var refusals: [Bool: [Call: OSStatus]] = [:]
    /// Runs before a call, like another process.
    var meanwhile: ((Call, _ synced: Bool) -> Void)?
    private(set) var added: [Bool: NSDictionary] = [:]
    private(set) var writes: [Bool] = []

    var calls: LogKeychain.Calls {
      LogKeychain.Calls(
        copy: { [self] query in
          guard let synced = place(query, .copy) else { return (errSecParam, nil) }
          if let refusal = refusals[synced]?[.copy] { return (refusal, nil) }
          let item = synced ? iCloud : phone
          return item.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
        },
        add: { [self] query in
          guard let synced = place(query, .add) else { return errSecParam }
          if let refusal = refusals[synced]?[.add] { return refusal }
          guard (synced ? iCloud : phone) == nil else { return errSecDuplicateItem }
          added[synced] = query as NSDictionary
          return write((query as NSDictionary)[kSecValueData], synced)
        },
        update: { [self] query, change in
          guard let synced = place(query, .update) else { return errSecParam }
          if let refusal = refusals[synced]?[.update] { return refusal }
          guard (synced ? iCloud : phone) != nil else { return errSecItemNotFound }
          #expect((change as NSDictionary).count == 1)
          return write((change as NSDictionary)[kSecValueData], synced)
        })
    }

    private func place(_ query: CFDictionary, _ call: Call) -> Bool? {
      let query = query as NSDictionary
      #expect(query[kSecClass] as? String == kSecClassGenericPassword as String)
      #expect(query[kSecAttrAccessGroup] == nil, "iOS refuses a group the signature doesn't allow")
      #expect(query[kSecAttrAccount] as? String == "00112233-4455-6677-8899-aabbccddeeff")
      let synced = query[kSecAttrService].flatMap { $0 as? String }.flatMap { Self.services[$0] }
      #expect(synced != nil)
      #expect(query[kSecAttrSynchronizable] as? Bool == synced)
      if let synced { meanwhile?(call, synced) }
      return synced
    }

    private func write(_ value: Any?, _ synced: Bool) -> OSStatus {
      if synced { iCloud = value as? Data } else { phone = value as? Data }
      writes.append(synced)
      return errSecSuccess
    }
  }

  private let store = PretendKeychain()
  private let key = LogKeySample.key
  private let right = LogKeySample.bytes
  private let wrong = Data(1..<33)

  private func keychain(eraseUnfinished: Bool = false) -> LogKeychain {
    LogKeychain(calls: store.calls, eraseUnfinished: { eraseUnfinished })
  }

  private func read(eraseUnfinished: Bool = false) -> Result<LogKey, LogKeychain.Failure> {
    let keychain = keychain(eraseUnfinished: eraseUnfinished)
    return Result { () throws(LogKeychain.Failure) in
      try keychain.read(for: key.logID, check: key.check)
    }
  }

  private func repair(eraseUnfinished: Bool = false) {
    keychain(eraseUnfinished: eraseUnfinished).repairICloud(for: key.logID, check: key.check)
  }

  @Test func bothCopiesFit() {
    (store.phone, store.iCloud) = (right, right)
    #expect(read() == .success(key))
    repair()
    #expect(store.writes.isEmpty)
  }

  @Test func onlyThePhoneHasOne() {
    store.phone = right
    #expect(read() == .success(key))
    #expect(store.iCloud == nil)
    repair()
    #expect(store.iCloud == right)
    #expect(store.writes == [true])
    let accessible = store.added[true]?[kSecAttrAccessible] as? String
    #expect(accessible == kSecAttrAccessibleAfterFirstUnlock as String)
  }

  @Test func onlyICloudHasOne() {
    store.iCloud = right
    #expect(read() == .success(key))
    #expect(store.phone == right)
    #expect(store.writes == [false])
    let accessible = store.added[false]?[kSecAttrAccessible] as? String
    #expect(accessible == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
  }

  @Test func theFittingOneOfTwoWins() {
    (store.phone, store.iCloud) = (right, wrong)
    #expect(read() == .success(key))
    #expect(store.iCloud == wrong)
    repair()
    #expect(store.iCloud == right)

    (store.phone, store.iCloud) = (wrong, right)
    #expect(read() == .success(key))
    #expect((store.phone, store.iCloud) == (right, right))
  }

  @Test func noneFits() {
    for (phone, iCloud) in [(wrong, wrong), (wrong, nil), (nil, wrong), (Data(), Data(count: 33))] {
      (store.phone, store.iCloud) = (phone, iCloud)
      #expect(read() == .failure(.wrong))
      repair()
      #expect((store.phone, store.iCloud) == (phone, iCloud))
    }
    (store.phone, store.iCloud) = (nil, nil)
    #expect(read() == .failure(.missing))
    repair()
    #expect(store.writes.isEmpty)
  }

  @Test func beforeTheFirstUnlockIsNotMissing() {
    store.refusals = [
      false: [.copy: errSecInteractionNotAllowed], true: [.copy: errSecInteractionNotAllowed],
    ]
    #expect(read() == .failure(.notReadable))
    store.refusals[true] = nil
    #expect(read() == .failure(.notReadable))
    store.refusals = [true: [.copy: errSecInteractionNotAllowed]]
    #expect(read() == .failure(.notReadable))
    store.phone = right
    #expect(read() == .success(key))
    repair()
    #expect(store.writes.isEmpty)
  }

  @Test func iCloudFailuresAreNoError() {
    store.refusals = [true: [.copy: errSecNotAvailable]]
    #expect(read() == .failure(.missing))
    store.phone = right
    #expect(read() == .success(key))
    store.refusals = [true: [.add: errSecNotAvailable, .update: errSecNotAvailable]]
    repair()
    #expect(store.iCloud == nil)
    store.iCloud = wrong
    repair()
    #expect(store.iCloud == wrong)
    #expect(read() == .success(key))
  }

  @Test func savingReplacesAnotherKeyAndTellsAFailure() throws {
    try keychain().save(key)
    #expect(store.phone == right)
    try keychain().save(key)
    #expect(store.writes == [false])
    store.phone = wrong
    try keychain().save(key)
    #expect(store.phone == right)
    #expect(store.iCloud == nil)

    store.phone = nil
    store.refusals = [false: [.add: errSecNotAvailable]]
    #expect(throws: LogKeychain.Failure.notSaved) { try keychain().save(key) }
    (store.phone, store.refusals) = (wrong, [false: [.update: errSecNotAvailable]])
    #expect(throws: LogKeychain.Failure.notSaved) { try keychain().save(key) }
    #expect(store.phone == wrong)
    // Added, but it can't be read back.
    (store.phone, store.refusals) = (nil, [false: [.copy: errSecInteractionNotAllowed]])
    #expect(throws: LogKeychain.Failure.notSaved) { try keychain().save(key) }
  }

  @Test func aCopyThatCannotBeSavedStillReads() {
    store.iCloud = right
    store.refusals = [false: [.add: errSecNotAvailable]]
    #expect(read() == .success(key))
    #expect(store.phone == nil)
  }

  @Test func anotherProcessChangesItInBetween() throws {
    // There when adding, gone when looking or updating.
    for call in [Call.copy, .update] {
      store.phone = wrong
      store.meanwhile = { [store] current, _ in
        guard current == call else { return }
        store.meanwhile = nil
        store.phone = nil
      }
      try keychain().save(key)
      #expect(store.phone == right)
    }
    // Another key right after the write.
    var updated = false
    store.phone = wrong
    store.meanwhile = { [store, wrong] current, _ in
      if updated, current == .copy { store.phone = wrong }
      if current == .update { updated = true }
    }
    #expect(throws: LogKeychain.Failure.notSaved) { try keychain().save(key) }
  }

  @Test(arguments: [true, false])
  func iCloudFillsWhileAdding(fits: Bool) {
    store.phone = right
    store.meanwhile = { [store, right, wrong] call, synced in
      if call == .add, synced { store.iCloud = fits ? right : wrong }
    }
    repair()
    #expect(store.iCloud == right)
    #expect(store.writes == (fits ? [] : [true]))
  }

  @Test func anUnfinishedEraseWritesNothing() {
    store.iCloud = right
    #expect(read(eraseUnfinished: true) == .success(key))
    #expect(throws: LogKeychain.Failure.notSaved) { try keychain(eraseUnfinished: true).save(key) }
    #expect(store.phone == nil)
    (store.phone, store.iCloud) = (right, nil)
    repair(eraseUnfinished: true)
    store.iCloud = wrong
    repair(eraseUnfinished: true)
    #expect(store.writes.isEmpty)
  }
}
