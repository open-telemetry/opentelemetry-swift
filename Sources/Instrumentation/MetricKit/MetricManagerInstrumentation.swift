/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

// The iOS 27 path of MetricKitInstrumentation. MetricManager delivers MetricReport and
// DiagnosticReport values; this file maps them onto the spans, events and attributes the
// MXMetricManager path emits, and adds names only for data that path never had.
// See "iOS 27 and later" in README.md.
//
// StateReporting ships only in the SDKs that declare MetricManager, so importing it is the
// compile-time check for the new API. Mac Catalyst keeps the MXMetricManager path.
#if canImport(StateReporting) && os(iOS) && !targetEnvironment(macCatalyst)
    import Foundation
    import MetricKit
    import OpenTelemetryApi

    // The report tasks share OTel API references that are not declared Sendable.
    private struct ReportStreamConfiguration: @unchecked Sendable {
        let value: MetricKitConfiguration
    }

    @available(iOS 27.0, *)
    func startMetricManagerReportStreams(configuration: MetricKitConfiguration) -> [Task<Void, Never>] {
        let manager = MetricManager()
        let configuration = ReportStreamConfiguration(value: configuration)
        // Detached, so the reports don't inherit the caller's task-local context, such as its active span.
        return [
            Task.detached {
                for await report in manager.metricReports {
                    reportMetrics(report: report, configuration: configuration.value)
                }
            },
            Task.detached {
                for await report in manager.diagnosticReports {
                    reportDiagnostics(report: report, configuration: configuration.value)
                }
            }
        ]
    }

    // MARK: - Metrics

    /// Estimates the average value of the whole histogram from its bucket midpoints.
    @available(iOS 27.0, *)
    func estimateHistogramAverage<D: Dimension>(_ histogram: Histogram<D>) -> Measurement<D>? {
        var estimatedSum: Measurement<D>?
        var sampleCount = 0.0
        for bucket in histogram.buckets {
            let estimatedValue = (bucket.lowerBound + bucket.upperBound) / 2.0
            let count = Double(bucket.count)
            estimatedSum = estimatedSum.map { $0 + estimatedValue * count } ?? estimatedValue * count
            sampleCount += count
        }
        guard sampleCount > 0 else { return nil }
        return estimatedSum.map { $0 / sampleCount }
    }

    @available(iOS 27.0, *)
    func reportMetrics(report: MetricReport, configuration: MetricKitConfiguration) {
        // The full-day entry holds the same daily aggregate as an MXMetricPayload.
        // `fullDayEntry` traps on an empty list.
        guard !report.intervalEntries.isEmpty else { return }
        let values = report.intervalEntries.fullDayEntry.values

        let span = configuration.tracer.spanBuilder(spanName: "MXMetricPayload")
            .setStartTime(time: report.timeRange.start)
            .startSpan()
        defer { span.end(time: report.timeRange.end) }

        func captureMetric(key: String, value: AttributeValueConvertable) {
            span.setAttribute(key: "metrickit.\(key)", value: value.attributeValue())
        }
        func captureMetric<D: Dimension>(key: String, value histogram: Histogram<D>) {
            if let average = estimateHistogramAverage(histogram) {
                captureMetric(key: key, value: average)
            }
        }

        captureMetric(key: "timestamp_begin", value: report.timeRange.start.timeIntervalSince1970)
        captureMetric(key: "timestamp_end", value: report.timeRange.end.timeIntervalSince1970)

        if let environment = report.environment {
            captureMetric(
                key: "includes_multiple_application_versions",
                value: environment.includesMultipleApplicationVersions
            )
            captureMetric(key: "latest_application_version", value: environment.latestApplicationVersion)
            captureMetric(key: "metadata.app_build_version", value: environment.applicationBuildVersion)
            captureMetric(key: "metadata.device_type", value: environment.deviceType)
            let osVersion = environment.osVersion
            captureMetric(
                key: "metadata.os_version",
                value: "\(osVersion.platform) \(osVersion.number) (\(osVersion.buildNumber))"
            )
            captureMetric(key: "metadata.region_format", value: environment.regionFormat)
            captureMetric(key: "metadata.platform_arch", value: environment.platformArchitecture)
            captureMetric(key: "metadata.is_test_flight_app", value: environment.isTestFlightApp)
            captureMetric(key: "metadata.low_power_mode_enabled", value: environment.lowPowerModeEnabled)
        }

        for value in values {
            switch value {
            case let .timeToFirstDraw(metric):
                captureMetric(key: "app_launch.time_to_first_draw_average", value: metric.histogram)
            case let .applicationResumeTime(metric):
                captureMetric(key: "app_launch.app_resume_time_average", value: metric.histogram)
            case let .optimizedTimeToFirstDraw(metric):
                captureMetric(key: "app_launch.optimized_time_to_first_draw_average", value: metric.histogram)
            case let .extendedLaunch(metric):
                captureMetric(key: "app_launch.extended_launch_average", value: metric.histogram)
            case let .hangTime(metric):
                captureMetric(key: "app_responsiveness.hang_time_average", value: metric.histogram)
            case let .cellularConditionTime(metric):
                captureMetric(key: "cellular_condition.bars_average", value: metric.histogram)
                captureMetric(key: "cellular_condition.cellular_condition_time_average", value: metric.histogram)
            case let .locationActivityTime(metric):
                captureMetric(key: "location_activity.best_accuracy_time", value: metric.bestAccuracy)
                captureMetric(
                    key: "location_activity.best_accuracy_for_nav_time",
                    value: metric.bestAccuracyForNavigation
                )
                captureMetric(key: "location_activity.accuracy_10m_time", value: metric.tenMeters)
                captureMetric(key: "location_activity.accuracy_100m_time", value: metric.oneHundredMeter)
                captureMetric(key: "location_activity.accuracy_1km_time", value: metric.oneKilometer)
                captureMetric(key: "location_activity.accuracy_3km_time", value: metric.threeKilometers)
            case let .totalCellularDownload(metric):
                captureMetric(key: "network_transfer.cellular_download", value: metric.value)
            case let .totalCellularUpload(metric):
                captureMetric(key: "network_transfer.cellular_upload", value: metric.value)
            case let .totalWiFiDownload(metric):
                captureMetric(key: "network_transfer.wifi_download", value: metric.value)
            case let .totalWiFiUpload(metric):
                captureMetric(key: "network_transfer.wifi_upload", value: metric.value)
            case let .foregroundTermination(metric):
                // The keys, typo included, match the MXMetricManager path.
                captureMetric(key: "app_exit.foreground.abnormal_exit_count", value: metric.abnormalTerminationCount)
                captureMetric(key: "app_exit.foreground.app_watchdog_exit_count", value: metric.watchdogTerminationCount)
                captureMetric(key: "app_exit.foreground.bad_access_exit_count", value: metric.badAccessTerminationCount)
                captureMetric(
                    key: "app_exit.foreground.illegal_instruction_exit_count",
                    value: metric.illegalInstructionTerminationCount
                )
                captureMetric(
                    key: "app_exit.foreground.memory_resource_limit_exit-count",
                    value: metric.memoryLimitTerminationCount
                )
                captureMetric(key: "app_exit.foreground.normal_app_exit_count", value: metric.normalTerminationCount)
            case let .backgroundTermination(metric):
                captureMetric(key: "app_exit.background.abnormal_exit_count", value: metric.abnormalTerminationCount)
                captureMetric(key: "app_exit.background.app_watchdog_exit_count", value: metric.watchdogTerminationCount)
                captureMetric(key: "app_exit.background.bad_access-exit_count", value: metric.badAccessTerminationCount)
                captureMetric(key: "app_exit.background.normal_app_exit_count", value: metric.normalTerminationCount)
                captureMetric(
                    key: "app_exit.background.memory_pressure_exit_count",
                    value: metric.systemPressureTerminationCount
                )
                captureMetric(
                    key: "app_exit.background.illegal_instruction_exit_count",
                    value: metric.illegalInstructionTerminationCount
                )
                captureMetric(
                    key: "app_exit.background.cpu_resource_limit_exit_count",
                    value: metric.highCPUTerminationCount
                )
                captureMetric(
                    key: "app_exit.background.memory_resource_limit_exit_count",
                    value: metric.memoryLimitTerminationCount
                )
                captureMetric(
                    key: "app_exit.background.suspended_with_locked_file_exit_count",
                    value: metric.fileLockTerminationCount
                )
                captureMetric(
                    key: "app_exit.background.background_task_assertion_timeout_exit_count",
                    value: metric.taskTimeoutTerminationCount
                )
            case let .hitchTime(metric):
                // Covers all tracked animations, unlike MXAnimationMetric's scroll-only ratio.
                captureMetric(key: "animation.hitch_time_ratio", value: metric.ratio)
            case let .totalForegroundTime(metric):
                captureMetric(key: "app_time.foreground_time", value: metric.value)
            case let .totalBackgroundTime(metric):
                captureMetric(key: "app_time.background_time", value: metric.value)
            case let .totalBackgroundAudioTime(metric):
                captureMetric(key: "app_time.background_audio_time", value: metric.value)
            case let .totalBackgroundLocationTime(metric):
                captureMetric(key: "app_time.background_location_time", value: metric.value)
            case let .cpuInstructionsCount(metric):
                // A double, as MXCPUMetric reports it.
                captureMetric(key: "cpu.instruction_count", value: Double(metric.value))
            case let .cpuTime(metric):
                captureMetric(key: "cpu.cpu_time", value: metric.value)
            case let .gpuTime(metric):
                captureMetric(key: "gpu.time", value: metric.value)
            case let .logicalDiskWrites(metric):
                captureMetric(key: "diskio.logical_write_count", value: metric.value)
            case let .peakMemory(metric):
                captureMetric(key: "memory.peak_memory_usage", value: metric.value)
            case let .suspendedMemory(metric):
                captureMetric(key: "memory.suspended_memory_average", value: metric.value.average)
            case let .pixelLuminance(metric):
                captureMetric(key: "display.pixel_luminance_average", value: metric.value.average)
            case let .signpostInterval(metric):
                reportSignpost(metric, configuration: configuration)
            case let .metalFrameRate(metric):
                reportMetalFrameRate(metric, configuration: configuration)
            default:
                break
            }
        }
    }

    @available(iOS 27.0, *)
    private func reportSignpost(_ metric: SignpostIntervalMetric, configuration: MetricKitConfiguration) {
        let span = configuration.tracer.spanBuilder(spanName: "MXSignpostMetric").startSpan()
        span.setAttribute(key: "signpost.name", value: metric.signpostName)
        span.setAttribute(key: "signpost.category", value: metric.signpostCategory)
        span.setAttribute(key: "signpost.count", value: metric.totalCount)
        if let cpuTime = metric.cpuTime {
            span.setAttribute(key: "signpost.cpu_time", value: cpuTime.attributeValue())
        }
        if let averageMemory = metric.averageMemory {
            span.setAttribute(key: "signpost.memory_average", value: averageMemory.average.attributeValue())
        }
        if let logicalWrites = metric.logicalWrites {
            span.setAttribute(key: "signpost.logical_write_count", value: logicalWrites.attributeValue())
        }
        if let hitchTimeRatio = metric.hitchTimeRatio {
            span.setAttribute(key: "signpost.hitch_time_ratio", value: hitchTimeRatio.attributeValue())
        }
        span.end()
    }

    /// New in iOS 27: one span per CAMetalLayer, like the signpost spans.
    @available(iOS 27.0, *)
    private func reportMetalFrameRate(_ metric: MetalFrameRateMetric, configuration: MetricKitConfiguration) {
        let span = configuration.tracer.spanBuilder(spanName: "MetalFrameRateMetric").startSpan()
        span.setAttribute(key: "metal.layer_name", value: metric.layerName)
        span.setAttribute(key: "metal.frames_per_second", value: metric.framesPerSecond.attributeValue())
        span.setAttribute(key: "metal.frame_count", value: metric.frameCount)
        span.setAttribute(key: "metal.active_drawing_duration", value: metric.activeDrawingDuration.attributeValue())
        span.end()
    }

    // MARK: - Diagnostics

    @available(iOS 27.0, *)
    func reportDiagnostics(report: DiagnosticReport, configuration: MetricKitConfiguration) {
        let span = configuration.tracer.spanBuilder(spanName: "MXDiagnosticPayload")
            .setStartTime(time: report.timeRange.start)
            .startSpan()
        defer { span.end() }

        func emit(
            _ namespace: String,
            _ namespacedAttributes: [String: AttributeValueConvertable],
            _ globalAttributes: [String: AttributeValueConvertable]
        ) {
            emitDiagnostic(
                namespace,
                namespacedAttributes: namespacedAttributes,
                globalAttributes: globalAttributes,
                timestamp: report.timeRange.end,
                observedTimestamp: Date(),
                logger: configuration.logger
            )
        }
        func stacktrace(_ tree: CallStackTree) -> String {
            stacktraceAttribute(appleJson: appleFormatJSON(tree), configuration: configuration)
        }

        switch report.result {
        case let .crash(crash):
            var (namespaced, global) = crashAttributes(
                exceptionCode: crash.exceptionCode.map { Int(truncatingIfNeeded: $0) },
                signal: crash.signal.map { Int32(truncatingIfNeeded: $0) },
                exceptionType: crash.exceptionType.map { Int32(truncatingIfNeeded: $0) },
                terminationReason: crash.terminationReason?.rawValue,
                objcException: crash.exceptionReason.map {
                    ObjectiveCException(
                        type: $0.exceptionType,
                        message: $0.composedMessage,
                        className: $0.className,
                        name: $0.exceptionName
                    )
                },
                stacktrace: stacktrace(crash.callStackTree)
            )
            if let terminationCategory = crash.terminationCategory {
                namespaced["exception.termination_category"] = terminationCategory.rawValue
            }
            emit("crash", namespaced, global)
        case let .hang(hang):
            emit("hang", ["hang_duration": hang.hangDuration], ["exception.stacktrace": stacktrace(hang.callStackTree)])
        case let .cpuException(exception):
            emit(
                "cpu_exception",
                ["total_cpu_time": exception.totalCPUTime, "total_sampled_time": exception.totalSampledTime],
                [:]
            )
        case let .diskWriteException(exception):
            emit("disk_write_exception", ["total_writes_caused": exception.totalBytesWritten], [:])
        case let .appLaunch(launch):
            emit("app_launch", ["launch_duration": launch.launchDuration], [:])
        case let .memoryException(exception):
            emit("memory_exception", [:], ["exception.stacktrace": stacktrace(exception.callStackTree)])
        @unknown default:
            break
        }
    }

    /// Writes a call stack tree in the JSON format of `MXCallStackTree.jsonRepresentation()`,
    /// so `useAppleStacktraceFormat` and `transformStackTrace` work the same on both paths.
    @available(iOS 27.0, *)
    func appleFormatJSON(_ tree: CallStackTree) -> Data {
        struct Frame: Encodable {
            let binaryUUID: String?
            let binaryName: String?
            let offsetIntoBinaryTextSegment: UInt64?
            let address: UInt64?
            let sampleCount: Int?
            let subFrames: [Frame]
        }
        struct CallStack: Encodable {
            let threadAttributed: Bool?
            let callStackRootFrames: [Frame]
        }
        struct Tree: Encodable {
            let callStackPerThread: Bool
            let callStacks: [CallStack]
        }

        func convert(_ frame: CallStackFrame) -> Frame {
            Frame(
                binaryUUID: frame.binaryUUID?.uuidString,
                binaryName: frame.binaryName(from: tree),
                offsetIntoBinaryTextSegment: frame.offsetIntoBinaryTextSegment,
                address: frame.address,
                sampleCount: frame.sampleCount,
                subFrames: frame.subFrames.map(convert)
            )
        }
        let appleTree = Tree(
            callStackPerThread: tree.callStackPerThread,
            callStacks: tree.callStackThreads.map {
                CallStack(threadAttributed: $0.threadAttributed, callStackRootFrames: $0.rootFrames.map(convert))
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(appleTree)) ?? Data()
    }
#endif
