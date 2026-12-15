/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import OpenTelemetryProtocolExporterGrpcSwift2
import OpenTelemetrySdk

/// The disabled trait must explain how to enable gRPC without requiring GRPCClient.
func checkExporters() {
  let traceExporter: SpanExporter = OtlpTraceExporter(client: 0)
  let metricExporter: MetricExporter = OtlpMetricExporter(transport: 0)
  let logExporter: LogRecordExporter = OtlpLogExporter(client: 0)
  _ = (traceExporter, metricExporter, logExporter)
}
