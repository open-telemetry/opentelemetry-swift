import SharedTestUtils
import XCTest
@testable import Sessions

final class SessionStoreTests: XCTestCase {
  private var suiteName: String!
  private var userDefaults: UserDefaults!
  private var persistence: UserDefaultsSessionPersistence!
  private var store: SessionStore!

  override func setUp() {
    super.setUp()
    suiteName = "io.opentelemetry.session-tests.\(UUID().uuidString)"
    userDefaults = UserDefaults(suiteName: suiteName)
    userDefaults.removePersistentDomain(forName: suiteName)
    persistence = UserDefaultsSessionPersistence(userDefaults: userDefaults, namespace: "test-session")
    store = SessionStore(persistence: persistence)
  }

  override func tearDown() {
    store.teardown()
    userDefaults.removePersistentDomain(forName: suiteName)
    store = nil
    persistence = nil
    userDefaults = nil
    suiteName = nil
    super.tearDown()
  }

  func testSaveAndLoadSession() {
    let session = Session(
      id: "test-session-123",
      expireTime: Date(timeIntervalSinceNow: 1800),
      startTime: Date(timeIntervalSinceNow: -300),
      maxLifetime: 4 * 60 * 60
    )

    store.scheduleSave(session: session)

    XCTAssertEqual(store.load()?.session, session)
  }

  func testLoadSessionWhenNothingSaved() {
    XCTAssertNil(store.load())
  }

  func testLoadSessionMissingId() {
    userDefaults.set(Date(), forKey: persistence.expireTimeKey)
    userDefaults.set(Date(), forKey: persistence.startTimeKey)
    userDefaults.set(1800, forKey: persistence.sessionTimeoutKey)

    XCTAssertNil(store.load())
  }

  func testLoadSessionMissingExpiry() {
    userDefaults.set("test-id", forKey: persistence.idKey)
    userDefaults.set(Date(), forKey: persistence.startTimeKey)
    userDefaults.set(1800, forKey: persistence.sessionTimeoutKey)

    XCTAssertNil(store.load())
  }

  func testLoadSessionMissingStartTime() {
    userDefaults.set("test-id", forKey: persistence.idKey)
    userDefaults.set(Date(), forKey: persistence.expireTimeKey)
    userDefaults.set(1800, forKey: persistence.sessionTimeoutKey)

    XCTAssertNil(store.load())
  }

  func testSaveOverwritesPreviousSession() {
    let session1 = Session(id: "session-1", expireTime: Date(), startTime: Date())
    let session2 = Session(id: "session-2", expireTime: Date(timeIntervalSinceNow: 1800), startTime: Date())

    store.saveImmediately(session: session1)
    XCTAssertEqual(store.load()?.session.id, "session-1")

    store.saveImmediately(session: session2)
    XCTAssertEqual(store.load()?.session.id, "session-2")
  }

  func testConcurrentSaveAndLoadReturnsCompleteSession() throws {
    let first = Session(
      id: "session-1",
      expireTime: Date(timeIntervalSince1970: 1_000),
      previousId: "previous-1",
      startTime: Date(timeIntervalSince1970: 100),
      sessionTimeout: 900,
      maxLifetime: 1_800
    )
    let second = Session(
      id: "session-2",
      expireTime: Date(timeIntervalSince1970: 2_000),
      previousId: "previous-2",
      startTime: Date(timeIntervalSince1970: 200),
      sessionTimeout: 1_800,
      maxLifetime: nil
    )
    let store = try XCTUnwrap(store)
    let resultLock = NSLock()
    nonisolated(unsafe) var unexpectedSessions: [Session] = []

    DispatchQueue.concurrentPerform(iterations: 200) { index in
      if index.isMultiple(of: 2) {
        store.saveImmediately(session: index.isMultiple(of: 4) ? first : second)
      } else if let loaded = store.load()?.session, loaded != first, loaded != second {
        resultLock.withLock { unexpectedSessions.append(loaded) }
      }
    }

    XCTAssertTrue(unexpectedSessions.isEmpty)
  }

