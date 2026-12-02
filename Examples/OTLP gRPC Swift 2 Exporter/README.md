### OTLP gRPC Swift 2 Exporter Example

This example shows how to use the [OTLP gRPC exporter built on grpc-swift-2](https://github.com/open-telemetry/opentelemetry-swift/tree/main/Sources/Exporters/OpenTelemetryProtocolGrpcSwift2) to instrument a simple Swift application. It exports the same spans and metrics as the [OTLP Exporter](../OTLP%20Exporter) example, which uses the deprecated grpc-swift 1 exporter, so you can compare the two when you migrate.

The exporter needs the `OTLPGRPCSwift2` package trait and macOS 15 or later. The example creates one `GRPCClient`, runs it in a `Task`, and shares it between the trace and metric exporters with `init(client:)`. The example shuts the client down when it finishes.

## Run the Application

1. Start the otel-collector, Zipkin and Prometheus with the Docker setup from the OTLP Exporter example:

    ```shell script
    # from Examples/OTLP Exporter
    docker-compose up
    ```

2. Run the app:

    ```shell script
    # from the repository root
    swift run --traits OTLPGRPCSwift2 OTLPGRPCSwift2Exporter
    ```

3. Open <http://localhost:9411/zipkin/>. You should see the spans in Zipkin. The Prometheus UI is at <http://localhost:9090>. Metrics can take a while to appear there.

4. Stop the Docker setup:

    ```shell script
    # from Examples/OTLP Exporter
    docker-compose down
    ```

If you don't set `service.name`, the spans use the default service name `unknown_service:otlpgrpcswift2exporter`. Set it with `OTEL_RESOURCE_ATTRIBUTES`:

```shell script
OTEL_RESOURCE_ATTRIBUTES="service.name=my-swift-app,service.version=v1.2.3" swift run --traits OTLPGRPCSwift2 OTLPGRPCSwift2Exporter
```

## Connect with TLS

The checked-in example uses plaintext so it can connect to the local collector from the Docker
setup above. To connect to a TLS-enabled collector, update the collector settings in `main.swift`.
The transport is then created with `transportSecurity: .tls`:

```swift
let collectorHost = "collector.example.com"
let collectorPort = 4317
let collectorTransport = CollectorTransport.tls
```

The TLS configuration uses the platform's default trust roots and performs full certificate
verification. The value of `collectorHost` must match a name or address covered by the collector
certificate.

## LICENSE

Apache License 2.0
