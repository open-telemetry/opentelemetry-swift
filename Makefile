PROJECT_NAME="opentelemetry-swift-Package"

IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 17,arch=arm64
TVOS_DESTINATION ?= platform=tvOS Simulator,name=Apple TV 4K (3rd generation)
WATCHOS_DESTINATION ?= platform=watchOS Simulator,name=Apple Watch Series 11 (46mm)
VISIONOS_DESTINATION ?= platform=visionOS Simulator,name=Apple Vision Pro,OS=26.2


# Xcode's -suppress-warnings conflicts with SwiftASN1's -Werror (#1385).
XCODEBUILD_OPTIONS_IOS=\
	SWIFT_SUPPRESS_WARNINGS=NO \
	-configuration Debug \
	-destination '$(IOS_DESTINATION)' \
	-scheme $(PROJECT_NAME) \
	-test-iterations 5 \
    -retry-tests-on-failure \
	-workspace .

XCODEBUILD_OPTIONS_TVOS=\
	SWIFT_SUPPRESS_WARNINGS=NO \
	-configuration Debug \
	-destination '$(TVOS_DESTINATION)' \
	-scheme $(PROJECT_NAME) \
	-test-iterations 5 \
    -retry-tests-on-failure \
	-workspace .

XCODEBUILD_OPTIONS_WATCHOS=\
	SWIFT_SUPPRESS_WARNINGS=NO \
	-configuration Debug \
	-destination '$(WATCHOS_DESTINATION)' \
	-scheme $(PROJECT_NAME) \
	-test-iterations 5 \
    -retry-tests-on-failure \
	-workspace .

XCODEBUILD_OPTIONS_VISIONOS=\
	SWIFT_SUPPRESS_WARNINGS=NO \
	-configuration Debug \
	-destination '$(VISIONOS_DESTINATION)' \
	-scheme $(PROJECT_NAME) \
	-test-iterations 5 \
    -retry-tests-on-failure \
	-workspace .

.PHONY: setup-brew
setup-brew:
	brew update && brew install xcbeautify

.PHONY: build-ios
build-ios:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_IOS) build | xcbeautify

.PHONY: build-tvos
build-tvos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_TVOS) build | xcbeautify

.PHONY: build-watchos
build-watchos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_WATCHOS) build | xcbeautify

.PHONY: build-visionOS
build-visionos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_VISIONOS) build | xcbeautify

.PHONY: build-for-testing-ios
build-for-testing-ios:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_IOS) build-for-testing | xcbeautify

.PHONY: build-for-testing-tvos
build-for-testing-tvos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_TVOS) build-for-testing | xcbeautify

.PHONY: build-for-testing-watchos
build-for-testing-watchos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild OTHER_LDFLAGS="$(OTHER_LDFLAGS) -fprofile-instr-generate" $(XCODEBUILD_OPTIONS_WATCHOS) build-for-testing | xcbeautify

.PHONY: build-for-testing-visionos
build-for-testing-visionos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_VISIONOS) build-for-testing | xcbeautify

.PHONY: test-ios
test-ios:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_IOS) test | xcbeautify

.PHONY: test-tvos
test-tvos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_TVOS) test | xcbeautify

.PHONY: test-watchos
test-watchos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_WATCHOS) test | xcbeautify

.PHONY: test-visionos
test-visionos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_VISIONOS) test | xcbeautify

.PHONY: test-without-building-ios
test-without-building-ios:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_IOS) test-without-building | xcbeautify

.PHONY: test-without-building-tvos
test-without-building-tvos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_TVOS) test-without-building | xcbeautify

.PHONY: test-without-building-watchos
test-without-building-watchos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_WATCHOS) test-without-building | xcbeautify

.PHONY: test-without-building-visionos
test-without-building-visionos:
	set -o pipefail && OTEL_SWIFT_ENABLE_ALL_TRAITS=1 xcodebuild $(XCODEBUILD_OPTIONS_VISIONOS) test-without-building | xcbeautify

# Runs the whole suite under Thread Sanitizer with the concurrency stress
# tests enabled (they are skipped in a normal `swift test`).
.PHONY: test-tsan
test-tsan:
	OTEL_CONCURRENCY_TESTS=1 TSAN_OPTIONS=suppressions=$(CURDIR)/.github/tsan-suppressions.txt swift test --enable-all-traits --sanitize=thread

# Integration tests: runs Examples/HackerNewsDemo in the iOS simulator against a
# local mock collector and asserts on the exported OTLP payloads.
# See Tests/IntegrationTests/README.md.
IOS_SIMULATOR_UDID ?=

INTEG_SIMULATOR_FLAG=$(if $(IOS_SIMULATOR_UDID),--simulator '$(IOS_SIMULATOR_UDID)',)

.PHONY: integ-tests-ios
integ-tests-ios:
	./Scripts/run-integration-tests.sh $(INTEG_SIMULATOR_FLAG)

# Split variants so CI can cache the demo app build between the two steps.
.PHONY: integ-build-ios
integ-build-ios:
	./Scripts/run-integration-tests.sh $(INTEG_SIMULATOR_FLAG) --build-only

.PHONY: integ-tests-without-building-ios
integ-tests-without-building-ios:
	./Scripts/run-integration-tests.sh $(INTEG_SIMULATOR_FLAG) --skip-build