  func testRejectedImmediateWriteRetriesWithoutAnotherSaveCall() throws {
    let persistence = ToggleSessionPersistence(acceptsWrites: false)
    let store = SessionStore(persistence: persistence, saveInterval: 0.01)
    defer { store.teardown() }
    let session = Session(id: "retry-session", expireTime: Date(timeIntervalSinceNow: 1800))
    let retryAccepted = expectation(description: "Failed immediate write was retried")
    persistence.onWrite = { accepted in
      if accepted {
        retryAccepted.fulfill()
      }
    }

    store.saveImmediately(session: session)
    XCTAssertNil(persistence.read())

    persistence.acceptsWrites = true
    wait(for: [retryAccepted], timeout: 1)

    let data = try XCTUnwrap(persistence.read())
    let record = try PropertyListDecoder().decode(PersistedSessionRecord.self, from: data)
    XCTAssertEqual(record.session.id, session.id)
  }

  func testSaveWithoutMaxLifetimeClearsPreviousMaxLifetime() {
    let cappedSession = Session(
      id: "session-1",
      expireTime: Date(timeIntervalSinceNow: 1800),
      startTime: Date(),
      maxLifetime: 4 * 60 * 60
    )
    let uncappedSession = Session(
      id: "session-2",
      expireTime: Date(timeIntervalSinceNow: 1800),
      startTime: Date()
    )

    store.saveImmediately(session: cappedSession)
    XCTAssertEqual(store.load()?.session.maxLifetime, 4 * 60 * 60)

    store.saveImmediately(session: uncappedSession)
    XCTAssertNil(store.load()?.session.maxLifetime)
  }

  func testStoreKeys() {
    let defaultPersistence = UserDefaultsSessionPersistence()
    XCTAssertEqual(defaultPersistence.recordKey, "otel-session-record")
    XCTAssertEqual(defaultPersistence.idKey, "otel-session-id")
    XCTAssertEqual(defaultPersistence.expireTimeKey, "otel-session-expire-time")
    XCTAssertEqual(defaultPersistence.startTimeKey, "otel-session-start-time")
    XCTAssertEqual(defaultPersistence.previousIdKey, "otel-session-previous-id")
    XCTAssertEqual(defaultPersistence.sessionTimeoutKey, "otel-session-timeout")
    XCTAssertEqual(defaultPersistence.maxLifetimeKey, "otel-session-max-lifetime")
  }

  func testSaveAndLoadSessionWithPreviousId() {
    let session = Session(
      id: "current-session-123",
      expireTime: Date(timeIntervalSinceNow: 1800),
      previousId: "previous-session-456",
      startTime: Date()
    )

    store.scheduleSave(session: session)

    XCTAssertEqual(store.load()?.session, session)
  }

  func testScheduleSaveImmediatelySavesFirstSession() throws {
    let session = Session(id: "test-session", expireTime: Date(timeIntervalSinceNow: 1800), startTime: Date())

    store.scheduleSave(session: session)

    let record = try decodeRecord()
    XCTAssertEqual(record.session.id, session.id)
  }

  func testTeardownClearsUserDefaults() {
    let session = Session(
      id: "test-session",
      expireTime: Date(timeIntervalSinceNow: 1800),
      previousId: "previous-session",
      startTime: Date(),
      maxLifetime: 7200
    )
    store.saveImmediately(session: session)
    XCTAssertNotNil(persistence.read())
    userDefaults.set(session.id, forKey: persistence.idKey)
    userDefaults.set(session.expireTime, forKey: persistence.expireTimeKey)
    userDefaults.set(session.startTime, forKey: persistence.startTimeKey)
    userDefaults.set(session.previousId, forKey: persistence.previousIdKey)
    userDefaults.set(session.sessionTimeout, forKey: persistence.sessionTimeoutKey)
    userDefaults.set(session.maxLifetime, forKey: persistence.maxLifetimeKey)
    for key in [persistence.idKey, persistence.expireTimeKey, persistence.startTimeKey,
                persistence.previousIdKey, persistence.sessionTimeoutKey, persistence.maxLifetimeKey] {
      XCTAssertNotNil(userDefaults.object(forKey: key), key)
    }

    store.teardown()

    XCTAssertNil(persistence.read())
    XCTAssertNil(userDefaults.object(forKey: persistence.idKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.expireTimeKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.startTimeKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.previousIdKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.sessionTimeoutKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.maxLifetimeKey))
  }

