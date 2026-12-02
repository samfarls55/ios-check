#!/usr/bin/env bash
# Starts booting a $DEVICE simulator on the newest iOS runtime and exports its UDID.
# Booting runs in the background while the app installs and builds; run-flows.sh waits for it.
set -euo pipefail

runtime=$(xcrun simctl list runtimes available -j |
  jq -r '[.runtimes[] | select(.platform == "iOS")] | sort_by(.version | split(".") | map(tonumber)) | last | .identifier')

udid=$(xcrun simctl list devices available -j |
  jq -r --arg rt "$runtime" --arg name "$DEVICE" '.devices[$rt][]? | select(.name == $name) | .udid' | head -1)

if [[ -z "$udid" ]]; then
  type=$(xcrun simctl list devicetypes -j | jq -r --arg name "$DEVICE" '.devicetypes[] | select(.name == $name) | .identifier')
  [[ -n "$type" ]] || { echo "::error::No simulator model named '$DEVICE' on this runner"; exit 1; }
  udid=$(xcrun simctl create ios-check "$type" "$runtime")
fi

echo "Simulator: $DEVICE on $runtime ($udid)"
echo "UDID=$udid" >> "$GITHUB_ENV"
# simctl boot blocks until the device is up (about 90s), so let it finish in the background.
nohup xcrun simctl boot "$udid" > "$RUNNER_TEMP/simulator-boot.log" 2>&1 &
