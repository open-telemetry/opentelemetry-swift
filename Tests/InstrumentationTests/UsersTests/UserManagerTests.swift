/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Hash: Apache-2.0
 */

import Foundation
@testable import Users
import XCTest

final class UserManagerTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!

  override func setUpWithError() throws {
    try super.setUpWithError()
    suiteName = "UserManagerTests.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    super.tearDown()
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

  /// `UserDefaults` can call observers on the writing thread, so one that reads or sets the
  /// hash would deadlock if the write held a lock that it takes.
  func testCodeRunByTheStorageWriteCanReadAndSetTheHash() throws {
    let reentrant = try XCTUnwrap(ReentrantUserDefaults(suiteName: suiteName))
    let manager = UserManager(userDefaults: reentrant)
    let seen = Recorder()
    reentrant.onNextSet = {
      seen.append(manager.userHash)
      manager.setUserHash("user-2")
    }

    manager.setUserHash("user-1")

    XCTAssertEqual(seen.values, ["user-1"])
    XCTAssertEqual(manager.userHash, "user-2")
    XCTAssertEqual(reentrant.string(forKey: UserManager.defaultStorageKey), "user-2")
  }

  func testConcurrentChangesLeaveMemoryAndStorageInAgreement() {
    let manager = UserManager(userDefaults: defaults)
    DispatchQueue.concurrentPerform(iterations: 200) { manager.setUserHash("user-\($0)") }

    XCTAssertEqual(defaults.string(forKey: UserManager.defaultStorageKey), manager.userHash)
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
      manager.setUserHashRaw(identifiers)

      let stored = String(describing: defaults.persistentDomain(forName: suiteName) ?? [:])
      XCTAssertTrue(stored.contains(manager.userHash))
      for identifier in identifiers {
        XCTAssertFalse(stored.contains(identifier))
        XCTAssertFalse(manager.userHash.contains(identifier))
      }
    }

    func testAnAppKeyGivesTheSameHashOnEveryInstallation() throws {
      let other = try otherInstallation()
      XCTAssertEqual(hash(identifiers), hash(identifiers, hashKey: appKey, defaults: other))
    }

    func testWithoutAnAppKeyEachInstallationHashesDifferently() throws {
      let other = try otherInstallation()
      XCTAssertNotEqual(hash(identifiers, hashKey: nil), hash(identifiers, hashKey: nil, defaults: other))
    }

    func testAnEmptyAppKeyCountsAsNone() throws {
      let other = try otherInstallation()
      XCTAssertNotEqual(hash(identifiers, hashKey: Data()), hash(identifiers, hashKey: Data(), defaults: other))
    }

    func testTheInstallationKeySurvivesARestartAndAReset() {
      let first = hash(identifiers, hashKey: nil)
      let manager = UserManager(userDefaults: defaults)
      manager.reset()
      manager.setUserHashRaw(identifiers)

      XCTAssertEqual(manager.userHash, first)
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
      manager.setUserHashRaw([])
      manager.setUserHashRaw(["", ""])

      XCTAssertEqual(manager.userHash, original)
    }

    private func hash(_ identifiers: [String], hashKey: Data? = Data("app-key".utf8), defaults: UserDefaults? = nil) -> String {
      let manager = UserManager(hashKey: hashKey, userDefaults: defaults ?? self.defaults)
      manager.setUserHashRaw(identifiers)
      return manager.userHash
    }

    private func otherInstallation() throws -> UserDefaults {
      let name = "UserManagerTests.\(UUID().uuidString)"
      let other = try XCTUnwrap(UserDefaults(suiteName: name))
      addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
      return other
    }
  #endif

  private func assertRandomHash(_ hash: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertNotNil(hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression), hash, file: file, line: line)
  }
}

final class UserManagerProviderTests: XCTestCase {
  func testReturnsTheRegisteredManager() throws {
    let previous = UserManagerProvider.getInstance()
    defer { UserManagerProvider.register(userManager: previous) }
    let suiteName = "UserManagerProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let manager = UserManager(userDefaults: defaults)

    UserManagerProvider.register(userManager: manager)

    XCTAssertTrue(UserManagerProvider.getInstance() === manager)
  }

  func testReturnsTheSameManagerEachTime() {
    XCTAssertTrue(UserManagerProvider.getInstance() === UserManagerProvider.getInstance())
  }
}

private final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var _values: [String] = []

  var values: [String] { lock.withLock { _values } }

  func append(_ value: String) {
    lock.withLock { _values.append(value) }
  }
}

/// Runs a block after a write, on the writing thread, as a `UserDefaults` observer can.
private final class ReentrantUserDefaults: UserDefaults, @unchecked Sendable {
  var onNextSet: (() -> Void)?

  override func set(_ value: Any?, forKey defaultName: String) {
    super.set(value, forKey: defaultName)
    let block = onNextSet
    onNextSet = nil
    block?()
  }
}