  func testTeardownInvalidatesTimer() {
    let session1 = Session(id: "test-session", expireTime: Date(timeIntervalSinceNow: 1800), startTime: Date())
    store.scheduleSave(session: session1)
    store.teardown()

    let session2 = Session(id: "test-session-2", expireTime: Date(timeIntervalSinceNow: 1800), startTime: Date())
    store.scheduleSave(session: session2)

    XCTAssertEqual(store.load()?.session.id, session2.id)
  }

  func testClearRemovesVersionedAndLegacySession() {
    let session = Session(
      id: "ended-session",
      expireTime: Date(timeIntervalSinceNow: 1800),
      previousId: "previous-session",
      maxLifetime: 7200
    )
    store.saveImmediately(session: session)
    XCTAssertNotNil(persistence.read())
    userDefaults.set(session.id, forKey: persistence.idKey)
    userDefaults.set(session.expireTime, forKey: persistence.expireTimeKey)
    userDefaults.set(session.startTime, forKey: persistence.startTimeKey)
    userDefaults.set(session.previousId, forKey: persistence.previousIdKey)
    userDefaults.set(session.sessionTimeout, forKey: persistence.sessionTimeoutKey)
    userDefaults.set(session.maxLifetime, forKey: persistence.maxLifetimeKey)
    for key in [persistence.idKey, persistence.expireTimeKey, persistence.startTimeKey,
                persistence.previousIdKey, persistence.sessionTimeoutKey, persistence.maxLifetimeKey] {
      XCTAssertNotNil(userDefaults.object(forKey: key), key)
    }

    store.clear()

    XCTAssertNil(persistence.read())
    for key in [persistence.idKey, persistence.expireTimeKey, persistence.startTimeKey,
                persistence.previousIdKey, persistence.sessionTimeoutKey, persistence.maxLifetimeKey] {
      XCTAssertNil(userDefaults.object(forKey: key), key)
    }
    XCTAssertNil(store.load())
  }

  func testRejectedClearRetriesWithoutRestoringEndedOrPendingSession() {
    let persistence = RejectingClearSessionPersistence()
    let store = SessionStore(persistence: persistence, saveInterval: 0.01)
    defer {
      persistence.onClear = nil
      store.teardown()
    }
    let saved = Session(id: "ended-session", expireTime: Date(timeIntervalSinceNow: 1800))
    let pending = Session(id: "pending-session", expireTime: Date(timeIntervalSinceNow: 1800))
    store.scheduleSave(session: saved)
    store.scheduleSave(session: pending)
    let retryAccepted = expectation(description: "Rejected clear was retried")
    persistence.onClear = { accepted in
      if accepted {
        retryAccepted.fulfill()
      }
    }

    store.clear()

    XCTAssertNotNil(persistence.read())
    XCTAssertNil(store.load())
    persistence.acceptsClears = true
    wait(for: [retryAccepted], timeout: 1)
    XCTAssertNil(persistence.read())
    XCTAssertNil(store.load())
    XCTAssertGreaterThanOrEqual(persistence.clearCount, 2)
  }

  func testNewSaveSupersedesRejectedClear() throws {
    for saveImmediately in [true, false] {
      let persistence = RejectingClearSessionPersistence()
      let store = SessionStore(persistence: persistence, saveInterval: 0.01)
      defer { store.teardown() }
      store.saveImmediately(session: Session(id: "ended-session", expireTime: Date(timeIntervalSinceNow: 1800)))
      store.clear()
      let replacement = Session(id: "replacement-session", expireTime: Date(timeIntervalSinceNow: 1800))

      persistence.acceptsClears = true
      if saveImmediately {
        store.saveImmediately(session: replacement)
      } else {
        store.scheduleSave(session: replacement)
      }
      // A scheduled save is written by the store's timer on the main run loop, which can take longer
      // than the timer interval on a loaded machine, so wait for the write instead of a fixed time.
      wait(timeout: 5, interval: 0.01) {
        guard let data = persistence.read(),
              let record = try? PropertyListDecoder().decode(PersistedSessionRecord.self, from: data) else {
          return false
        }
        return record.session.value == replacement
      }
      // Then give a pending clear retry time to fire; it must not remove the replacement.
      let timerDeadline = expectation(description: "Passed the clear retry deadline")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { timerDeadline.fulfill() }
      wait(for: [timerDeadline], timeout: 1)

      let data = try XCTUnwrap(persistence.read())
      let record = try PropertyListDecoder().decode(PersistedSessionRecord.self, from: data)
      XCTAssertEqual(record.session.value, replacement)
      XCTAssertEqual(persistence.clearCount, 1)
    }
  }

