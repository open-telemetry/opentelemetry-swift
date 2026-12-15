/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if !Jaeger && !os(watchOS) && !os(visionOS)

  import Foundation
  import OpenTelemetrySdk

  @available(*, unavailable, message: "JaegerExporter requires the `Jaeger` package trait.")
  public final class JaegerSpanExporter: SpanExporter {
    public init(serviceName: String, collectorAddress: String) {}

    public func export(spans: [SpanData], explicitTimeout: TimeInterval?) -> SpanExporterResultCode {
      .failure
    }

    public func flush(explicitTimeout: TimeInterval?) -> SpanExporterResultCode {
      .failure
    }

    public func shutdown(explicitTimeout: TimeInterval?) {}
  }

#endif
