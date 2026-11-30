/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
@testable import ResourceExtension
import XCTest

final class ProcessResourceProviderTests: XCTestCase {
  private struct FixedProcess: IProcessDataSource {
    let pid: Int
  }

  func testTheResourceCarriesTheProcessIdentifier() {
    let resource = ProcessResourceProvider(source: FixedProcess(pid: 1_234)).create()

    XCTAssertEqual(resource.attributes, ["process.pid": .int(1_234)])
  }

  func testTheDefaultResourcesCarryThisProcessIdentifier() {
    XCTAssertEqual(DefaultResources().get().attributes["process.pid"], .int(Int(getpid())))
  }
}
