/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
@testable import Users
import XCTest

final class UserManagerTests: XCTestCase {
  private var defaults: HookedUserDefaults!

  override func setUpWithError() throws {
    try super.setUpWithError()
    defaults = try makeDefaults()
  }

  func testGeneratesARandomHashAndStoresIt() {
    let manager = UserManager(userDefaults: defaults)

    assertRandomHash(manager.userHash)
    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), manager.userHash)
  }

  func testALaterManagerRestoresTheStoredHash() {
    let first = UserManager(userDefaults: defaults)

    XCTAssertEqual(UserManager(userDefaults: defaults).userHash, first.userHash)
  }

  func testAnEmptyStoredHashIsReplaced() {
    defaults.set("", forKey: UserManager.defaultStorageKey)

    assertRandomHash(UserManager(userDefaults: defaults).userHash)
  }

  func testStorageKeysAreIndependent() {
    let first = UserManager(userDefaults: defaults, storageKey: "first")
    let second = UserManager(userDefaults: defaults, storageKey: "second")

    XCTAssertNotEqual(first.userHash, second.userHash)
  }

  func testSetReplacesAndStoresTheHash() {
    let manager = UserManager(userDefaults: defaults)
    manager.setUserHash("user-1")

    XCTAssertEqual(manager.userHash, "user-1")
    XCTAssertEqual(UserManager(userDefaults: defaults).userHash, "user-1")
  }

  func testSettingAnEmptyHashChangesNothing() {
    let manager = UserManager(userDefaults: defaults)
    let original = manager.userHash
    manager.setUserHash("")

    XCTAssertEqual(manager.userHash, original)
    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), original)
  }

  func testResetGeneratesAndStoresANewHash() {
    let manager = UserManager(userDefaults: defaults)
    manager.setUserHash("user-1")
    manager.reset()

    assertRandomHash(manager.userHash)
    XCTAssertEqual(UserManager(userDefaults: defaults).userHash, manager.userHash)
  }

  func testEachChangePostsOneNotification() {
    let manager = UserManager(userDefaults: defaults)
    let seen = Recorder()
    let observer = NotificationCenter.default.addObserver(
      forName: UserManager.didChangeNotification, object: manager, queue: nil
    ) { _ in seen.append(manager.userHash) }
    defer { NotificationCenter.default.removeObserver(observer) }

    manager.setUserHash("user-1")
    manager.setUserHash("user-1")
    manager.setUserHash("")
    manager.setUserHash("user-2")

    XCTAssertEqual(seen.values, ["user-1", "user-2"])
  }

  func testAStoredValueOfAnotherTypeIsReplaced() {
    defaults.set(42, forKey: UserManager.defaultStorageKey)

    assertRandomHash(UserManager(userDefaults: defaults).userHash)
  }

  func testSettingTheCurrentHashOverwritesAnotherManagersValue() {
    let manager = UserManager(userDefaults: defaults)
    manager.setUserHash("user-1")
    UserManager(userDefaults: defaults).reset()
    manager.setUserHash("user-1")

    XCTAssertEqual(UserManager(userDefaults: defaults).userHash, "user-1")
  }

  // MARK: - Code that a storage write runs

  func testItCanReadAndSetTheHashOnTheSameThread() {
    let manager = UserManager(userDefaults: defaults)
    let seen = Recorder()
    defaults.onNextSet = {
      seen.append(manager.userHash)
      manager.setUserHash("user-2")
    }

    manager.setUserHash("user-1")

    XCTAssertEqual(seen.values, ["user-1"])
    XCTAssertEqual(manager.userHash, "user-2")
    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), "user-2")
  }

  /// A write on one thread can wait for another, as an observer on the main queue does. A call on
  /// that other thread must not wait for the write.
  func testItCanWaitForAnotherThreadThatSetsTheHash() {
    let manager = UserManager(userDefaults: defaults)
    let otherCallReturned = DispatchSemaphore(value: 0)
    let writeFinished = expectation(description: "the first write did not wait for ever")
    let outcome = Recorder()
    defaults.onNextSet = {
      DispatchQueue.global().async {
        manager.setUserHash("user-2")
        otherCallReturned.signal()
      }
      outcome.append(otherCallReturned.wait(timeout: .now() + 5) == .success ? "returned" : "deadlocked")
    }
    DispatchQueue.global().async {
      manager.setUserHash("user-1")
      writeFinished.fulfill()
    }

    wait(for: [writeFinished], timeout: 10)
    XCTAssertEqual(outcome.values, ["returned"])
    XCTAssertEqual(manager.userHash, "user-2")
    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), "user-2")
  }

  func testConcurrentChangesLeaveMemoryAndStorageInAgreement() {
    let manager = UserManager(userDefaults: defaults)
    DispatchQueue.concurrentPerform(iterations: 200) { manager.setUserHash("user-\($0)") }

    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), manager.userHash)
  }

  func testEachConcurrentChangePostsOneNotification() {
    let manager = UserManager(userDefaults: defaults)
    let posted = recordNotifications(from: manager)
    DispatchQueue.concurrentPerform(iterations: 200) { manager.setUserHash("user-\($0)") }

    XCTAssertEqual(posted.values.count, 200)
  }

  func testConcurrentSetsOfOneHashPostOneNotification() {
    for round in 0 ..< 500 {
      let manager = UserManager(userDefaults: defaults)
      let posted = recordNotifications(from: manager)
      performTogether(threads: 4) { manager.setUserHash("user-\(round)") }

      XCTAssertEqual(posted.values, ["user-\(round)"])
    }
  }

  func testConcurrentResetsLeaveMemoryAndStorageInAgreement() {
    let manager = UserManager(userDefaults: defaults)
    let posted = recordNotifications(from: manager)
    DispatchQueue.concurrentPerform(iterations: 200) { _ in manager.reset() }

    assertRandomHash(manager.userHash)
    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), manager.userHash)
    XCTAssertEqual(posted.values.count, 200)
  }

  // MARK: - Raw identifiers

  #if canImport(CryptoKit)
    private let appKey = Data("app-key".utf8)
    private let identifiers = ["account-1", "ada@example.com"]

    /// Expected value computed independently, with Python's `hmac`.
    func testRawIdentifiersHashToAKnownHMAC() {
      XCTAssertEqual(hash(identifiers), "37380a703a390f8bbc1782cc6665c86e72416f93d0d998cb53cdf24b34bbef1e")
    }

    func testNoRawIdentifierIsStored() {
      let manager = UserManager(userDefaults: defaults)
      manager.setRawUserHash(identifiers)

      let stored = String(describing: defaults.persistentDomain(forName: defaults.name) ?? [:]) + String(describing: UserDefaults.standard.dictionaryRepresentation())
      XCTAssertTrue(stored.contains(manager.userHash))
      for identifier in identifiers {
        XCTAssertFalse(stored.contains(identifier))
        XCTAssertFalse(manager.userHash.contains(identifier))
      }
    }

    func testAnAppKeyGivesTheSameHashOnEveryInstallation() throws {
      let other = try makeDefaults()
      XCTAssertEqual(hash(identifiers), hash(identifiers, hashKey: appKey, defaults: other))
    }

    func testWithoutAnAppKeyEachInstallationHashesDifferently() throws {
      let other = try makeDefaults()
      XCTAssertNotEqual(hash(identifiers, hashKey: nil), hash(identifiers, hashKey: nil, defaults: other))
    }

    func testAnEmptyAppKeyCountsAsNone() throws {
      let other = try makeDefaults()
      XCTAssertNotEqual(hash(identifiers, hashKey: Data()), hash(identifiers, hashKey: Data(), defaults: other))
    }

    func testTheInstallationKeySurvivesARestartAndAReset() {
      let first = hash(identifiers, hashKey: nil)
      let manager = UserManager(userDefaults: defaults)
      manager.reset()
      manager.setRawUserHash(identifiers)

      XCTAssertEqual(manager.userHash, first)
    }

    func testConcurrentFirstUsesShareOneInstallationKey() {
      let identifiers = identifiers
      for _ in 0 ..< 50 {
        let manager = UserManager(userDefaults: defaults)
        defaults.removeObject(forKey: manager.installationKeyStorageKey)
        let seen = Recorder()
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
          manager.setRawUserHash(identifiers)
          seen.append(manager.userHash)
        }
        XCTAssertEqual(Set(seen.values).count, 1)
      }
    }

    func testTheInstallationKeySurvivesResetsDuringItsFirstUse() {
      let identifiers = identifiers
      for _ in 0 ..< 50 {
        let manager = UserManager(userDefaults: defaults)
        defaults.removeObject(forKey: manager.installationKeyStorageKey)
        DispatchQueue.concurrentPerform(iterations: 16) {
          if $0.isMultiple(of: 2) {
            manager.setRawUserHash(identifiers)
          } else {
            manager.reset()
          }
        }
        XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), manager.userHash)
        manager.setRawUserHash(identifiers)

        XCTAssertEqual(manager.userHash, hash(identifiers, hashKey: nil))
      }
    }

    func testAMalformedInstallationKeyIsReplaced() {
      let key = UserManager(userDefaults: defaults).installationKeyStorageKey
      defaults.set(Data([1]), forKey: key)
      _ = hash(identifiers, hashKey: nil)

      XCTAssertEqual((defaults.object(forKey: key) as? Data)?.count, 32)
    }

    func testOrderAndBoundariesChangeTheHash() {
      XCTAssertNotEqual(hash(["a", "b"]), hash(["b", "a"]))
      XCTAssertNotEqual(hash(["ab", "c"]), hash(["a", "bc"]))
      XCTAssertNotEqual(hash(["a"]), hash(["a", ""]))
    }

    func testCanonicallyEqualIdentifiersHashAlike() {
      XCTAssertEqual(hash(["caf\u{E9}"]), hash(["cafe\u{301}"]))
    }

    func testNoRawIdentifiersChangeNothing() {
      let manager = UserManager(userDefaults: defaults)
      let original = manager.userHash
      manager.setRawUserHash([])
      manager.setRawUserHash(["", ""])

      XCTAssertEqual(manager.userHash, original)
    }

    private func hash(_ identifiers: [String], hashKey: Data? = Data("app-key".utf8), defaults: UserDefaults? = nil) -> String {
      let manager = UserManager(hashKey: hashKey, userDefaults: defaults ?? self.defaults)
      manager.setRawUserHash(identifiers)
      return manager.userHash
    }
  #endif

  /// Runs `block` on threads that start it at the same moment, for a race too short for
  /// `concurrentPerform` to hit. Each waits for the rest, so each needs a thread of its own.
  private func performTogether(threads: Int, _ block: @escaping @Sendable () -> Void) {
    let arrived = Recorder()
    let finished = DispatchGroup()
    for _ in 0 ..< threads {
      finished.enter()
      Thread.detachNewThread {
        arrived.append("")
        while arrived.values.count < threads {}
        block()
        finished.leave()
      }
    }
    finished.wait()
  }

  private func recordNotifications(from manager: UserManager) -> Recorder {
    let posted = Recorder()
    let observer = NotificationCenter.default.addObserver(
      forName: UserManager.didChangeNotification, object: manager, queue: nil
    ) { _ in posted.append(manager.userHash) }
    addTeardownBlock { NotificationCenter.default.removeObserver(observer) }
    return posted
  }

  private func assertRandomHash(_ hash: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertNotNil(hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression), hash, file: file, line: line)
  }
}

