/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(CryptoKit)
  import CryptoKit
#endif
import Foundation

/// Holds the hash that `UserSpanProcessor` and `UserLogRecordProcessor` stamp as
/// `user.hash`.
///
/// The first manager to find nothing stored generates a random value and stores it, so telemetry
/// from one installation correlates before the app knows who the user is. Raw identifiers passed to
/// `setRawUserHash(_:)` are hashed at once, and never stored, stamped or logged.
///
/// Use one manager per storage key, in one process: each reads storage only when it is created.
///
/// An `NSObject` because, on Linux with Swift 6.2, an `object:` filter never matches a notification
/// posted by a class that is not one.
public final class UserManager: NSObject, @unchecked Sendable {
  /// The key the hash is stored under by default.
  public static let defaultStorageKey = "otel-user-hash"

  /// Posted after the hash changes. The object is the manager that changed.
  public static let didChangeNotification = Notification.Name("io.opentelemetry.user_hash.did_change")

  private static let randomByteCount = 32

  private let userDefaults: UserDefaults
  private let storageKey: String
  private let hashKey: Data?

  /// Guards the state below. Never held while writing storage or posting a notification: both run
  /// other code, which can call this manager, on this thread or on one this thread waits for.
  private let lock = NSLock()
  private var _userHash: String
  private var _installationKey: Data?
  private var pendingWrites: [String: Any] = [:]
  private var isWriting = false

  /// Where the key of this installation is stored, when the app gives none.
  var installationKeyStorageKey: String {
    "\(storageKey)-key"
  }

  /// Restores the stored hash, or generates and stores a random one.
  ///
  /// - Parameters:
  ///   - hashKey: The secret that keys `setRawUserHash(_:)`. Pass one to give a user the same hash
  ///     on every device. Defaults to a random key of this installation, which gives a user a
  ///     different hash on each. An empty key counts as none. A new key takes effect at the next
  ///     `setRawUserHash(_:)`.
  ///   - userDefaults: Where the hash is stored.
  ///   - storageKey: The key it is stored under.
  public convenience init(hashKey: Data? = nil,
                          userDefaults: UserDefaults = .standard,
                          storageKey: String = UserManager.defaultStorageKey) {
    self.init(unstoredWithHashKey: hashKey, userDefaults: userDefaults, storageKey: storageKey)
    store()
  }

  /// Writes nothing until `store()`, so the provider can discard a manager it does not install.
  init(unstoredWithHashKey hashKey: Data?,
       userDefaults: UserDefaults,
       storageKey: String) {
    self.hashKey = hashKey.flatMap { $0.isEmpty ? nil : $0 }
    self.userDefaults = userDefaults
    self.storageKey = storageKey
    if let stored = userDefaults.object(forKey: storageKey) as? String, !stored.isEmpty {
      _userHash = stored
    } else {
      _userHash = Self.hex(Self.randomBytes())
      pendingWrites[storageKey] = _userHash
    }
    super.init()
  }

  /// The current hash.
  public var userHash: String {
    lock.withLock { _userHash }
  }

  #if canImport(CryptoKit)
    /// Hashes raw identifiers, such as an account ID and an email address, and sets the result.
    ///
    /// The hash is HMAC-SHA256, keyed so that nobody without the key can recover an identifier by
    /// hashing guesses. Order matters, and identifiers are hashed as given: normalize case and
    /// whitespace first.
    ///
    /// - Warning: This method receives personal data. The hash it makes is a pseudonym, not
    ///   anonymous data: it still links one user's telemetry, and whoever holds the key can test
    ///   guesses at an identifier. Pass only what you may process for this purpose. If you can hash
    ///   on a server, use `setUserHash(_:)` and keep raw identifiers out of this library.
    ///
    /// - Parameter identifiers: What identifies the user. A list with nothing in it, or only empty
    ///   strings, changes nothing.
    public func setRawUserHash(_ identifiers: [String]) {
      guard identifiers.contains(where: { !$0.isEmpty }) else { return }
      let key = SymmetricKey(data: hashKey ?? installationKey())
      let code = HMAC<SHA256>.authenticationCode(for: Self.encode(identifiers), using: key)
      setUserHash(Self.hex(Data(code)))
    }
  #endif

  /// Sets a hash the app computed, stamped exactly as given.
  ///
  /// - Warning: Nothing is hashed here. A raw identifier passed by mistake is stored and exported.
  ///
  /// - Parameter hash: A value the app has made safe to export. An empty string changes nothing.
  public func setUserHash(_ hash: String) {
    guard !hash.isEmpty else { return }
    let changed: Bool = lock.withLock {
      pendingWrites[storageKey] = hash
      guard _userHash != hash else { return false }
      _userHash = hash
      return true
    }
    store()
    if changed {
      NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
  }

  /// Replaces the hash with a new random value, for example after the user signs out. The key of
  /// this installation stays, so a user who signs in again gets the same hash.
  public func reset() {
    setUserHash(Self.hex(Self.randomBytes()))
  }

  /// Writes what is pending, in the order it was set. If another call is already writing, it takes
  /// this call's value too, and this one returns at once.
  func store() {
    guard lock.withLock({ beginWriting() }) else { return }
    while let writes = lock.withLock({ takeWrites() }) {
      for (key, value) in writes {
        userDefaults.set(value, forKey: key)
      }
    }
  }

  private func beginWriting() -> Bool {
    guard !isWriting else { return false }
    isWriting = true
    return true
  }

  private func takeWrites() -> [String: Any]? {
    guard !pendingWrites.isEmpty else {
      isWriting = false
      return nil
    }
    defer { pendingWrites = [:] }
    return pendingWrites
  }

  private func installationKey() -> Data {
    lock.withLock {
      if let key = _installationKey { return key }
      if let stored = userDefaults.object(forKey: installationKeyStorageKey) as? Data,
         stored.count == Self.randomByteCount {
        _installationKey = stored
        return stored
      }
      let key = Self.randomBytes()
      _installationKey = key
      pendingWrites[installationKeyStorageKey] = key
      return key
    }
  }

  /// Prefixes each identifier with its length, so `["ab", "c"]` and `["a", "bc"]` differ, after
  /// composing it, so equal strings encode equally.
  private static func encode(_ identifiers: [String]) -> Data {
    var message = Data()
    for identifier in identifiers {
      let bytes = Data(identifier.precomposedStringWithCanonicalMapping.utf8)
      withUnsafeBytes(of: UInt64(bytes.count).bigEndian) { message.append(contentsOf: $0) }
      message.append(bytes)
    }
    return message
  }

  private static func randomBytes() -> Data {
    var generator = SystemRandomNumberGenerator()
    return Data((0 ..< randomByteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
  }

  private static func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }
}
