//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import XCTest
import OpenTelemetryProtocolExporterHttp

/// `OtlpConfiguration` lives in OpenTelemetryProtocolExporterCommon, which is not a product.
/// Importing the HTTP exporter module alone must be enough to name it.
final class OtlpConfigurationHttpReExportTests: XCTestCase {
  func testConfigurationIsNameableFromHttpExporterModule() {
    let config = OtlpConfiguration(timeout: 3)

    XCTAssertEqual(config.timeout, 3)
  }
}
