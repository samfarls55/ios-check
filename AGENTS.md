# ios-check

One reusable workflow, `.github/workflows/ios-check.yml`, and the scripts it runs from `scripts/`. App repos call it pinned to a major tag (`@v1`), so a fix here reaches every app once the tag moves. This repo holds no secrets and no app code; keep it that way, because it is public and callers run it with their own checkout.

## How a run works

1. `simulator.sh` starts booting the simulator early so it overlaps the build.
2. The native app is cached by its Expo fingerprint (`@expo/fingerprint`, iOS only) plus the runner image, Xcode version, and a hash of `build.sh`.
   - Cache miss: `build.sh prebuild`, restore `ios/Pods` and ccache, then `build.sh compile` (`pod install`, unsigned Release `xcodebuild` for the simulator, arm64 only). The `.app`, Pods, and ccache are saved.
   - Cache hit: `build.sh embed` bundles the current JS with `expo export:embed` into the cached `.app`. Hermes runs the plain JS bundle, so no `hermesc` is needed.
3. `run-flows.sh` installs the app and runs every flow in `<flows>/` once per variant: `light`, `dark`, `largest-text` (`simctl ui content_size accessibility-extra-extra-extra-large`). It runs all flows to the end, then fails the job if any flow failed.

## Inputs

| Input | Default | Meaning |
|---|---|---|
| `working-directory` | `.` | The Expo app's directory |
| `flows` | `.maestro` | Flow directory, relative to `working-directory`; `config.yaml` is skipped |
| `device` | `iPhone 17 Pro` | Simulator model, on the newest installed iOS runtime |
| `runner` | `macos-26` | Runner label |
| `node-version` | `24` | Node for `npm ci` |
| `retention-days` | `14` | Artifact lifetime |

The app must use npm (`package-lock.json`).

## Outputs

- Workflow output `result`: `pass` or `fail`.
- Job summary: build mode and timings, a pass/fail table per flow per variant, and the first error lines of each failure.
- Artifact `ios-check`:

  ```
  build/                         summary.txt, pod-install.log, xcodebuild.log, ccache.txt or export-embed.log
  results.tsv                    flow, variant, pass|fail, seconds
  <variant>/<flow>/
    takeScreenshot/*.png         the flow's named screenshots
    maestro.log
    debug/, hierarchy.json,      only on failure: Maestro's failure screenshot and command log,
    app.log, device.log, *.ips   the view hierarchy, the app's and device's logs, crash reports
  ```

Flows name a screenshot after every step (`takeScreenshot: 01-today`), select elements by `id` (the React Native `testID`), and start with `launchApp: { clearState: true }`.

## Security rules

- Job permissions stay `contents: read`. Never add `pull_request_target`, secrets, or write permissions.
- Pin third-party actions to a full commit SHA with the version in a comment. Pin Maestro by version and SHA-256 (`MAESTRO_VERSION`, `MAESTRO_SHA256`).

## Release

`main` is the working branch. Callers pin `v1`, a moving major tag, so every change to `main` is live for them only after the tag moves.

1. Commit the change to `main` and push.
2. Prove it from a caller branch first: point the caller at `@main`, run it, and check the artifact.
3. Tag and move the major tag:

   ```sh
   git tag v1.2.0 && git push origin v1.2.0
   git tag -f v1 && git push -f origin v1
   ```

A change that breaks callers (renamed input, new required input, changed artifact layout) gets a new major tag, `v2`, and each caller is updated to it.