  func testLoadSessionWithCorruptedId() {
    userDefaults.set(["invalid": "id"], forKey: persistence.idKey)
    userDefaults.set(Date(), forKey: persistence.expireTimeKey)
    userDefaults.set(Date(), forKey: persistence.startTimeKey)
    userDefaults.set(1800.0, forKey: persistence.sessionTimeoutKey)

    XCTAssertNil(store.load())
  }

  func testLoadSessionWithCorruptedExpireTime() {
    userDefaults.set("test-id", forKey: persistence.idKey)
    userDefaults.set("invalid-date", forKey: persistence.expireTimeKey)
    userDefaults.set(Date(), forKey: persistence.startTimeKey)
    userDefaults.set(1800.0, forKey: persistence.sessionTimeoutKey)

    XCTAssertNil(store.load())
  }

  func testLoadSessionWithCorruptedStartTime() {
    userDefaults.set("test-id", forKey: persistence.idKey)
    userDefaults.set(Date(), forKey: persistence.expireTimeKey)
    userDefaults.set("invalid-date", forKey: persistence.startTimeKey)
    userDefaults.set(1800.0, forKey: persistence.sessionTimeoutKey)

    XCTAssertNil(store.load())
  }

  func testLoadSessionWithCorruptedTimeout() {
    userDefaults.set("test-id", forKey: persistence.idKey)
    userDefaults.set(Date(), forKey: persistence.expireTimeKey)
    userDefaults.set(Date(), forKey: persistence.startTimeKey)
    userDefaults.set("invalid-timeout", forKey: persistence.sessionTimeoutKey)

    XCTAssertNil(store.load())
  }

  func testLoadSessionMissingTimeout() {
    userDefaults.set("test-id", forKey: persistence.idKey)
    userDefaults.set(Date(), forKey: persistence.expireTimeKey)
    userDefaults.set(Date(), forKey: persistence.startTimeKey)

    XCTAssertNil(store.load())
  }

  func testScheduleSaveWithSameSession() throws {
    let session = Session(id: "session-1", expireTime: Date(), startTime: Date())
    store.scheduleSave(session: session)
    let firstRecord = try XCTUnwrap(persistence.read())

    store.scheduleSave(session: session)

    XCTAssertEqual(persistence.read(), firstRecord)
  }

  func testScheduleSaveWithExistingTimer() throws {
    let session1 = Session(id: "session-1", expireTime: Date(), startTime: Date())
    let session2 = Session(id: "session-2", expireTime: Date(), startTime: Date())
    store.scheduleSave(session: session1)

    store.scheduleSave(session: session2)

    XCTAssertEqual(try decodeRecord().session.id, session1.id)
  }

  func testWritesOneVersionedRecord() throws {
    let session = Session(
      id: "one-record",
      expireTime: Date(timeIntervalSinceNow: 1800),
      previousId: "previous",
      startTime: Date(),
      maxLifetime: 7200
    )

    store.saveImmediately(session: session)

    let record = try decodeRecord()
    XCTAssertEqual(record.version, PersistedSessionRecord.currentVersion)
    XCTAssertEqual(record.session.value, session)
    XCTAssertNil(userDefaults.object(forKey: persistence.idKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.expireTimeKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.startTimeKey))
  }

