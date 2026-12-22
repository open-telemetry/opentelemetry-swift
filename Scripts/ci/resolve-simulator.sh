#!/bin/bash
set -euo pipefail

# Resolves the UDID of an available simulator for a given platform.
# Picks the first device from the newest available runtime, or from the
# oldest with --oldest. --device keeps only devices whose name starts with
# the given prefix, such as iPad.
#
# Usage: ./Scripts/ci/resolve-simulator.sh <platform> [--oldest] [--device <prefix>]
#   platform: iOS, tvOS, watchOS, visionOS
#
# Output: prints the UDID to stdout

PLATFORM="${1:?Usage: $0 <platform> (iOS|tvOS|watchOS|visionOS) [--oldest] [--device <prefix>]}"
shift
ORDER="newest"
DEVICE_PREFIX=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --oldest) ORDER="oldest"; shift ;;
    --device) DEVICE_PREFIX="$2"; shift 2 ;;
    *) echo "Unknown option $1" >&2; exit 1 ;;
  esac
done

UDID=$(xcrun simctl list devices "$PLATFORM" available -j \
  | jq -r --arg order "$ORDER" --arg prefix "$DEVICE_PREFIX" '
    .devices | to_entries | sort_by(.key)
    | if $order == "newest" then reverse else . end
    | map(.value |= map(select(.name | startswith($prefix))))
    | map(select(.value | length > 0)) | first | .value | first | .udid')

if [[ -z "$UDID" || "$UDID" == "null" ]]; then
  echo "Error: no available $PLATFORM simulator found" >&2
  exit 1
fi

echo "$UDID"
