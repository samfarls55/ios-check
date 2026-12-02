# ios-check

A reusable GitHub Actions workflow that builds an Expo app for the iOS simulator and runs its Maestro flows in light mode, dark mode, and the largest accessibility text size. It uploads every screenshot as one artifact.

It runs on GitHub-hosted macOS runners, which are free for public repos. It needs no secrets and no signing.

## Use it

Add `.github/workflows/ios-check.yml` to the app repo:

```yaml
name: ios-check

on:
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: ios-check-${{ github.ref }}
  cancel-in-progress: true

jobs:
  ios-check:
    uses: samfarls55/ios-check/.github/workflows/ios-check.yml@v1
```

Put Maestro flows in `.maestro/`, merge the workflow to the default branch, then start a run:

```sh
gh workflow run ios-check --ref <branch>
gh run download <run-id> -n ios-check
```

[`AGENTS.md`](AGENTS.md) covers the inputs, outputs, artifact layout, and releases.