  func testLoadMigratesLegacyKeysToVersionedRecord() throws {
    let startTime = Date(timeIntervalSinceNow: -300)
    let expireTime = Date(timeIntervalSinceNow: 1500)
    userDefaults.set("legacy-session", forKey: persistence.idKey)
    userDefaults.set("legacy-previous", forKey: persistence.previousIdKey)
    userDefaults.set(startTime, forKey: persistence.startTimeKey)
    userDefaults.set(expireTime, forKey: persistence.expireTimeKey)
    userDefaults.set(1800.0, forKey: persistence.sessionTimeoutKey)
    userDefaults.set(7200.0, forKey: persistence.maxLifetimeKey)

    let loadedSession = try XCTUnwrap(store.load())
    let session = Session(
      id: loadedSession.session.id,
      expireTime: loadedSession.session.expireTime,
      previousId: loadedSession.session.previousId,
      startTime: loadedSession.session.startTime,
      sessionTimeout: loadedSession.session.sessionTimeout,
      maxLifetime: loadedSession.session.maxLifetime,
      samplingDecision: .notSampled
    )
    store.migrate(loadedSession, to: session)

    XCTAssertEqual(loadedSession.source, .legacyKeys)
    XCTAssertEqual(session.id, "legacy-session")
    XCTAssertEqual(session.previousId, "legacy-previous")
    XCTAssertEqual(session.startTime, startTime)
    XCTAssertEqual(session.expireTime, expireTime)
    XCTAssertEqual(session.maxLifetime, 7200)
    XCTAssertEqual(try decodeRecord().session.value, session)
    XCTAssertNil(userDefaults.object(forKey: persistence.idKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.expireTimeKey))
    XCTAssertNil(userDefaults.object(forKey: persistence.startTimeKey))
  }

  func testUnknownFutureRecordIsPreservedAndBlocksWrites() throws {
    let session = Session(id: "future-session", expireTime: Date(timeIntervalSinceNow: 1800))
    let futureRecord = PersistedSessionRecord(
      version: PersistedSessionRecord.currentVersion + 1,
      session: PersistedSession(session: session)
    )
    let data = try PropertyListEncoder().encode(futureRecord)
    persistence.write(data)

    XCTAssertNil(store.load())
    XCTAssertEqual(persistence.read(), data)

    let replacement = Session(id: "replacement", expireTime: Date())
    store.saveImmediately(session: replacement)
    store.scheduleSave(session: replacement)

    XCTAssertEqual(persistence.read(), data)
  }

  func testClearPreservesUnknownFutureRecordAndWriteBlock() throws {
    let futureRecord = PersistedSessionRecord(
      version: PersistedSessionRecord.currentVersion + 1,
      session: PersistedSession(session: Session(id: "future-session", expireTime: Date(timeIntervalSinceNow: 1800)))
    )
    let data = try PropertyListEncoder().encode(futureRecord)
    persistence.write(data)
    XCTAssertNil(store.load())

    store.clear()

    XCTAssertEqual(persistence.read(), data)
    let replacement = Session(id: "replacement-session", expireTime: Date(timeIntervalSinceNow: 1800))
    store.saveImmediately(session: replacement)
    store.scheduleSave(session: replacement)
    XCTAssertEqual(persistence.read(), data)
  }

  func testCorruptedVersionedRecordIsClearedAndPersistenceResumes() throws {
    persistence.write(Data("not-a-property-list".utf8))

    XCTAssertNil(store.load())
    XCTAssertNil(persistence.read())

    store.saveImmediately(session: Session(id: "replacement", expireTime: Date()))
    XCTAssertEqual(try decodeRecord().session.id, "replacement")
  }

  func testCorruptedVersionedRecordFallsBackToLegacySession() throws {
    persistence.write(Data("not-a-property-list".utf8))
    let startTime = Date(timeIntervalSinceNow: -300)
    let expireTime = Date(timeIntervalSinceNow: 1500)
    userDefaults.set("legacy-session", forKey: persistence.idKey)
    userDefaults.set(startTime, forKey: persistence.startTimeKey)
    userDefaults.set(expireTime, forKey: persistence.expireTimeKey)
    userDefaults.set(1800.0, forKey: persistence.sessionTimeoutKey)

    let loadedSession = try XCTUnwrap(store.load())
    let session = Session(
      id: loadedSession.session.id,
      expireTime: loadedSession.session.expireTime,
      previousId: loadedSession.session.previousId,
      startTime: loadedSession.session.startTime,
      sessionTimeout: loadedSession.session.sessionTimeout,
      maxLifetime: loadedSession.session.maxLifetime,
      samplingDecision: .notSampled
    )
    store.migrate(loadedSession, to: session)

    XCTAssertEqual(loadedSession.source, .legacyKeys)
    XCTAssertEqual(session.id, "legacy-session")
    XCTAssertEqual(try decodeRecord().session.value, session)
    XCTAssertNil(userDefaults.object(forKey: persistence.idKey))
  }

