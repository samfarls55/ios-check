#!/usr/bin/env bash
# Builds the Expo app in the current directory for the iOS simulator, unsigned, with the
# JS bundle embedded (Release), into $APP_DIR/<Name>.app.
#
#   build.sh prebuild   generate ios/ (CocoaPods restore runs between these two steps)
#   build.sh compile    pod install + xcodebuild
#   build.sh embed      the native app came from cache: bundle the current JS into it
set -euo pipefail

log="$OUT/build"
mkdir -p "$log"

case "$1" in
  prebuild)
    npx expo prebuild --platform ios --no-install
    # Let Xcode compile through ccache, whose cache survives between runs.
    jq '. + {"apple.ccacheEnabled": "true"}' ios/Podfile.properties.json > "$RUNNER_TEMP/props.json"
    mv "$RUNNER_TEMP/props.json" ios/Podfile.properties.json
    command -v ccache > /dev/null || brew install --quiet ccache
    ;;

  compile)
    start=$SECONDS
    (cd ios && pod install) > "$log/pod-install.log" 2>&1 || { tail -80 "$log/pod-install.log"; exit 1; }
    pods=$((SECONDS - start))

    # Release embeds the JS bundle. The overrides below only skip optimization and dSYMs,
    # which cuts compile time without changing what the app does.
    workspace=$(ls -d ios/*.xcworkspace | head -1)
    scheme=$(basename "$workspace" .xcworkspace)
    ccache --zero-stats > /dev/null
    start=$SECONDS
    # RN's ccache-clang.sh runs $CCACHE_BINARY, which pod install only sets as a build
    # setting. Xcode doesn't pass build settings to the compiler, so export it here.
    if ! CCACHE_BINARY=$(command -v ccache) xcodebuild build \
      -workspace "$workspace" \
      -scheme "$scheme" \
      -configuration Release \
      -sdk iphonesimulator \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$RUNNER_TEMP/derived" \
      -showBuildTimingSummary \
      ARCHS=arm64 \
      CODE_SIGNING_ALLOWED=NO \
      COMPILER_INDEX_STORE_ENABLE=NO \
      DEBUG_INFORMATION_FORMAT=dwarf \
      GCC_OPTIMIZATION_LEVEL=0 \
      SWIFT_OPTIMIZATION_LEVEL=-Onone \
      SWIFT_COMPILATION_MODE=singlefile \
      > "$log/xcodebuild.log" 2>&1; then
      grep -E 'error:|BUILD FAILED' "$log/xcodebuild.log" | head -40
      tail -60 "$log/xcodebuild.log"
      exit 1
    fi
    xcode=$((SECONDS - start))
    ccache --show-stats --verbose > "$log/ccache.txt" || true
    sed -n '/Build Timing Summary/,$p' "$log/xcodebuild.log" | head -40

    rm -rf "$APP_DIR"
    mkdir -p "$APP_DIR"
    cp -R "$RUNNER_TEMP"/derived/Build/Products/Release-iphonesimulator/*.app "$APP_DIR/"
    echo "Native build: pod install ${pods}s, xcodebuild ${xcode}s, ccache $(grep -m1 -E '^ *Hits:' "$log/ccache.txt" | tr -s ' ')" |
      tee "$log/summary.txt"
    ;;

  embed)
    app=$(ls -d "$APP_DIR"/*.app | head -1)
    entry=$(node -e "require('expo/scripts/resolveAppEntry')" "$PWD" ios absolute)
    start=$SECONDS
    # Hermes runs plain JS as well as bytecode, so the bundle needs no hermesc here.
    rm -rf "$app/assets" "$app/main.jsbundle"
    npx expo export:embed \
      --platform ios \
      --dev false \
      --reset-cache \
      --entry-file "$entry" \
      --bundle-output "$app/main.jsbundle" \
      --assets-dest "$app" \
      > "$log/export-embed.log" 2>&1 || { tail -60 "$log/export-embed.log"; exit 1; }
    echo "Native build from cache; JS bundle embedded in $((SECONDS - start))s" | tee "$log/summary.txt"
    ;;

  *)
    echo "usage: build.sh prebuild|compile|embed" >&2
    exit 2
    ;;
esac
