/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import OpenTelemetryProtocolExporterGrpc
import OpenTelemetrySdk

/// The disabled trait must explain how to enable gRPC without requiring GRPCChannel.
func checkExporters(channel: Any) {
  let traceExporter: SpanExporter = OtlpTraceExporter(channel: channel)
  let metricExporter: MetricExporter = OtlpMetricExporter(channel: channel)
  let logExporter: LogRecordExporter = OtlpLogExporter(channel: channel)
  _ = (traceExporter, metricExporter, logExporter)
}