  func testRejectedMigrationWriteRetriesWithoutAnotherSaveCall() throws {
    let persistence = ToggleSessionPersistence(acceptsWrites: true)
    XCTAssertTrue(persistence.write(SessionPersistenceFixtures.versionOne))
    let store = SessionStore(persistence: persistence, saveInterval: 0.01)
    defer { store.teardown() }
    let loadedSession = try XCTUnwrap(store.load())
    XCTAssertEqual(loadedSession.source, .version1)
    let legacySession = loadedSession.session
    let migratedSession = Session(
      id: legacySession.id,
      expireTime: legacySession.expireTime,
      previousId: legacySession.previousId,
      startTime: legacySession.startTime,
      sessionTimeout: legacySession.sessionTimeout,
      maxLifetime: legacySession.maxLifetime,
      samplingDecision: .sampled
    )
    let retryAccepted = expectation(description: "Failed migration was retried")
    persistence.onWrite = { accepted in
      if accepted {
        retryAccepted.fulfill()
      }
    }

    persistence.acceptsWrites = false
    store.migrate(loadedSession, to: migratedSession)
    XCTAssertEqual(persistence.read(), SessionPersistenceFixtures.versionOne)

    persistence.acceptsWrites = true
    wait(for: [retryAccepted], timeout: 1)

    let data = try XCTUnwrap(persistence.read())
    let record = try PropertyListDecoder().decode(PersistedSessionRecord.self, from: data)
    XCTAssertEqual(record.session.value, migratedSession)
  }

  func testTeardownOffTheMainThreadStopsTheRetryTimer() {
    let persistence = ToggleSessionPersistence(acceptsWrites: false)
    let store = SessionStore(persistence: persistence, saveInterval: 0.01)
    store.saveImmediately(session: Session(id: "retry-session", expireTime: Date(timeIntervalSinceNow: 1800)))
    let tornDown = expectation(description: "Tore the store down off the main thread")
    DispatchQueue.global().async {
      store.teardown()
      tornDown.fulfill()
    }
    wait(for: [tornDown], timeout: 1)

    let writesAfterTeardown = ConcurrentCounter()
    persistence.onWrite = { _ in writesAfterTeardown.increment() }
    persistence.acceptsWrites = true
    let retryDeadline = expectation(description: "Passed the retry deadline")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { retryDeadline.fulfill() }
    wait(for: [retryDeadline], timeout: 1)

    XCTAssertEqual(writesAfterTeardown.value, 0)
    XCTAssertNil(persistence.read())
  }

  func testATimerTheStoreNoLongerOwnsDoesNothingWhenItFires() {
    let persistence = ToggleSessionPersistence(acceptsWrites: true)
    let store = SessionStore(persistence: persistence, saveInterval: 30)
    store.saveImmediately(session: Session(id: "saved-session", expireTime: Date(timeIntervalSinceNow: 1800)))
    XCTAssertNotNil(persistence.read())

    // A clear is requested but not yet persisted by its caller, as SessionManager does under its lock.
    store.requestClear()
    let retiredTimer = Timer(timeInterval: 30, repeats: true) { _ in }
    defer { retiredTimer.invalidate() }
    store.savePendingSession(firedBy: retiredTimer)

    XCTAssertNotNil(persistence.read(), "A timer the store no longer owns must not persist the requested clear")
    store.persistRequestedChanges()
    XCTAssertNil(persistence.read())
  }

  func testClearCancelsPendingSamplingMigration() throws {
    let persistence = ToggleSessionPersistence(acceptsWrites: true)
    XCTAssertTrue(persistence.write(SessionPersistenceFixtures.versionOne))
    let store = SessionStore(persistence: persistence, saveInterval: 0.01)
    defer { store.teardown() }
    let loaded = try XCTUnwrap(store.load())
    persistence.acceptsWrites = false
    store.migrate(loaded, to: loaded.session)
    XCTAssertEqual(persistence.read(), SessionPersistenceFixtures.versionOne)

    store.clear()
    persistence.acceptsWrites = true
    let retryDeadline = expectation(description: "Passed the migration retry deadline")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { retryDeadline.fulfill() }
    wait(for: [retryDeadline], timeout: 1)

    XCTAssertNil(persistence.read())
    XCTAssertNil(store.load())
    let replacement = Session(id: "replacement", expireTime: Date(timeIntervalSinceNow: 1800),
                              samplingDecision: .notSampled)
    store.saveImmediately(session: replacement)
    XCTAssertEqual(store.load()?.session, replacement)
  }

