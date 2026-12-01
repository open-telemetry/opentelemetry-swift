/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if os(iOS) || os(visionOS)
  import UIKit
#elseif os(watchOS)
  import WatchKit
#endif

/// The battery of a device.
@MainActor
protocol BatteryDevice: AnyObject {
  var isBatteryMonitoringEnabled: Bool { get set }

  /// Whether the battery state, such as charging or unplugged, is known.
  var isBatteryStateKnown: Bool { get }

  /// From 0 to 1, or negative if unknown.
  var batteryLevel: Float { get }
}

#if os(iOS) || os(visionOS)
  extension UIDevice: BatteryDevice {
    var isBatteryStateKnown: Bool { batteryState != .unknown }
  }
#elseif os(watchOS)
  extension WKInterfaceDevice: BatteryDevice {
    var isBatteryStateKnown: Bool { batteryState != .unknown }
  }
#endif

/// Reads the battery charge. Battery monitoring belongs to the whole app, so this turns it on at
/// most once, and an app that turns it off afterwards keeps it off.
@MainActor
final class BatteryReader {
  private static let precision: Double = 1000

  private let device: BatteryDevice?
  private var shouldEnableMonitoring: Bool

  init(device: BatteryDevice?, enablesMonitoring: Bool) {
    self.device = device
    shouldEnableMonitoring = enablesMonitoring
  }

  /// The charge, from 0 to 1, or nil if the device doesn't report one.
  func charge() -> Double? {
    guard let device else { return nil }
    if shouldEnableMonitoring {
      shouldEnableMonitoring = false
      if !device.isBatteryMonitoringEnabled {
        device.isBatteryMonitoringEnabled = true
      }
    }
    let level = Double(device.batteryLevel)
    guard level >= 0, device.isBatteryStateKnown else { return nil }
    return (level * Self.precision).rounded() / Self.precision
  }

  /// The device's battery, or nil where the platform has no API for one.
  static var systemDevice: BatteryDevice? {
    #if os(iOS) || os(visionOS)
      return UIDevice.current
    #elseif os(watchOS)
      return WKInterfaceDevice.current()
    #else
      return nil
    #endif
  }
}
