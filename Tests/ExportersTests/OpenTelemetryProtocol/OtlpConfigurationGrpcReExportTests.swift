//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import XCTest
import OpenTelemetryProtocolExporterGrpc

/// `OtlpConfiguration` lives in OpenTelemetryProtocolExporterCommon, which is not a product.
/// Importing the gRPC exporter module alone must be enough to name it.
final class OtlpConfigurationGrpcReExportTests: XCTestCase {
  func testConfigurationIsNameableFromGrpcExporterModule() {
    let config = OtlpConfiguration(timeout: 3)

    XCTAssertEqual(config.timeout, 3)
  }
}
