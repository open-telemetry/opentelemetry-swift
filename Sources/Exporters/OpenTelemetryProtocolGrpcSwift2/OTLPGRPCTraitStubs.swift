/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if !OTLPGRPCSwift2

  import Foundation
  import OpenTelemetrySdk

  @available(*, unavailable, message: "OpenTelemetryProtocolExporterGrpcSwift2 requires the `OTLPGRPCSwift2` package trait.")
  public final class OtlpTraceExporter: SpanExporter {
    public init(client: Any) {}
    public init(transport: Any) {}

    public func export(spans: [SpanData], explicitTimeout: TimeInterval?) -> SpanExporterResultCode {
      .failure
    }

    public func flush(explicitTimeout: TimeInterval?) -> SpanExporterResultCode {
      .failure
    }

    public func shutdown(explicitTimeout: TimeInterval?) {}
  }

  @available(*, unavailable, message: "OpenTelemetryProtocolExporterGrpcSwift2 requires the `OTLPGRPCSwift2` package trait.")
  public final class OtlpMetricExporter: MetricExporter {
    public init(client: Any) {}
    public init(transport: Any) {}

    public func export(metrics: [MetricData]) -> ExportResult {
      .failure
    }

    public func flush() -> ExportResult {
      .failure
    }

    public func shutdown() -> ExportResult {
      .failure
    }

    public func getAggregationTemporality(for instrument: InstrumentType) -> AggregationTemporality {
      .cumulative
    }
  }

  @available(*, unavailable, message: "OpenTelemetryProtocolExporterGrpcSwift2 requires the `OTLPGRPCSwift2` package trait.")
  public final class OtlpLogExporter: LogRecordExporter {
    public init(client: Any) {}
    public init(transport: Any) {}

    public func export(logRecords: [ReadableLogRecord], explicitTimeout: TimeInterval?) -> ExportResult {
      .failure
    }

    public func shutdown(explicitTimeout: TimeInterval?) {}

    public func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
      .failure
    }
  }

#endif
