/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import OpenTelemetryApi
@testable import OpenTelemetrySdk
import XCTest

final class AttributesDictionaryTests: XCTestCase {
  func testNumberOfDroppedAttributes_countsOnlyDiscardedKeys() {
    var attributes = AttributesDictionary(capacity: 2)
    attributes["a"] = .int(0)
    attributes["a"] = .int(1)
    attributes["b"] = .int(0)
    attributes["c"] = .int(0)
    attributes["b"] = nil

    XCTAssertEqual(attributes.attributes, ["a": .int(1)])
    XCTAssertEqual(attributes.numberOfDroppedAttributes, 1)
  }
}
