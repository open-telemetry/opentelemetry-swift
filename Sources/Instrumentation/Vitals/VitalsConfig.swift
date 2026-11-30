/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

/// Which readings a `VitalsManager` takes.
public struct VitalsConfig: Sendable {
  /// Whether to read the process's CPU use.
  public let cpu: Bool

  /// Whether to read the process's memory use.
  public let memory: Bool

  /// Whether to read the battery charge.
  public let battery: Bool

  /// Whether to turn on the device's battery monitoring, which the battery charge needs, if it is
  /// off when the battery is first read. It is never turned on again after that, and never off.
  public let enablesBatteryMonitoring: Bool

  public init(cpu: Bool = true,
              memory: Bool = true,
              battery: Bool = true,
              enablesBatteryMonitoring: Bool = true) {
    self.cpu = cpu
    self.memory = memory
    self.battery = battery
    self.enablesBatteryMonitoring = enablesBatteryMonitoring
  }
}
