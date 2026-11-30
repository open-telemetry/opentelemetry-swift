/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

/// The process's CPU use over one window.
public struct CPUReading: Sendable, Equatable {
  /// CPU time the process used, user and system, over all its threads, in seconds.
  public let usedTime: Double

  /// CPU time the process could have used, in seconds: the window's length times the active
  /// processors.
  public let availableTime: Double

  /// `usedTime` over `availableTime`, from 0 to 1.
  public var utilization: Double {
    usedTime / availableTime
  }

  /// `utilization` as a percentage, from 0 to 100.
  public var percentage: Double {
    utilization * 100
  }
}
