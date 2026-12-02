# ios-check

One reusable workflow, `.github/workflows/ios-check.yml`, and the scripts it runs from `scripts/`. App repos call it pinned to a major tag (`@v1`), so a fix here reaches every app once the tag moves. This repo holds no secrets and no app code; keep it that way, because it is public and callers run it with their own checkout.

## How a run works

1. `simulator.sh` starts booting the simulator in the background so it overlaps the build. `node_modules` is cached by `package-lock.json`; `npm ci` runs only on a miss.
2. The native app is cached by its Expo fingerprint (`@expo/fingerprint`, iOS only) plus the runner image, Xcode version, and a hash of `build.sh`.
   - Cache miss: `build.sh prebuild`, restore `ios/Pods` and ccache, then `build.sh compile` (`pod install`, unsigned Release `xcodebuild` for the simulator, arm64 only). The `.app`, Pods, and ccache are saved.
   - Cache hit: `build.sh embed` bundles the current JS with `expo export:embed` into the cached `.app`. Hermes runs the plain JS bundle, so no `hermesc` is needed.
3. `run-flows.sh` installs the app and runs all flows in `<flows>/` as one Maestro suite per variant: `light`, `dark`, `largest-text` (`simctl ui content_size accessibility-extra-extra-extra-large`). One suite per variant, because each Maestro start reinstalls its XCTest driver (~40s). Every flow runs to its end in every variant; the job fails afterwards if any flow failed.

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
  build/                  summary.txt, pod-install.log, xcodebuild.log, ccache.txt or export-embed.log
  results.tsv             flow, variant, pass|fail, seconds, first error line
  <variant>/
    maestro.log           console output; report.xml is the JUnit report
    <flow>/*.png          the flow's named screenshots
    <flow>/commands.json  every step with timing; a failed step adds its own screenshot and view hierarchy
    app.log, device.log,  only when a flow in this variant failed: the app's log (info and up), the
    *.ips                 device's errors, faults, and SpringBoard lines, and crash reports
  ```

## Flow conventions

- Name the file after the flow (`open-person.yaml`) and leave out `name:`, so folders and results use the file name.
- Select elements by `id` (the React Native `testID`).
- Follow every step with a numbered `takeScreenshot` (`01-today`).
- Start with `launchApp`. Add `clearState: true` only when the app keeps data on the device; it costs ~20s per flow per variant.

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

## Gotchas

Each of these cost a run to find. Keep them true when you change the scripts.

- Inside a reusable workflow, `github.job_workflow_sha` is empty. Check the scripts out at `job.workflow_sha` from `job.workflow_repository`, or callers silently run `main` instead of their pinned tag.
- A cold build takes about 35 min on the 3-core runner, so the job timeout is 60. Lower it and a run whose steps all pass gets cancelled.
- Actions caches are branch-scoped: a run reads only its own branch's caches and the default branch's. Callers dispatch on feature branches and never on `main`, so a branch's first run is a cold build with 0 ccache hits, even when only JS changed (Kenna, 2026-12-02: 37 min cold; then 17.5 min from cache with the JS embedded in 59s). A native rebuild with a warm ccache only happens on a branch's second native change, and hasn't been timed.
- The cold build is fast only because of the build settings in `build.sh` (dwarf, `-O0`/`-Onone`, singlefile, arm64 only, no index store). They halved it, and the app is still Release, so the JS stays embedded and no Metro server is needed.
- A cache hit swaps a plain-JS bundle into the cached `.app` with `expo export:embed`. That breaks if an app turns on `RCTUseAssetCatalog`; such an app needs a full build every run.
- The full simulator log is about 256 MB per variant. Keep `device.log` trimmed to the variant's time window.
- In a caller repo, `gh workflow run` can't find a dispatch-only workflow until the workflow is on the default branch.
