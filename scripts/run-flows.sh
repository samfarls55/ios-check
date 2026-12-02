#!/usr/bin/env bash
# Installs $APP_DIR/*.app on simulator $UDID and runs every Maestro flow in $FLOWS once per
# variant, as one Maestro suite per variant (each Maestro start costs ~1 min).
# Never stops early: every flow runs in every variant, and every result is recorded.
#
# Output, in $OUT/<variant>/:
#   <flow>/*.png          the flow's named screenshots
#   <flow>/commands.json  every step with timing; a failed step also leaves its screenshot
#                         and view hierarchy in <flow>/
#   maestro.log           Maestro's console output; report.xml is its JUnit report
#   on a failure also:    app.log, device.log, crash reports (*.ips)
set -uo pipefail
shopt -s nullglob

app=$(ls -d "$APP_DIR"/*.app | head -1)
bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
executable=$(plutil -extract CFBundleExecutable raw "$app/Info.plist")

flows_dir=$(cd "$FLOWS" && pwd)
flows=()
for flow in "$flows_dir"/*.yaml "$flows_dir"/*.yml; do
  [[ "$(basename "$flow")" == config.y*ml ]] || flows+=("$(basename "${flow%.*}")")
done
if [[ ${#flows[@]} -eq 0 ]]; then
  echo "::error::No Maestro flows in $FLOWS"
  echo "result=fail" >> "$GITHUB_OUTPUT"
  exit 1
fi

xcrun simctl bootstatus "$UDID" -b > /dev/null
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl install "$UDID" "$app"

variants=(light dark largest-text)
results="$OUT/results.tsv"
: > "$results"

for variant in "${variants[@]}"; do
  case "$variant" in
    light) appearance=light size=large ;;
    dark) appearance=dark size=large ;;
    largest-text) appearance=light size=accessibility-extra-extra-extra-large ;;
  esac
  dir="$OUT/$variant"
  mkdir -p "$dir"
  echo "::group::$variant"

  xcrun simctl terminate "$UDID" "$bundle_id" 2> /dev/null
  xcrun simctl ui "$UDID" appearance "$appearance"
  xcrun simctl ui "$UDID" content_size "$size"
  touch "$dir/.start"
  started=$(date '+%Y-%m-%d %H:%M:%S')
  xcrun simctl spawn "$UDID" log stream --style compact --level info \
    --predicate "process == \"$executable\"" > "$dir/app.log" 2>&1 &
  logger=$!

  (cd "$dir" && maestro --device "$UDID" test \
    --format junit --output "$dir/report.xml" \
    --test-output-dir "$dir" \
    --debug-output "$dir" \
    --flatten-debug-output \
    "$flows_dir" > "$dir/maestro.log" 2>&1)
  kill "$logger" 2> /dev/null
  cat "$dir/maestro.log"

  # Maestro files screenshots under <flow>/takeScreenshot/; lift them up beside the rest.
  for shot in "$dir"/*/takeScreenshot/*.png; do mv "$shot" "$(dirname "$(dirname "$shot")")/"; done
  rmdir "$dir"/*/takeScreenshot 2> /dev/null

  # One line per flow: flow, variant, pass|fail, seconds, first error line.
  python3 - "$dir/report.xml" "$variant" "${flows[@]}" >> "$results" << 'PY'
import sys, xml.etree.ElementTree as ET
report, variant, flows = sys.argv[1], sys.argv[2], sys.argv[3:]
try:
    cases = {c.get("name"): c for c in ET.parse(report).iter("testcase")}
except (OSError, ET.ParseError):
    cases = {}
for flow in flows:
    case = cases.get(flow)
    if case is None:
        print(f"{flow}\t{variant}\tfail\t0\tNo result from Maestro; see maestro.log")
        continue
    failure = case.find("failure")
    if failure is None:
        failure = case.find("error")
    message = ""
    if failure is not None:
        text = failure.get("message") or failure.text or ""
        message = next(iter(text.strip().splitlines()), "failed")
    seconds = round(float(case.get("time") or 0))
    print(f"{flow}\t{variant}\t{'fail' if failure is not None else 'pass'}\t{seconds}\t{message}")
PY

  if grep -q $'\tfail\t' <(awk -F'\t' -v v="$variant" '$2 == v' "$results"); then
    # The whole device log runs to ~250 MB per variant; keep errors, faults, and SpringBoard.
    xcrun simctl spawn "$UDID" log show --start "$started" --style compact \
      --predicate 'messageType == error OR messageType == fault OR process == "SpringBoard"' > "$dir/device.log" 2>&1
    for report in ~/Library/Logs/DiagnosticReports/"$executable"*; do
      [[ "$report" -nt "$dir/.start" ]] && cp "$report" "$dir/"
    done
  else
    rm -f "$dir/app.log"
  fi
  rm -f "$dir/.start"
  echo "::endgroup::"
done

failed=$(awk -F'\t' '$3 == "fail"' "$results" | wc -l | tr -d ' ')
awk -F'\t' '$3 == "fail" { print "::error title=" $1 " (" $2 ")::" $5 }' "$results"

# Job summary: one row per flow, one column per variant, then the first error of each failure.
{
  echo "## iOS check"
  echo
  [[ -f "$OUT/build/summary.txt" ]] && { cat "$OUT/build/summary.txt"; echo; }
  printf '| Flow |'; printf ' %s |' "${variants[@]}"; echo
  printf '|---|'; printf -- '---|%.0s' "${variants[@]}"; echo
  for flow in "${flows[@]}"; do
    row="| $flow |"
    for variant in "${variants[@]}"; do
      row="$row $(awk -F'\t' -v f="$flow" -v v="$variant" '$1 == f && $2 == v { print ($3 == "pass" ? "✅ pass" : "❌ fail") " (" $4 "s)" }' "$results") |"
    done
    echo "$row"
  done
  if [[ $failed -gt 0 ]]; then
    echo
    echo "### Failures"
    echo
    awk -F'\t' '$3 == "fail" { print "- **" $2 "/" $1 "**: `" $5 "`" }' "$results"
    echo
    echo "Each failed flow's folder holds the failing step's screenshot and view hierarchy; its variant folder holds \`app.log\` and \`device.log\`."
  fi
  echo
  echo "Screenshots and logs: \`gh run download $GITHUB_RUN_ID -n ios-check\`"
} >> "$GITHUB_STEP_SUMMARY"

if [[ $failed -gt 0 ]]; then
  echo "result=fail" >> "$GITHUB_OUTPUT"
  exit 1
fi
echo "result=pass" >> "$GITHUB_OUTPUT"
