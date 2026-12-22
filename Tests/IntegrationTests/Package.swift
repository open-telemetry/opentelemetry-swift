// swift-tools-version:6.0
import PackageDescription

// Standalone package so the root `swift test` never picks these targets up:
// the assertions only make sense after Scripts/run-integration-tests.sh has
// driven the demo app against the OpenTelemetry Collector.
let package = Package(
  name: "opentelemetry-swift-integration-tests",
  platforms: [
    .macOS(.v12)
  ],
  products: [
    .executable(name: "IntegrationStatusServer", targets: ["IntegrationStatusServer"])
  ],
  dependencies: [
    .package(name: "opentelemetry-swift", path: "../.."),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1")
  ],
  targets: [
    .executableTarget(
      name: "IntegrationStatusServer",
      dependencies: [
        .product(name: "NIO", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio")
      ],
      path: "StatusServer"
    ),
    // The assertions decode the collector's output with the generated OTLP
    // structs from OpenTelemetryProtocolExporterCommon, reached through the
    // HTTP exporter product. AppStartTests checks the AppStart spans with the
    // constants generated from the federated semantic conventions in
    // InstrumentationSemanticConventions, reached through the app launch
    // instrumentation product. ScreenInstrumentationTests checks the screen
    // telemetry against ScreenConstants and ScreenType. AppLifecycleTests checks
    // the states against the conventions generated in OpenTelemetryApi.
    .testTarget(
      name: "IntegrationTests",
      dependencies: [
        .product(name: "OpenTelemetryProtocolExporterHTTP", package: "opentelemetry-swift"),
        .product(name: "MincoreLaunchInstrumentation", package: "opentelemetry-swift"),
        .product(name: "ScreenInstrumentation", package: "opentelemetry-swift")
      ],
      path: "Assertions"
    )
  ]
)
