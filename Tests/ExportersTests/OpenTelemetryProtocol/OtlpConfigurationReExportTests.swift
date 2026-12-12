//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import XCTest
import OpenTelemetryProtocolExporterGrpc
import OpenTelemetryProtocolExporterHttp

/// `OtlpConfiguration` lives in OpenTelemetryProtocolExporterCommon, which is not a product.
/// Importing an exporter module alone must be enough to name it.
final class OtlpConfigurationReExportTests: XCTestCase {
  func testConfigurationIsNameableFromExporterModules() {
    let config = OtlpConfiguration(timeout: 3)

    XCTAssertEqual(config.timeout, 3)
  }
}
