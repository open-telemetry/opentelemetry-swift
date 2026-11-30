/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

public class ProcessResourceProvider: ResourceProvider {
  let processDataSource: IProcessDataSource

  public init(source: IProcessDataSource) {
    processDataSource = source
  }

  override public var attributes: [String: AttributeValue] {
    [SemanticConventions.Process.pid.rawValue: .int(processDataSource.pid)]
  }
}
