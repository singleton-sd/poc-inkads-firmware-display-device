# Contributing to InkAds display-device firmware

## Conventional Commits

Use a Conventional Commit title for every pull request and include a ticket
reference at the end. This repository uses squash merging, so the pull-request
title becomes the commit that the main-merge release job evaluates.

```text
<type>(optional-scope): <description> [ABC-123]
```

Common types:

- `feat`: user-visible functionality; normally a minor version bump.
- `fix`: a bug fix; normally a patch version bump.
- `perf`: a user-visible performance improvement; normally a patch bump.
- `refactor` and `revert`: normally a patch bump.
- `docs`, `test`, `build`, `ci`, `chore`: maintenance changes that do not
  trigger a release by themselves.

Examples:

```text
feat(ota): check the stable channel for firmware updates [POC-247]
fix(wifi): recover after an access point disconnects [POC-247]
docs: describe initial device provisioning [POC-247]
```

Use `!` and a `BREAKING CHANGE:` footer when compatibility is intentionally
broken:

```text
feat(manifest)!: require schema version 2 [POC-247]
```

The pull-request title check enforces the shape, accepted types, and required
ticket reference. After merge to `main`, `scripts/release_plan.sh` uses those
commits to choose the next semantic version. Release notes are published on
the GitHub Release for the tag, not by rewriting `CHANGELOG.md`.

For local commits, the repo-managed hooks derive the ticket from a matching
branch name such as `feature/POC-247-conventional-commit-hooks` and append it
to the commit subject automatically. If you type a different ticket manually,
the commit is rejected.

## Local hook setup

Install the repo-managed Git hooks once per clone:

```sh
git config core.hooksPath .githooks
```

After that:

- `prepare-commit-msg` appends the branch ticket to valid Conventional Commit
  subjects on `feature/...` and `hotfix/...` branches
- `commit-msg` validates the final subject and blocks ticket mismatches
- CI stamps `[POC-123]` onto a pull-request title when the branch is
  `feature/POC-123-...` or `hotfix/POC-123-...` and the title has no ticket
  suffix. `gh pr create --title` bypasses local hooks, so this is what keeps
  squash-merge titles valid. CI then runs
  `scripts/check-conventional-title.sh` against the final title. It does not
  overwrite a different ticket that is already present.

## Release process

Do not open a version-bump PR. The Release workflow commits version files
to `main` using the **singleton-release** GitHub App, which Pato adds to
the default-branch ruleset bypass list. It never falls back to
`GITHUB_TOKEN` for that push.

1. Merge Conventional Commits into `main`.
2. The Release workflow runs `scripts/release_plan.sh`. If there are
   releasable commits since the last `v*` tag, it updates `version.json`,
   `src/config/DeviceConfig.h`, and `CHANGELOG.md` (via `git-cliff`),
   commits `chore(release): vX.Y.Z [skip ci]`, tags `vX.Y.Z`, and pushes
   the commit and tag to `main`. With no `v*` tag the planner exits
   nonzero unless you pass `--bootstrap` to start from `0.0.0`.
3. Loops are prevented by that `chore(release):` commit message (and
   `[skip ci]`), not by skipping `github-actions[bot]`. GitHub skips
   `push` and `pull_request` workflows when that skip token appears
   anywhere in the HEAD commit subject or body, not only on the
   version-bump commit. Do not copy the release commit text into other
   commit messages, or Firmware build and Conventional PR title will not
   run on the pull request.
4. Maintenance commits (`docs`, `test`, `build`, `ci`, `chore`) do not
   create a release by themselves. `feat` is a minor bump, `fix` / `perf`
   / `refactor` / `revert` are patch bumps, and a breaking change is a
   major bump.
5. The same run calls `firmware-release.yml` with the new tag and commit
   SHA. That job compiles every `targets.json` row and attaches
   `inkads-{filename}-{suffix}-v{version}.bin` assets,
   `inkads-manifest.json`, and remaining `dist/*.bin` extras to the
   GitHub Release. Republish an existing tag from Actions → Firmware
   release on `main`; the job overlays current `scripts/` onto the tag
   so historical tags still compile.

`version.json` is the canonical firmware version and must match
`INKADS_FIRMWARE_VERSION` in `DeviceConfig.h`. `scripts/compile.sh
--version X.Y.Z` is an optional override that defaults to `version.json`.
GitHub Releases also get generated notes.

Each workflow is split so the App key never shares a job with repo code
(singleton-sd/.github#110, #118):

- `release.yml` job `plan` (read-only, no secrets, no `id-token`) runs
  `release_plan.sh`, git-cliff and `check-firmware-version.mjs`, makes the
  release commit and annotated tag locally and uploads them as a git bundle.
  Job `push` runs no repo code: it checks the bundle with bash, git and jq
  (one `chore(release): vX.Y.Z [skip ci]` commit by `singleton-release[bot]`
  on the planned commit, only the three release files, version lines only,
  changelog lines only added, an annotated tag one semver step above the last
  one), then mints the token and pushes main and the tag in one atomic push.
  `scripts/test/release-bundle.test.sh` runs that check against good and bad
  bundles.
- `firmware-release.yml` job `build` (read-only) runs the tests, compiles and
  stages the assets. Job `publish` runs no repo code: it checks the asset
  names, mints the token and creates or updates the GitHub Release with `gh`.

The `push` and `publish` jobs mint the token with
`singleton-sd/.github/actions/release-app-token@v1`, scoped to this
repository with `contents: write`. It reads the App key from Azure Key Vault
over GitHub OIDC, which only `main` can use, with these repository variables:

- `vars.RELEASE_APP_ID`
- `vars.AZURE_RELEASE_CLIENT_ID`, `vars.AZURE_TENANT_ID`,
  `vars.AZURE_SUBSCRIPTION_ID`, `vars.AZURE_RELEASE_KEY_VAULT_NAME`

`secrets.RELEASE_APP_PRIVATE_KEY` is only a transition fallback, used when
all four Azure variables above are empty (org-level ones count). If only
some are set, the token step fails instead of falling back. Run a republish from
Actions → Firmware release on `main`: other refs cannot read the key.
Checkout uses `persist-credentials: false`. The push passes
`Basic base64(x-access-token:TOKEN)` via a command-local `http.extraheader`
so the token is never written into the origin URL.

Add another `targets.json` row to compile a second board or a size-reduced
feature cut of the same board.

## Compile-time feature flags

New device features must be include/exclude flags. `full` is the product
build and must include every developed feature. Smaller suffixes exist only
to drop flags so the binary still fits flash.

Arduino CLI compiles every `.cpp` in the sketch, so unused code has to be
removed at compile time with `#if`, not a runtime `if`.

When you add a feature:

1. Register the name in `targets.json` `features` (lowercase; underscores
   are allowed, for example `https_admin`).
2. Wrap the implementation in `#if INKADS_FEATURE_<NAME>`. The macro is the
   feature name in uppercase (`https_admin` → `INKADS_FEATURE_HTTPS_ADMIN`).
3. Add the name to the `features` array of every target with
   `"suffix": "full"`.
4. On size-reduced targets, list only the flags that cut needs.
5. Set the matching `#define` in committed `src/config/InkAdsFeatures.h` to
   `1` so Arduino IDE matches `full`.

`scripts/compile.sh` overwrites `InkAdsFeatures.h` in a temp sketch copy
from the catalog before each compile. The committed header is the IDE
default, not the CI source of truth.

Catalog tests:

```sh
bash scripts/test/run.sh
```

`jq` is required for the catalog scripts.
