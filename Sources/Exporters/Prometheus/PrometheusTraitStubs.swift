/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if !Prometheus

  import OpenTelemetrySdk

  @available(*, unavailable, message: "PrometheusExporter requires the `Prometheus` package trait.")
  public final class PrometheusExporter: MetricExporter {
    public init(options: PrometheusExporterOptions, aggregationTemoralitySelector: AggregationTemporalitySelector = AggregationTemporality.alwaysCumulative()) {}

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

  @available(*, unavailable, message: "PrometheusExporter requires the `Prometheus` package trait.")
  public struct PrometheusExporterOptions {
    public init(url: String) {}
  }

#endif
