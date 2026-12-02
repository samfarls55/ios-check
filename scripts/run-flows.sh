#!/usr/bin/env bash
# Installs $APP_DIR/*.app on simulator $UDID and runs every Maestro flow in $FLOWS once per
# variant. Never stops early: each flow runs in each variant, and every result is recorded.
#
# Output, in $OUT/<variant>/<flow>/:
#   *.png                 the flow's named screenshots
#   maestro.log, debug/   Maestro's console output and timed command log
#   on a failure also:    hierarchy.json, app.log, device.log, crash reports,
#                         and Maestro's failure screenshot in debug/
set -uo pipefail
shopt -s nullglob

app=$(ls -d "$APP_DIR"/*.app | head -1)
bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
executable=$(plutil -extract CFBundleExecutable raw "$app/Info.plist")

flows=()
flows_dir=$(cd "$FLOWS" && pwd)
for flow in "$flows_dir"/*.yaml "$flows_dir"/*.yml; do
  [[ "$(basename "$flow")" == config.y*ml ]] || flows+=("$flow")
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
failed=0

for variant in "${variants[@]}"; do
  case "$variant" in
    light) appearance=light size=large ;;
    dark) appearance=dark size=large ;;
    largest-text) appearance=light size=accessibility-extra-extra-extra-large ;;
  esac
  xcrun simctl ui "$UDID" appearance "$appearance"
  xcrun simctl ui "$UDID" content_size "$size"

  for flow in "${flows[@]}"; do
    name=$(basename "${flow%.*}")
    dir="$OUT/$variant/$name"
    mkdir -p "$dir"
    echo "::group::$name ($variant)"

    # Start each flow from a fresh process so the variant's settings apply.
    xcrun simctl terminate "$UDID" "$bundle_id" 2> /dev/null
    touch "$dir/.start"
    xcrun simctl spawn "$UDID" log stream --style compact --level debug \
      --predicate "process == \"$executable\"" > "$dir/app.log" 2>&1 &
    logger=$!
    start=$SECONDS

    # takeScreenshot saves relative to the working directory, so run from the flow's folder.
    (cd "$dir" && maestro --device "$UDID" test \
      --test-output-dir "$dir" \
      --debug-output "$dir/debug" \
      --flatten-debug-output \
      "$flow" > "$dir/maestro.log" 2>&1)
    status=$?
    seconds=$((SECONDS - start))
    kill "$logger" 2> /dev/null
    cat "$dir/maestro.log"

    if [[ $status -eq 0 ]]; then
      result=pass
      rm -f "$dir/app.log"
    else
      result=fail
      failed=$((failed + 1))
      maestro --device "$UDID" hierarchy > "$dir/hierarchy.json" 2> "$dir/hierarchy.err" || true
      xcrun simctl spawn "$UDID" log show --last 5m --style compact > "$dir/device.log" 2>&1
      for report in ~/Library/Logs/DiagnosticReports/"$executable"*; do
        [[ "$report" -nt "$dir/.start" ]] && cp "$report" "$dir/"
      done
    fi
    rm -f "$dir/.start"
    printf '%s\t%s\t%s\t%s\n' "$name" "$variant" "$result" "$seconds" >> "$results"
    echo "::endgroup::"
    [[ $result == pass ]] || echo "::error title=$name ($variant)::Flow failed. See $variant/$name/ in the ios-check artifact."
  done
done

# Job summary: one row per flow, one column per variant, then the first error of each failure.
{
  echo "## iOS check"
  echo
  [[ -f "$OUT/build/summary.txt" ]] && { cat "$OUT/build/summary.txt"; echo; }
  printf '| Flow |'; printf ' %s |' "${variants[@]}"; echo
  printf '|---|'; printf -- '---|%.0s' "${variants[@]}"; echo
  for flow in "${flows[@]}"; do
    name=$(basename "${flow%.*}")
    row="| $name |"
    for variant in "${variants[@]}"; do
      cell=$(awk -F'\t' -v n="$name" -v v="$variant" '$1 == n && $2 == v { print ($3 == "pass" ? "✅ pass" : "❌ fail") " (" $4 "s)" }' "$results")
      row="$row $cell |"
    done
    echo "$row"
  done
  if [[ $failed -gt 0 ]]; then
    echo
    echo "### Failures"
    awk -F'\t' '$3 == "fail" { print $2 "/" $1 }' "$results" | while read -r path; do
      echo
      echo "**$path**"
      echo '```'
      grep -iE 'FAILED|not found|error|assert' "$OUT/$path/maestro.log" | head -8
      echo '```'
    done
  fi
  echo
  echo "Screenshots and logs: \`gh run download $GITHUB_RUN_ID -n ios-check\`"
} >> "$GITHUB_STEP_SUMMARY"

if [[ $failed -gt 0 ]]; then
  echo "result=fail" >> "$GITHUB_OUTPUT"
  exit 1
fi
echo "result=pass" >> "$GITHUB_OUTPUT"
