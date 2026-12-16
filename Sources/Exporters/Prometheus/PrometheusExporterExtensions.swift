/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if Prometheus

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

public enum PrometheusExporterExtensions {
  static let prometheusCounterType = "counter"
  static let prometheusGaugeType = "gauge"
  static let prometheusSummaryType = "summary"
  static let prometheusSummarySumPostFix = "_sum"
  static let prometheusSummaryCountPostFix = "_count"
  static let prometheusSummaryQuantileLabelName = "quantile"
  static let prometheusHistogramType = "histogram"
  static let prometheusHistogramSumPostFix = "_sum"
  static let prometheusHistogramCountPostFix = "_count"
  static let prometheusHistogramBucketPostFix = "_bucket"
  static let prometheusHistogramLeLabelName = "le"

  public static func writeMetricsCollection(exporter: PrometheusExporter) -> String {
    var output = ""
    let metrics = exporter.getMetrics()
    let now = String(Int64((Date().timeIntervalSince1970 * 1000.0).rounded()))

    metrics.forEach { metric in
      let prometheusMetric = PrometheusMetric(name: metric.name, description: metric.description)
      metric.data.points.forEach { metricData in
        let labels = metricData.attributes
        switch metric.type {
        case .DoubleSum:
          guard let sum = metricData as? DoublePointData else {
            break
          }
          output += PrometheusExporterExtensions
            .writeSum(
              prometheusMetric: prometheusMetric,
              timeStamp: now,
              labels: labels.mapValues { value in
                value.description
              },
              doubleValue: sum.value
            )
        case .LongSum:
          guard let sum = metricData as? LongPointData else {
            break
          }
          output += PrometheusExporterExtensions
            .writeSum(
              prometheusMetric: prometheusMetric,
              timeStamp: now,
              labels: labels.mapValues { value in
                value.description
              },
              doubleValue: Double(sum.value)
            )
        case .DoubleGauge:
          guard let gauge = metricData as? DoublePointData else { break }
          output += PrometheusExporterExtensions
            .writeGauge(
              prometheusMetric: prometheusMetric,
              timeStamp: now,
              labels: labels.mapValues { value in
                value.description
              },
              doubleValue: gauge.value
            )
        case .LongGauge:
          guard let gauge = metricData as? LongPointData else { break }
          output += PrometheusExporterExtensions
            .writeGauge(
              prometheusMetric: prometheusMetric,
              timeStamp: now,
              labels: labels.mapValues { value in
                value.description
              },
              doubleValue: Double(gauge.value)
            )
        case .Histogram:
          guard let histogram = metricData as? HistogramPointData else { break }
          let count = histogram.count
          let sum = histogram.sum
          let bucketsBoundaries = histogram.boundaries
          let bucketsCounts = histogram.counts
          output += PrometheusExporterExtensions
            .writeHistogram(
              prometheusMetric: prometheusMetric,
              timeStamp: now,
              labels: labels.mapValues { value in
                value.description
              },
              metricName: metric.name,
              sum: histogram.hasSum ? Double(sum) : nil,
              count: count,
              bucketsBoundaries: bucketsBoundaries,
              bucketsCounts: bucketsCounts
            )
        case .ExponentialHistogram:
          guard let histogram = metricData as? HistogramPointData else { break }
          let count = histogram.count
          let sum = histogram.sum
          let bucketsBoundaries = histogram.boundaries
          let bucketsCounts = histogram.counts
          output += PrometheusExporterExtensions
            .writeHistogram(
              prometheusMetric: prometheusMetric,
              timeStamp: now,
              labels: labels.mapValues { value in
                value.description
              },
              metricName: metric.name,
              sum: Double(sum),
              count: count,
              bucketsBoundaries: bucketsBoundaries,
              bucketsCounts: bucketsCounts
            )
        case .Summary:
          guard let summary = metricData as? SummaryPointData else { break }
          output += PrometheusExporterExtensions
            .writeSummary(prometheusMetric: prometheusMetric, timeStamp: now, summary: summary)
        }
      }
    }

    return output
  }

  private static func writeSum(prometheusMetric: PrometheusMetric, timeStamp: String, labels: [String: String], doubleValue: Double) -> String {
    var prometheusMetric = prometheusMetric
    prometheusMetric.type = prometheusCounterType
    let metricValue = PrometheusValue(labels: labels, value: doubleValue)
    prometheusMetric.values.append(metricValue)
    return prometheusMetric.write(timeStamp: timeStamp)
  }

