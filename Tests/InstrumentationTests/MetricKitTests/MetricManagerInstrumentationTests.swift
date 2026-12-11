/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(StateReporting) && os(iOS) && !targetEnvironment(macCatalyst)
    import Foundation
    import InMemoryExporter
    import MetricKit
    @testable import MetricKitInstrumentation
    @testable import OpenTelemetryApi
    @testable import OpenTelemetrySdk
    import XCTest

    // MetricReport and DiagnosticReport have no public initializers, so the tests decode them
    // from JSON in the shape MetricKit encodes them. The values match FakeMetricPayload and
    // FakeDiagnosticPayload, so the assertions read like the MXMetricManager tests.
    // A class-level @available would crash the test runner on earlier iOS versions, so each test
    // checks availability itself.
    class MetricManagerInstrumentationTests: XCTestCase {
        var spanExporter: InMemoryExporter!
        var tracerProvider: TracerProviderSdk!
        var logExporter: InMemoryLogRecordExporter!
        var loggerProvider: LoggerProviderSdk!

        override func setUpWithError() throws {
            try super.setUpWithError()
            guard #available(iOS 27.0, *) else {
                throw XCTSkip("MetricManager requires iOS 27")
            }
            spanExporter = InMemoryExporter()
            tracerProvider = TracerProviderSdk()
            tracerProvider.addSpanProcessor(SimpleSpanProcessor(spanExporter: spanExporter))
            OpenTelemetry.registerTracerProvider(tracerProvider: tracerProvider)

            logExporter = InMemoryLogRecordExporter()
            loggerProvider = LoggerProviderBuilder()
                .with(processors: [SimpleLogRecordProcessor(logRecordExporter: logExporter)])
                .build()
            OpenTelemetry.registerLoggerProvider(loggerProvider: loggerProvider)
        }

        override func tearDown() {
            spanExporter?.reset()
            logExporter?.shutdown()
            super.tearDown()
        }

        // MARK: - Fixtures

        static let binaryUUID = "8A2F6C1E-3B4D-4E5F-9A0B-1C2D3E4F5A6B"

        static func seconds(_ value: Double) -> String { #"{"unit":"s","value":\#(value)}"# }
        static func bytes(_ value: Double) -> String { #"{"unit":"B","value":\#(value)}"# }
        static func histogram(_ value: Double, unit: String = "s") -> String {
            #"{"histogram":{"buckets":[{"count":2,"lowerBound":{"unit":"\#(unit)","value":\#(value - 1)},"upperBound":{"unit":"\#(unit)","value":\#(value + 1)}}]}}"#
        }

        static let fullDayValues = [
            #"{"cpuTimeMetric":{"value":\#(seconds(1))}}"#,
            #"{"cpuInstructionsCountMetric":{"value":2}}"#,
            #"{"gpuTimeMetric":{"value":\#(seconds(3))}}"#,
            #"{"cellularConditionTimeMetric":\#(histogram(4, unit: "bars"))}"#,
            #"{"totalForegroundTimeMetric":{"value":\#(seconds(5))}}"#,
            #"{"totalBackgroundTimeMetric":{"value":\#(seconds(6))}}"#,
            #"{"totalBackgroundAudioTimeMetric":{"value":\#(seconds(7))}}"#,
            #"{"totalBackgroundLocationTimeMetric":{"value":\#(seconds(8))}}"#,
            #"""
            {"locationActivityTimeMetric":{"bestAccuracy":\#(seconds(9)),"bestAccuracyForNavigation":\#(seconds(10)),
            "tenMeters":\#(seconds(11)),"oneHundredMeter":\#(seconds(12)),"oneKilometer":\#(seconds(13)),
            "threeKilometers":\#(seconds(14)),"reducedAccuracy":\#(seconds(0))}}
            """#,
            #"{"totalWiFiUploadMetric":{"value":\#(bytes(15))}}"#,
            #"{"totalWiFiDownloadMetric":{"value":\#(bytes(16))}}"#,
            #"{"totalCellularUploadMetric":{"value":\#(bytes(17))}}"#,
            #"{"totalCellularDownloadMetric":{"value":\#(bytes(18))}}"#,
            #"{"timeToFirstDrawMetric":\#(histogram(19))}"#,
            #"{"applicationResumeTimeMetric":\#(histogram(20))}"#,
            #"{"optimizedTimeToFirstDrawMetric":\#(histogram(21))}"#,
            #"{"extendedLaunchMetric":\#(histogram(22))}"#,
            #"{"hangTimeMetric":\#(histogram(23))}"#,
            #"{"logicalDiskWritesMetric":{"value":\#(bytes(24))}}"#,
            #"{"peakMemoryMetric":{"value":\#(bytes(25))}}"#,
            #"{"suspendedMemoryMetric":{"value":{"average":\#(bytes(26)),"count":1}}}"#,
            #"{"pixelLuminanceMetric":{"value":{"average":{"unit":"apl","value":27},"count":1}}}"#,
            #"""
            {"hitchTimeMetric":{"ratio":{"unit":"ms per s","value":28},"totalAnimationTime":\#(seconds(1)),
            "totalHitchTime":\#(seconds(1))}}
            """#,
            #"""
            {"foregroundTerminationMetric":{"normalTerminationCount":30,"memoryLimitTerminationCount":31,
            "badAccessTerminationCount":32,"abnormalTerminationCount":33,"illegalInstructionTerminationCount":34,
            "watchdogTerminationCount":35}}
            """#,
            #"""
            {"backgroundTerminationMetric":{"normalTerminationCount":36,"memoryLimitTerminationCount":37,
            "highCPUTerminationCount":38,"systemPressureTerminationCount":39,"badAccessTerminationCount":40,
            "abnormalTerminationCount":41,"illegalInstructionTerminationCount":42,"watchdogTerminationCount":43,
            "fileLockTerminationCount":44,"taskTimeoutTerminationCount":45}}
            """#,
            #"""
            {"signpostIntervalMetric":{"signpostName":"name1","signpostCategory":"category1","totalCount":46,
            "signpostDuration":{"buckets":[]},"cpuTime":\#(seconds(47)),
            "averageMemory":{"average":\#(bytes(48)),"count":1},"logicalWrites":\#(bytes(49)),
            "hitchTimeRatio":{"unit":"ms per s","value":50}}}
            """#,
            #"""
            {"metalFrameRateMetric":{"layerName":"GameLayer","framesPerSecond":{"unit":"Hz","value":60},
            "frameCount":51,"activeDrawingDuration":\#(seconds(52))}}
            """#,
        ]

        static let metricReportJSON = #"""
            {
              "timeRange": {"begin": 1000, "end": 87400},
              "stateEntries": [],
              "intervalEntries": [
                {"duration": \#(seconds(3600)), "states": [], "values": [{"cpuTimeMetric": {"value": \#(seconds(999))}}]},
                {"duration": \#(seconds(86400)), "states": [], "values": [\#(fullDayValues.joined(separator: ","))]}
              ],
              "environment": {
                "applicationBuildVersion": "build", "bundleIdentifier": "com.example.app", "deviceType": "device",
                "hasExceededStateLimit": false, "includesMultipleApplicationVersions": false,
                "isTestFlightApp": true, "latestApplicationVersion": "3.14.159", "lowPowerModeEnabled": true,
                "osVersion": {"platform": "iOS", "number": "27.0", "buildNumber": "24A434"},
                "platformArchitecture": "arch", "regionFormat": "format"
              }
            }
            """#

        static let callStackTreeJSON = #"""
            {
              "binaryInfo": [{"name": "MyApp", "uuid": "\#(binaryUUID)"}],
              "callStackPerThread": true,
              "callStackThreads": [{
                "threadAttributed": true,
                "rootFrames": [{
                  "binaryUUID": "\#(binaryUUID)", "address": 4096, "offsetIntoBinaryTextSegment": 123, "sampleCount": 1,
                  "subFrames": [{
                    "binaryUUID": "\#(binaryUUID)", "address": 8192, "offsetIntoBinaryTextSegment": 456,
                    "sampleCount": 1, "subFrames": []
                  }]
                }]
              }]
            }
            """#

        static func diagnosticReportJSON(_ kind: String, _ diagnostic: String) -> String {
            #"""
            {
              "timeRange": {"begin": 1000, "end": 2000},
              "\#(kind)": \#(diagnostic),
              "environment": {
                "applicationBuildVersion": "build", "applicationVersion": "3.14.159",
                "bundleIdentifier": "com.example.app", "deviceType": "device", "isTestFlightApp": false,
                "lowPowerModeEnabled": false,
                "osVersion": {"platform": "iOS", "number": "27.0", "buildNumber": "24A434"},
                "platformArchitecture": "arch", "regionFormat": "format", "signpostData": [], "states": []
              }
            }
            """#
        }

        static let crashJSON = #"""
            {
              "callStackTree": \#(callStackTreeJSON),
              "exceptionCode": 58, "exceptionType": 57, "signal": 59,
              "terminationReason": "reason", "terminationCategory": "badAccess",
              "virtualMemoryRegionInfo": "0 is not in any region",
              "exceptionReason": {
                "composedMessage": "message: 1 2", "formatString": "message: %d %d", "arguments": [],
                "exceptionType": "ExceptionType", "className": "MyClass", "exceptionName": "MyCrash"
              }
            }
            """#

        func finishedSpans() -> [SpanData] {
            tracerProvider.forceFlush()
            return spanExporter.getFinishedSpanItems()
        }

        @available(iOS 27.0, *)
        func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
            try JSONDecoder().decode(type, from: Data(json.utf8))
        }

        @available(iOS 27.0, *)
        func reportDiagnostic(
            _ kind: String,
            _ diagnostic: String,
            configuration: MetricKitConfiguration = MetricKitConfiguration()
        ) throws -> ReadableLogRecord? {
            let report = try decode(DiagnosticReport.self, Self.diagnosticReportJSON(kind, diagnostic))
            reportDiagnostics(report: report, configuration: configuration)
            let logs = logExporter.getFinishedLogRecords()
            XCTAssertEqual(logs.count, 1)
            return logs.first
        }

        // MARK: - Metrics

        func testReportMetrics_CreatesMainSpanWithLegacyAttributes() throws {
            guard #available(iOS 27.0, *) else { return }
            let report = try decode(MetricReport.self, Self.metricReportJSON)

            reportMetrics(report: report, configuration: MetricKitConfiguration())

            let spans = finishedSpans()
            let span = try XCTUnwrap(spans.first { $0.name == "MXMetricPayload" })
            XCTAssertEqual(span.startTime, Date(timeIntervalSinceReferenceDate: 1000))
            XCTAssertEqual(span.endTime, Date(timeIntervalSinceReferenceDate: 87400))

            let expected: [String: String] = [
                "metrickit.latest_application_version": "3.14.159",
                "metrickit.includes_multiple_application_versions": "false",
                "metrickit.metadata.app_build_version": "build",
                "metrickit.metadata.device_type": "device",
                "metrickit.metadata.os_version": "iOS 27.0 (24A434)",
                "metrickit.metadata.region_format": "format",
                "metrickit.metadata.platform_arch": "arch",
                "metrickit.metadata.is_test_flight_app": "true",
                "metrickit.metadata.low_power_mode_enabled": "true",
                // The full-day entry wins over the hourly one, whose cpu_time is 999.
                "metrickit.cpu.cpu_time": "1.0",
                "metrickit.cpu.instruction_count": "2.0",
                "metrickit.gpu.time": "3.0",
                "metrickit.cellular_condition.bars_average": "4.0",
                "metrickit.cellular_condition.cellular_condition_time_average": "4.0",
                "metrickit.app_time.foreground_time": "5.0",
                "metrickit.app_time.background_time": "6.0",
                "metrickit.app_time.background_audio_time": "7.0",
                "metrickit.app_time.background_location_time": "8.0",
                "metrickit.location_activity.best_accuracy_time": "9.0",
                "metrickit.location_activity.best_accuracy_for_nav_time": "10.0",
                "metrickit.location_activity.accuracy_10m_time": "11.0",
                "metrickit.location_activity.accuracy_100m_time": "12.0",
                "metrickit.location_activity.accuracy_1km_time": "13.0",
                "metrickit.location_activity.accuracy_3km_time": "14.0",
                "metrickit.network_transfer.wifi_upload": "15.0",
                "metrickit.network_transfer.wifi_download": "16.0",
                "metrickit.network_transfer.cellular_upload": "17.0",
                "metrickit.network_transfer.cellular_download": "18.0",
                "metrickit.app_launch.time_to_first_draw_average": "19.0",
                "metrickit.app_launch.app_resume_time_average": "20.0",
                "metrickit.app_launch.optimized_time_to_first_draw_average": "21.0",
                "metrickit.app_launch.extended_launch_average": "22.0",
                "metrickit.app_responsiveness.hang_time_average": "23.0",
                "metrickit.diskio.logical_write_count": "24.0",
                "metrickit.memory.peak_memory_usage": "25.0",
                "metrickit.memory.suspended_memory_average": "26.0",
                "metrickit.display.pixel_luminance_average": "27.0",
                "metrickit.animation.hitch_time_ratio": "28.0",
                "metrickit.app_exit.foreground.normal_app_exit_count": "30",
                "metrickit.app_exit.foreground.memory_resource_limit_exit-count": "31",
                "metrickit.app_exit.foreground.bad_access_exit_count": "32",
                "metrickit.app_exit.foreground.abnormal_exit_count": "33",
                "metrickit.app_exit.foreground.illegal_instruction_exit_count": "34",
                "metrickit.app_exit.foreground.app_watchdog_exit_count": "35",
                "metrickit.app_exit.background.normal_app_exit_count": "36",
                "metrickit.app_exit.background.memory_resource_limit_exit_count": "37",
                "metrickit.app_exit.background.cpu_resource_limit_exit_count": "38",
                "metrickit.app_exit.background.memory_pressure_exit_count": "39",
                "metrickit.app_exit.background.bad_access-exit_count": "40",
                "metrickit.app_exit.background.abnormal_exit_count": "41",
                "metrickit.app_exit.background.illegal_instruction_exit_count": "42",
                "metrickit.app_exit.background.app_watchdog_exit_count": "43",
                "metrickit.app_exit.background.suspended_with_locked_file_exit_count": "44",
                "metrickit.app_exit.background.background_task_assertion_timeout_exit_count": "45",
            ]
            for (key, value) in expected {
                XCTAssertEqual(span.attributes[key]?.description, value, key)
            }
            // iOS 27's hitch ratio covers all animations, so it doesn't share the scroll-only key.
            XCTAssertNil(span.attributes["metrickit.animation.scroll_hitch_time_ratio"])
        }

        func testReportMetrics_CreatesSignpostAndMetalFrameRateSpans() throws {
            guard #available(iOS 27.0, *) else { return }
            let report = try decode(MetricReport.self, Self.metricReportJSON)

            reportMetrics(report: report, configuration: MetricKitConfiguration())

            let spans = finishedSpans()
            let signpost = try XCTUnwrap(spans.first { $0.name == "MXSignpostMetric" })
            XCTAssertEqual(signpost.attributes["signpost.name"]?.description, "name1")
            XCTAssertEqual(signpost.attributes["signpost.category"]?.description, "category1")
            XCTAssertEqual(signpost.attributes["signpost.count"]?.description, "46")
            XCTAssertEqual(signpost.attributes["signpost.cpu_time"]?.description, "47.0")
            XCTAssertEqual(signpost.attributes["signpost.memory_average"]?.description, "48.0")
            XCTAssertEqual(signpost.attributes["signpost.logical_write_count"]?.description, "49.0")
            XCTAssertEqual(signpost.attributes["signpost.hitch_time_ratio"]?.description, "50.0")

            let metal = try XCTUnwrap(spans.first { $0.name == "MetalFrameRateMetric" })
            XCTAssertEqual(metal.attributes["metal.layer_name"]?.description, "GameLayer")
            XCTAssertEqual(metal.attributes["metal.frames_per_second"]?.description, "60.0")
            XCTAssertEqual(metal.attributes["metal.frame_count"]?.description, "51")
            XCTAssertEqual(metal.attributes["metal.active_drawing_duration"]?.description, "52.0")
        }

        func testReportMetrics_IgnoresReportWithoutIntervalEntries() throws {
            guard #available(iOS 27.0, *) else { return }
            let report = try decode(
                MetricReport.self,
                #"{"timeRange":{"begin":0,"end":1},"stateEntries":[],"intervalEntries":[]}"#
            )

            reportMetrics(report: report, configuration: MetricKitConfiguration())

            XCTAssertTrue(finishedSpans().isEmpty)
        }

        // MARK: - Lifecycle

        func testStartAndStop_ControlWhichPathReports() throws {
            guard #available(iOS 27.0, *) else { return }
            let instrumentation = MetricKitInstrumentation()

            instrumentation.start()
            instrumentation.didReceive([FakeMetricPayload()])
            XCTAssertTrue(finishedSpans().isEmpty, "MXMetricManager payloads are skipped while MetricManager is read")

            instrumentation.stop()
            instrumentation.didReceive([FakeMetricPayload()])
            XCTAssertTrue(finishedSpans().contains { $0.name == "MXMetricPayload" })
        }

        // MARK: - Diagnostics

        func testReportDiagnostics_CreatesMainSpan() throws {
            guard #available(iOS 27.0, *) else { return }
            _ = try reportDiagnostic("crashDiagnostic", Self.crashJSON)

            let span = try XCTUnwrap(finishedSpans().first { $0.name == "MXDiagnosticPayload" })
            XCTAssertEqual(span.startTime, Date(timeIntervalSinceReferenceDate: 1000))
        }

        func testReportDiagnostics_CreatesCrashLogWithLegacyAttributes() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(try reportDiagnostic("crashDiagnostic", Self.crashJSON))

            XCTAssertEqual(log.eventName, "metrickit.diagnostic.crash")
            XCTAssertEqual(log.timestamp, Date(timeIntervalSinceReferenceDate: 2000))
            let expected: [String: String] = [
                "name": "metrickit.diagnostic.crash",
                "metrickit.diagnostic.crash.exception.code": "58",
                "metrickit.diagnostic.crash.exception.mach_exception.type": "57",
                "metrickit.diagnostic.crash.exception.mach_exception.name": "Unknown exception type: 57",
                "metrickit.diagnostic.crash.exception.signal": "59",
                "metrickit.diagnostic.crash.exception.signal.name": "Unknown signal: 59",
                "metrickit.diagnostic.crash.exception.termination_reason": "reason",
                "metrickit.diagnostic.crash.exception.termination_category": "badAccess",
                "metrickit.diagnostic.crash.exception.objc.type": "ExceptionType",
                "metrickit.diagnostic.crash.exception.objc.message": "message: 1 2",
                "metrickit.diagnostic.crash.exception.objc.classname": "MyClass",
                "metrickit.diagnostic.crash.exception.objc.name": "MyCrash",
                "exception.type": "MyCrash",
                "exception.message": "message: 1 2",
            ]
            for (key, value) in expected {
                XCTAssertEqual(log.attributes[key]?.description, value, key)
            }
            XCTAssertNotNil(log.attributes["exception.stacktrace"])
        }

        func testReportDiagnostics_CreatesHangLog() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(
                try reportDiagnostic(
                    "hangDiagnostic",
                    #"{"callStackTree":\#(Self.callStackTreeJSON),"hangDuration":\#(Self.seconds(3))}"#
                )
            )

            XCTAssertEqual(log.attributes["name"]?.description, "metrickit.diagnostic.hang")
            XCTAssertEqual(log.attributes["metrickit.diagnostic.hang.hang_duration"]?.description, "3.0")
            XCTAssertNotNil(log.attributes["exception.stacktrace"])
        }

        func testReportDiagnostics_CreatesCPUExceptionLog() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(
                try reportDiagnostic(
                    "cpuExceptionDiagnostic",
                    #"""
                    {"callStackTree":\#(Self.callStackTreeJSON),
                    "totalCPUTime":\#(Self.seconds(4)),"totalSampledTime":\#(Self.seconds(5))}
                    """#
                )
            )

            XCTAssertEqual(log.attributes["name"]?.description, "metrickit.diagnostic.cpu_exception")
            XCTAssertEqual(log.attributes["metrickit.diagnostic.cpu_exception.total_cpu_time"]?.description, "4.0")
            XCTAssertEqual(log.attributes["metrickit.diagnostic.cpu_exception.total_sampled_time"]?.description, "5.0")
        }

        func testReportDiagnostics_CreatesDiskWriteExceptionLog() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(
                try reportDiagnostic(
                    "diskWriteExceptionDiagnostic",
                    #"""
                    {"callStackTree":\#(Self.callStackTreeJSON),
                    "totalBytesWritten":\#(Self.bytes(6))}
                    """#
                )
            )

            XCTAssertEqual(log.attributes["name"]?.description, "metrickit.diagnostic.disk_write_exception")
            XCTAssertEqual(
                log.attributes["metrickit.diagnostic.disk_write_exception.total_writes_caused"]?.description,
                "6.0"
            )
        }

        func testReportDiagnostics_CreatesAppLaunchLog() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(
                try reportDiagnostic(
                    "appLaunchDiagnostic",
                    #"""
                    {"callStackTree":\#(Self.callStackTreeJSON),
                    "launchDuration":\#(Self.seconds(7))}
                    """#
                )
            )

            XCTAssertEqual(log.attributes["name"]?.description, "metrickit.diagnostic.app_launch")
            XCTAssertEqual(log.attributes["metrickit.diagnostic.app_launch.launch_duration"]?.description, "7.0")
        }

        func testReportDiagnostics_CreatesMemoryExceptionLog() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(
                try reportDiagnostic("memoryExceptionDiagnostic", #"{"callStackTree":\#(Self.callStackTreeJSON)}"#)
            )

            XCTAssertEqual(log.eventName, "metrickit.diagnostic.memory_exception")
            XCTAssertNotNil(log.attributes["exception.stacktrace"])
        }

        // MARK: - Stack traces

        func testStacktrace_OTelFormat() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(try reportDiagnostic("crashDiagnostic", Self.crashJSON))
            let json = try XCTUnwrap(log.attributes["exception.stacktrace"]?.description)
            let expected = #"""
                {"callStackPerThread":true,"callStacks":[{"callStackFrames":[
                {"binaryName":"MyApp","binaryUUID":"\#(Self.binaryUUID)","offsetAddress":123},
                {"binaryName":"MyApp","binaryUUID":"\#(Self.binaryUUID)","offsetAddress":456}],
                "threadAttributed":true}]}
                """#

            XCTAssertEqual(
                try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary,
                try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary
            )
        }

        func testStacktrace_AppleFormat() throws {
            guard #available(iOS 27.0, *) else { return }
            let log = try XCTUnwrap(
                try reportDiagnostic(
                    "crashDiagnostic",
                    Self.crashJSON,
                    configuration: MetricKitConfiguration(useAppleStacktraceFormat: true)
                )
            )
            let json = try XCTUnwrap(log.attributes["exception.stacktrace"]?.description)
            let tree = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let callStacks = try XCTUnwrap(tree["callStacks"] as? [[String: Any]])
            let rootFrame = try XCTUnwrap((callStacks.first?["callStackRootFrames"] as? [[String: Any]])?.first)

            XCTAssertEqual(rootFrame["binaryName"] as? String, "MyApp")
            XCTAssertEqual(rootFrame["binaryUUID"] as? String, Self.binaryUUID)
            XCTAssertEqual(rootFrame["offsetIntoBinaryTextSegment"] as? Int, 123)
            XCTAssertEqual(rootFrame["address"] as? Int, 4096)
            XCTAssertEqual((rootFrame["subFrames"] as? [[String: Any]])?.count, 1)
        }
    }
#endif
