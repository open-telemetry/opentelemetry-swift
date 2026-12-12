/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

// `OtlpConfiguration` and friends live in OpenTelemetryProtocolExporterCommon, which has no
// product of its own. Re-export it so importing an exporter module is enough to name them.
@_exported import OpenTelemetryProtocolExporterCommon