  private static func writeGauge(prometheusMetric: PrometheusMetric, timeStamp: String, labels: [String: String], doubleValue: Double) -> String {
    var prometheusMetric = prometheusMetric
    prometheusMetric.type = prometheusGaugeType
    let metricValue = PrometheusValue(labels: labels, value: doubleValue)
    prometheusMetric.values.append(metricValue)
    return prometheusMetric.write(timeStamp: timeStamp)
  }

  private static func writeSummary(prometheusMetric: PrometheusMetric, timeStamp: String, summary: SummaryPointData) -> String {
    var pointLabels = PrometheusMetric.normalizedLabels(summary.attributes.mapValues { $0.description })
    pointLabels.removeValue(forKey: prometheusSummaryQuantileLabelName)

    var prometheusMetric = prometheusMetric
    prometheusMetric.type = prometheusSummaryType
    prometheusMetric.values.append(PrometheusValue(name: prometheusMetric.name + prometheusSummarySumPostFix,
                                                   labels: pointLabels,
                                                   value: summary.sum))
    prometheusMetric.values.append(PrometheusValue(name: prometheusMetric.name + prometheusSummaryCountPostFix,
                                                   labels: pointLabels,
                                                   value: Double(summary.count)))

    // Prometheus requires one sample per quantile, in increasing order.
    let quantiles = summary.values.filter { (0 ... 1).contains($0.quantile) }.sorted { $0.quantile < $1.quantile }
    var previousQuantile: Double?
    for point in quantiles where point.quantile != previousQuantile {
      pointLabels[prometheusSummaryQuantileLabelName] = String(point.quantile)
      prometheusMetric.values.append(PrometheusValue(labels: pointLabels, value: point.value))
      previousQuantile = point.quantile
    }
    return prometheusMetric.write(timeStamp: timeStamp)
  }

  // A point may carry neither bucket counts nor bounds. Otherwise it needs one more count than bounds,
  // non-negative counts, strictly increasing bounds, and a count equal to the bucket total.
  private static func hasValidBucketLayout(count: UInt64, boundaries: [Double], counts: [Int]) -> Bool {
    if counts.isEmpty, boundaries.isEmpty {
      return true
    }
    return counts.count == boundaries.count + 1
      && counts.allSatisfy { $0 >= 0 }
      && zip(boundaries, boundaries.dropFirst()).allSatisfy { $0 < $1 }
      && bucketTotal(counts) == count
  }

  private static func bucketTotal(_ counts: [Int]) -> UInt64? {
    var total: UInt64 = 0
    for count in counts {
      let (sum, overflow) = total.addingReportingOverflow(UInt64(count))
      if overflow { return nil }
      total = sum
    }
    return total
  }

  private static func writeHistogram(prometheusMetric: PrometheusMetric, timeStamp: String, labels: [String: String], metricName: String, sum: Double?, count: UInt64, bucketsBoundaries: [Double], bucketsCounts: [Int]) -> String {
    guard hasValidBucketLayout(count: count, boundaries: bucketsBoundaries, counts: bucketsCounts) else {
      OpenTelemetry.instance.feedbackHandler?("Skipped a histogram point of \(metricName) because its buckets do not fit its bounds or count")
      return ""
    }

    var pointLabels = PrometheusMetric.normalizedLabels(labels)
    pointLabels.removeValue(forKey: prometheusHistogramLeLabelName)

    var prometheusMetric = prometheusMetric
    prometheusMetric.type = prometheusHistogramType
    if let sum {
      prometheusMetric.values.append(PrometheusValue(name: metricName + prometheusHistogramSumPostFix, labels: pointLabels, value: sum))
    }
    prometheusMetric.values.append(PrometheusValue(name: metricName + prometheusHistogramCountPostFix, labels: pointLabels, value: Double(count)))

    var cumulativeCount: UInt64 = 0
    var bucketLabels = pointLabels
    for i in bucketsBoundaries.indices {
      cumulativeCount += UInt64(bucketsCounts[i])
      bucketLabels[prometheusHistogramLeLabelName] = String(bucketsBoundaries[i])
      prometheusMetric.values.append(PrometheusValue(name: metricName + prometheusHistogramBucketPostFix,
                                                     labels: bucketLabels,
                                                     value: Double(cumulativeCount)))
    }
    bucketLabels[prometheusHistogramLeLabelName] = "+Inf"
    prometheusMetric.values.append(PrometheusValue(name: metricName + prometheusHistogramBucketPostFix,
                                                   labels: bucketLabels,
                                                   value: Double(count)))
    return prometheusMetric.write(timeStamp: timeStamp)
  }
}

#endif