  func testUnknownSamplingDecisionClearsRecordAndPersistenceResumes() throws {
    let record = UnknownDecisionRecord(
      version: PersistedSessionRecord.currentVersion,
      session: UnknownDecisionSession(
        id: "future-session",
        expireTime: Date(timeIntervalSinceNow: 1800),
        previousId: nil,
        startTime: Date(),
        sessionTimeout: 1800,
        maxLifetime: nil,
        samplingDecision: "future-decision"
      )
    )
    let data = try PropertyListEncoder().encode(record)
    XCTAssertTrue(persistence.write(data))

    XCTAssertNil(store.load())
    XCTAssertNil(persistence.read())

    store.saveImmediately(session: Session(id: "replacement", expireTime: Date()))
    XCTAssertEqual(try decodeRecord().session.id, "replacement")
  }

  func testNamespacesIsolateRecordsInOneSuite() {
    let firstPersistence = UserDefaultsSessionPersistence(userDefaults: userDefaults, namespace: "first")
    let secondPersistence = UserDefaultsSessionPersistence(userDefaults: userDefaults, namespace: "second")
    let firstStore = SessionStore(persistence: firstPersistence)
    let secondStore = SessionStore(persistence: secondPersistence)
    defer {
      firstStore.teardown()
      secondStore.teardown()
    }

    firstStore.saveImmediately(session: Session(id: "first", expireTime: Date(timeIntervalSinceNow: 1800)))
    secondStore.saveImmediately(session: Session(id: "second", expireTime: Date(timeIntervalSinceNow: 1800)))

    XCTAssertEqual(firstStore.load()?.session.id, "first")
    XCTAssertEqual(secondStore.load()?.session.id, "second")
  }

  func testInjectedPersistenceRestoresSessionInAnotherManager() throws {
    let injectedPersistence = TestSessionPersistence()
    let firstManager = try SessionManager(persistence: injectedPersistence)
    let firstSession = firstManager.getSession()

    let restoredManager = try SessionManager(persistence: injectedPersistence)

    XCTAssertEqual(restoredManager.peekSession(), firstSession)
  }

  func testUserDefaultsRejectsSharedWriterAccess() {
    XCTAssertThrowsError(
      try SessionManager(
        persistence: persistence,
        persistenceAccess: .shared
      )
    ) { error in
      XCTAssertEqual(
        error as? SessionPersistenceConfigurationError,
        .concurrentWritersUnsupported
      )
    }
  }

  func testCustomStorageAlsoRejectsSharedWriterAccess() {
    XCTAssertThrowsError(
      try SessionManager(
        persistence: TestSessionPersistence(),
        persistenceAccess: .shared
      )
    ) { error in
      XCTAssertEqual(
        error as? SessionPersistenceConfigurationError,
        .concurrentWritersUnsupported
      )
    }
  }

  func testSharedStoreInterleavingKeepsOneCompleteRecord() throws {
    let sharedPersistence = TestSessionPersistence()
    let firstStore = SessionStore(persistence: sharedPersistence)
    let secondStore = SessionStore(persistence: sharedPersistence)
    var sessions: [Session] = []
    for index in 0 ..< 50 {
      let timestamp = TimeInterval(index)
      sessions.append(Session(
        id: "session-\(index)",
        expireTime: Date(timeIntervalSince1970: timestamp),
        previousId: "previous-\(index)",
        startTime: Date(timeIntervalSince1970: timestamp),
        sessionTimeout: TimeInterval(index + 1),
        maxLifetime: TimeInterval(index + 2)
      ))
    }
    let immutableSessions = sessions

    DispatchQueue.concurrentPerform(iterations: immutableSessions.count) { index in
      let targetStore = index.isMultiple(of: 2) ? firstStore : secondStore
      targetStore.saveImmediately(session: immutableSessions[index])
    }

    let data = try XCTUnwrap(sharedPersistence.read())
    let record = try PropertyListDecoder().decode(PersistedSessionRecord.self, from: data)
    let matchingSession = try XCTUnwrap(immutableSessions.first { $0.id == record.session.id })
    XCTAssertEqual(record.session.value, matchingSession)
  }

