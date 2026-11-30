/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

public class ProcessDataSource: IProcessDataSource {
  public init() {}

  public var pid: Int {
    Int(ProcessInfo.processInfo.processIdentifier)
  }
}