final class UserManagerProviderTests: XCTestCase {
  private var previous: UserManager?

  override func setUp() {
    super.setUp()
    previous = UserManagerProvider.holder.replace(with: nil)
  }

  override func tearDown() {
    UserManagerProvider.holder.replace(with: previous)
    super.tearDown()
  }

  func testReturnsTheRegisteredManager() throws {
    let manager = UserManager(userDefaults: try makeDefaults())

    UserManagerProvider.register(userManager: manager)

    XCTAssertTrue(UserManagerProvider.getInstance() === manager)
  }

  func testReturnsTheSameManagerEachTime() {
    XCTAssertTrue(UserManagerProvider.getInstance() === UserManagerProvider.getInstance())
  }

  func testKeepsTheManagerItCreates() throws {
    let defaults = try makeDefaults()
    let holder = makeHolder(defaults)
    let manager = holder.getInstance()

    XCTAssertTrue(holder.getInstance() === manager)
    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), manager.userHash)
  }

  func testConcurrentFirstUsesShareAndStoreOneManager() throws {
    let defaults = try makeDefaults()
    let holder = makeHolder(defaults)
    let seen = Recorder()
    DispatchQueue.concurrentPerform(iterations: 64) { _ in seen.append(holder.getInstance().userHash) }

    XCTAssertEqual(Set(seen.values), [holder.getInstance().userHash])
    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), holder.getInstance().userHash)
  }

  /// Every caller gets the registered manager or the one default, which is stored only if a caller
  /// got it. The registered manager is the one that stays.
  func testARegistrationDuringConcurrentFirstUsesWins() throws {
    for _ in 0 ..< 50 {
      let defaults = try makeDefaults()
      let holder = makeHolder(defaults)
      let registered = UserManager(userDefaults: try makeDefaults())
      let seen = Recorder()
      DispatchQueue.concurrentPerform(iterations: 16) {
        if $0 == 4 {
          holder.replace(with: registered)
        } else {
          seen.append(holder.getInstance().userHash)
        }
      }

      XCTAssertTrue(holder.getInstance() === registered)
      let stored = defaults.string(forKey: UserManager.defaultStorageKey)
      XCTAssertEqual(Set(seen.values).subtracting([registered.userHash]), Set([stored].compactMap { $0 }))
    }
  }

  /// A processor asks for the manager at each span, so a storage observer that starts one does too.
  func testCodeRunByTheFirstStorageWriteCanAskForTheManager() throws {
    let defaults = try makeDefaults()
    let holder = makeHolder(defaults)
    let seen = Recorder()
    defaults.onNextSet = { seen.append(holder.getInstance().userHash) }
    let returned = expectation(description: "getInstance did not deadlock")
    DispatchQueue.global().async {
      seen.append(holder.getInstance().userHash)
      returned.fulfill()
    }

    wait(for: [returned], timeout: 5)
    XCTAssertEqual(seen.values.count, 2)
    XCTAssertEqual(Set(seen.values).count, 1)
  }

  private func makeHolder(_ defaults: HookedUserDefaults) -> UserManagerHolder {
    nonisolated(unsafe) let defaults = defaults
    return UserManagerHolder {
      UserManager(unstoredWithHashKey: nil, userDefaults: defaults, storageKey: UserManager.defaultStorageKey)
    }
  }
}

final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var _values: [String] = []

  var values: [String] { lock.withLock { _values } }

  func append(_ value: String) {
    lock.withLock { _values.append(value) }
  }
}

extension XCTestCase {
  func makeDefaults() throws -> HookedUserDefaults {
    let name = "UsersTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(HookedUserDefaults(name: name))
    addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
    return defaults
  }
}

/// Runs a block after a write, on the writing thread, as a `UserDefaults` observer can.
final class HookedUserDefaults: UserDefaults {
  let name: String
  private let lock = NSLock()
  private var _onNextSet: (() -> Void)?

  var onNextSet: (() -> Void)? {
    get { lock.withLock { _onNextSet } }
    set { lock.withLock { _onNextSet = newValue } }
  }

  init?(name: String) {
    self.name = name
    super.init(suiteName: name)
  }

  override func set(_ value: Any?, forKey defaultName: String) {
    super.set(value, forKey: defaultName)
    let block: (() -> Void)? = lock.withLock {
      defer { _onNextSet = nil }
      return _onNextSet
    }
    block?()
  }
}