  func testFollowUpsRequestedByEveryWriteFromAnotherQueueBackOff() {
    let persistence = InspectingSessionPersistence()
    let store = SessionStore(persistence: persistence)
    let observerQueue = DispatchQueue(label: "session-write-observer")
    let followUpOwner = SessionStore.PersistenceFollowUp.Owner()
    persistence.onWrite = { [weak store] in
      guard let store else { return }
      let observed = DispatchSemaphore(value: 0)
      observerQueue.async {
        store.requestImmediateSave(session: Session(id: UUID().uuidString, expireTime: Date(timeIntervalSinceNow: 60)))
        store.persistRequestedChanges(then: SessionStore.PersistenceFollowUp(owner: followUpOwner,
                                                                             acknowledge: {},
                                                                             run: {}))
        observed.signal()
      }
      XCTAssertEqual(observed.wait(timeout: .now() + 5), .success,
                     "The observer's request did not return while a write was in flight")
    }

    store.saveImmediately(session: Session(id: UUID().uuidString, expireTime: Date(timeIntervalSinceNow: 60)))
    Thread.sleep(forTimeInterval: 1)

    withExtendedLifetime(store) {
      XCTAssertLessThan(persistence.writeCount, 100,
                        "A follow-up requested by every write kept scheduling immediate continuations")
    }
  }

  func testFollowUpsRequestedByEveryWriteWithARunningSaveTimerKeepOneContinuation() {
    let persistence = InspectingSessionPersistence()
    let store = SessionStore(persistence: persistence, saveInterval: 0.01)
    let observerQueue = DispatchQueue(label: "session-write-observer")
    let followUpOwner = SessionStore.PersistenceFollowUp.Owner()
    persistence.onWrite = { [weak store] in
      guard let store else { return }
      let observed = DispatchSemaphore(value: 0)
      observerQueue.async {
        store.requestImmediateSave(session: Session(id: UUID().uuidString, expireTime: Date(timeIntervalSinceNow: 60)))
        store.persistRequestedChanges(then: SessionStore.PersistenceFollowUp(owner: followUpOwner,
                                                                             acknowledge: {},
                                                                             run: {}))
        observed.signal()
      }
      XCTAssertEqual(observed.wait(timeout: .now() + 5), .success,
                     "The observer's request did not return while a write was in flight")
    }
    store.requestScheduledSave(session: Session(id: UUID().uuidString, expireTime: Date(timeIntervalSinceNow: 60)))

    store.saveImmediately(session: Session(id: UUID().uuidString, expireTime: Date(timeIntervalSinceNow: 60)))
    let timerTicks = expectation(description: "Save timer ticks")
    timerTicks.isInverted = true
    wait(for: [timerTicks], timeout: 1)

    withExtendedLifetime(store) {
      XCTAssertLessThan(persistence.writeCount, 2500,
                        "Timer-driven claims started continuation chains alongside the one already waiting")
    }
  }

  private func decodeRecord() throws -> PersistedSessionRecord {
    let data = try XCTUnwrap(persistence.read())
    return try PropertyListDecoder().decode(PersistedSessionRecord.self, from: data)
  }

}

private struct UnknownDecisionRecord: Codable {
  let version: Int
  let session: UnknownDecisionSession
}

private struct UnknownDecisionSession: Codable {
  let id: String
  let expireTime: Date
  let previousId: String?
  let startTime: Date
  let sessionTimeout: TimeInterval
  let maxLifetime: TimeInterval?
  let samplingDecision: String
}

private final class RejectingClearSessionPersistence: SessionPersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var data: Data?
  private var clearsAccepted = false
  private var clears = 0
  var onClear: ((Bool) -> Void)?

  var acceptsClears: Bool {
    get { lock.withLock { clearsAccepted } }
    set { lock.withLock { clearsAccepted = newValue } }
  }

  var clearCount: Int {
    return lock.withLock { clears }
  }

  func read() -> Data? {
    return lock.withLock { data }
  }

  func write(_ data: Data) -> Bool {
    lock.withLock { self.data = data }
    return true
  }

  func clear() -> Bool {
    let accepted = lock.withLock {
      clears += 1
      guard clearsAccepted else { return false }
      data = nil
      return true
    }
    onClear?(accepted)
    return accepted
  }
}
